<#
.SYNOPSIS
    Tear down the whole CKA lab: halt and destroy all three VMs, delete the local
    .vagrant state folder, and remove the CKA-NAT network from the host.

.DESCRIPTION
    Full reset back to a clean host. Steps, in order:

      1. Graceful halt via Stop-CkaLab.ps1 (vagrant halt).
      2. vagrant destroy -f  -- deletes control1, worker1, worker2 AND every
         Hyper-V checkpoint they carry (pre-cluster, M02 baselines, etc.).
      3. Force-remove the .vagrant folder next to the Vagrantfile.
      4. Remove the 'CKA-NAT-Network' NetNat object, then the 'CKA-NAT' internal
         switch (which also removes its 'vEthernet (CKA-NAT)' host adapter and
         the 192.168.50.1 gateway IP). Both were created by create-nat-switch.ps1,
         which the Vagrantfile runs as a 'before :up' trigger, so the next
         Start-CkaLab.ps1 / vagrant up recreates them automatically.

    Every step is idempotent: anything already gone is reported and skipped, so the
    script is safe to re-run after a partial failure. The end state is verified,
    not assumed, and the script exits 1 if anything is left behind.

    THIS IS DESTRUCTIVE AND CANNOT BE UNDONE. Export any checkpoint you need first
    (see Build-M02UpgradeLab.ps1 -ExportBaseline).

.PARAMETER Force
    Skip the interactive confirmation prompt.

.PARAMETER KeepNetwork
    Destroy the VMs but leave the CKA-NAT switch and CKA-NAT-Network NAT in place.

.EXAMPLE
    .\CleanUp-VM.ps1

.EXAMPLE
    .\CleanUp-VM.ps1 -Force

.EXAMPLE
    .\CleanUp-VM.ps1 -KeepNetwork

.NOTES
    Author: Tim Warner | CKA lab (control1, worker1, worker2)
    Run as: Administrator PowerShell 7+, from C:\github\ps-cka\src\cka-lab
    Pairs with: Stop-CkaLab.ps1, Start-CkaLab.ps1, create-nat-switch.ps1
#>

#Requires -Version 7.0
#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$KeepNetwork
)

$ErrorActionPreference = 'Continue'

. (Join-Path -Path $PSScriptRoot -ChildPath 'lib\CkaLab.ps1')
Initialize-LabEncoding

# Must match create-nat-switch.ps1.
$SwitchName  = 'CKA-NAT'
$NATName     = 'CKA-NAT-Network'
$VagrantDir  = Join-Path -Path $PSScriptRoot -ChildPath '.vagrant'
$Vms         = Get-CkaLabVMs

# Confirmation -----------------------------------------------------------------
Write-Step 'CKA lab cleanup -- DESTRUCTIVE'
Write-Warn  "This permanently deletes VMs: $($Vms -join ', ') and ALL their checkpoints."
Write-Warn  "It also deletes: $VagrantDir"
if (-not $KeepNetwork) {
    Write-Warn "And removes host network: NAT '$NATName' + switch '$SwitchName'."
}

if (-not $Force) {
    $answer = Read-Host "Type 'yes' to continue"
    if ($answer -ne 'yes') {
        Write-Info 'Aborted. Nothing was changed.'
        exit 0
    }
}

if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) {
    Write-ErrorMsg 'Hyper-V PowerShell module not available.'
    exit 1
}

# vagrant resolves the Vagrantfile from the cwd, so run from the script folder.
Push-Location -Path $PSScriptRoot
try {
    # 1. Graceful halt -----------------------------------------------------------
    if (Test-Path -Path $VagrantDir) {
        & (Join-Path -Path $PSScriptRoot -ChildPath 'Stop-CkaLab.ps1')
    } else {
        Write-Info 'No .vagrant folder -- skipping halt (Vagrant has no machines to stop).'
    }

    # 2. Destroy -----------------------------------------------------------------
    Write-Step 'Destroying CKA lab VMs (vagrant destroy -f)'
    vagrant destroy -f
    if ($LASTEXITCODE -ne 0) {
        Write-Warn "vagrant destroy exited $LASTEXITCODE -- will remove any leftover Hyper-V VMs directly."
    }

    # Belt and braces: if Vagrant lost track of a VM (e.g. .vagrant was already
    # deleted), it is still registered in Hyper-V. Remove it by name.
    foreach ($vm in $Vms) {
        $hv = Get-VM -Name $vm -ErrorAction SilentlyContinue
        if ($hv) {
            Write-Info "Removing leftover Hyper-V VM '$vm'"
            if ($hv.State -ne 'Off') { Stop-VM -Name $vm -TurnOff -Force -ErrorAction SilentlyContinue }
            Remove-VM -Name $vm -Force -ErrorAction SilentlyContinue
        }
    }

    # 3. .vagrant folder -----------------------------------------------------------
    Write-Step 'Removing .vagrant folder'
    if (Test-Path -Path $VagrantDir) {
        Remove-Item -Path $VagrantDir -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Info '.vagrant folder already absent.'
    }
}
finally {
    Pop-Location
}

# 4. Network -------------------------------------------------------------------
if ($KeepNetwork) {
    Write-Info "-KeepNetwork set -- leaving '$NATName' and '$SwitchName' in place."
} else {
    Write-Step "Removing CKA-NAT network ('$NATName' NAT, '$SwitchName' switch)"

    if (Get-NetNat -Name $NATName -ErrorAction SilentlyContinue) {
        Remove-NetNat -Name $NATName -Confirm:$false -ErrorAction SilentlyContinue
    } else {
        Write-Info "NAT '$NATName' already absent."
    }

    if (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue) {
        # Never pull the switch out from under a VM that is not part of this lab.
        $others = @(Get-VMNetworkAdapter -VMName * -ErrorAction SilentlyContinue |
            Where-Object { $_.SwitchName -eq $SwitchName })
        if ($others.Count -gt 0) {
            Write-Warn "Switch '$SwitchName' is still used by: $(($others.VMName | Sort-Object -Unique) -join ', '). Leaving it in place."
        } else {
            # Removing an internal switch also removes 'vEthernet (CKA-NAT)' and its 192.168.50.1 IP.
            Remove-VMSwitch -Name $SwitchName -Force -ErrorAction SilentlyContinue
        }
    } else {
        Write-Info "Switch '$SwitchName' already absent."
    }
}

# Verify end state -------------------------------------------------------------
Write-Step 'Verifying cleanup'
$failed = $false

foreach ($vm in $Vms) {
    if (Get-VM -Name $vm -ErrorAction SilentlyContinue) {
        Write-ErrorMsg "VM '$vm' still exists in Hyper-V."; $failed = $true
    } else {
        Write-Success "VM '$vm' removed."
    }
}

if (Test-Path -Path $VagrantDir) {
    Write-ErrorMsg ".vagrant folder still exists (a file may be locked): $VagrantDir"; $failed = $true
} else {
    Write-Success '.vagrant folder removed.'
}

if (-not $KeepNetwork) {
    if (Get-NetNat -Name $NATName -ErrorAction SilentlyContinue) {
        Write-ErrorMsg "NAT '$NATName' still exists."; $failed = $true
    } else {
        Write-Success "NAT '$NATName' removed."
    }
    if (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue) {
        Write-ErrorMsg "Switch '$SwitchName' still exists."; $failed = $true
    } else {
        Write-Success "Switch '$SwitchName' removed."
    }
}

if ($failed) {
    Write-ErrorMsg 'Cleanup incomplete -- see errors above, fix, and re-run (the script is idempotent).'
    exit 1
}

Write-Success 'CKA lab fully cleaned up.'
Write-Info 'Rebuild from scratch with:  vagrant up   (the CKA-NAT switch is recreated automatically)'
