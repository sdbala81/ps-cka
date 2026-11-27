<#
.SYNOPSIS
    Give every CKA lab VM a unique SMBIOS UUID (/sys/class/dmi/id/product_uuid).

.DESCRIPTION
    Vagrant's Hyper-V provider imports every node from the SAME box image.
    The import generates a new Hyper-V VM Id, but it does NOT regenerate the
    VM's BIOSGUID, which is what the guest sees as product_uuid. So control1,
    worker1 and worker2 all report the identical UUID. kubeadm's install docs
    require product_uuid to be unique per node.

    For each target VM (default: all lab VMs, control plane first) this script:
      1. Reads the VM's BIOSGUID from the Hyper-V WMI provider.
      2. If it collides with any other VM on this host (or with a VM already
         processed in this run), shuts the VM down, writes a fresh GUID,
         and starts it again if it was running.
      3. Re-reads the BIOSGUID and fails if the new value did not stick.
    A VM whose GUID is already unique is left untouched, so the script is
    idempotent and cheap to run on every `vagrant up` (the Vagrantfile calls
    it from a per-machine `after :up` trigger).

    Runs under Windows PowerShell 5.1 (how Vagrant triggers invoke .ps1) and
    under PowerShell 7.

    NOTE: a Hyper-V checkpoint stores the VM's settings, including BIOSGUID.
    Restoring a checkpoint taken BEFORE this fix brings the duplicate back.
    Re-take your snapshots (Save-CkaSnapshot.ps1) after running this.

.PARAMETER VMName
    One or more lab VM names. Default: every lab VM from lib/CkaLab.ps1.

.EXAMPLE
    .\Set-CkaUniqueBiosGuid.ps1
.EXAMPLE
    .\Set-CkaUniqueBiosGuid.ps1 -VMName worker2
#>

#Requires -RunAsAdministrator

[CmdletBinding()]
param(
    [string[]]$VMName
)

$ErrorActionPreference = 'Stop'
. (Join-Path -Path $PSScriptRoot -ChildPath 'lib\CkaLab.ps1')

if (-not $VMName) { $VMName = Get-CkaLabVMs }

$Ns = 'root\virtualization\v2'

function Get-VmSettingData {
    param([Microsoft.HyperV.PowerShell.VirtualMachine]$Vm)
    Get-CimInstance -Namespace $Ns -ClassName Msvm_VirtualSystemSettingData `
        -Filter "VirtualSystemIdentifier='$($Vm.Id)' AND VirtualSystemType='Microsoft:Hyper-V:System:Realized'"
}

function Set-VmBiosGuid {
    param([Microsoft.HyperV.PowerShell.VirtualMachine]$Vm, [string]$NewGuid)

    $vssd = Get-VmSettingData -Vm $Vm
    $vssd.BIOSGUID = $NewGuid

    # ModifySystemSettings takes the settings as an embedded-instance string.
    $serializer = [Microsoft.Management.Infrastructure.Serialization.CimSerializer]::Create()
    $bytes = $serializer.Serialize($vssd, [Microsoft.Management.Infrastructure.Serialization.InstanceSerializationOptions]::None)
    $text  = [System.Text.Encoding]::Unicode.GetString($bytes)

    $vsms   = Get-CimInstance -Namespace $Ns -ClassName Msvm_VirtualSystemManagementService
    $result = Invoke-CimMethod -InputObject $vsms -MethodName ModifySystemSettings `
                -Arguments @{ SystemSettings = $text }

    if ($result.ReturnValue -eq 4096) {
        # Asynchronous job: wait for it (JobState 7 = Completed), max 60s.
        $job = Get-CimInstance -InputObject $result.Job
        $deadline = (Get-Date).AddSeconds(60)
        while ($job.JobState -in 3, 4 -and (Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 500
            $job = Get-CimInstance -InputObject $job
        }
        if ($job.JobState -ne 7) {
            throw "ModifySystemSettings job for '$($Vm.Name)' ended in state $($job.JobState): $($job.ErrorDescription)"
        }
    }
    elseif ($result.ReturnValue -ne 0) {
        throw "ModifySystemSettings for '$($Vm.Name)' returned $($result.ReturnValue)"
    }
}

# GUIDs owned by VMs we are NOT processing count as already claimed.
$claimed = @{}
Get-VM | Where-Object { $_.Name -notin $VMName } | ForEach-Object {
    $g = (Get-VmSettingData -Vm $_).BIOSGUID
    if ($g) { $claimed[$g.ToUpper()] = $_.Name }
}

$failed = $false
foreach ($name in $VMName) {
    $vm = Get-VM -Name $name -ErrorAction SilentlyContinue
    if (-not $vm) { Write-Warn "$name : VM not found on this host, skipped"; continue }

    $current = (Get-VmSettingData -Vm $vm).BIOSGUID.ToUpper()

    if (-not $claimed.ContainsKey($current)) {
        Write-Success "$name : BIOSGUID $current is unique, unchanged"
        $claimed[$current] = $name
        continue
    }

    $newGuid = '{' + [guid]::NewGuid().ToString().ToUpper() + '}'
    Write-Step "$name : BIOSGUID $current duplicates '$($claimed[$current])' -> $newGuid"

    $wasRunning = $vm.State -eq 'Running'
    if ($wasRunning) {
        Write-Info "$name : shutting down to change BIOSGUID"
        Stop-VM -VM $vm -Force   # -Force = guest shutdown without the confirm prompt
    }

    Set-VmBiosGuid -Vm $vm -NewGuid $newGuid

    $after = (Get-VmSettingData -Vm $vm).BIOSGUID.ToUpper()
    if ($after -ne $newGuid) {
        Write-ErrorMsg "$name : BIOSGUID is $after after the change, expected $newGuid"
        $failed = $true
    }
    else {
        Write-Success "$name : BIOSGUID now $after"
        $claimed[$after] = $name
    }

    if ($wasRunning) {
        Start-VM -VM $vm
        # Wait for the guest to report in, so a following `vagrant ssh` works.
        Wait-VM -VM $vm -For Heartbeat -Timeout 180
        Write-Info "$name : started again"
    }

    if (Get-VMSnapshot -VM $vm -ErrorAction SilentlyContinue) {
        Write-Warn "$name : has checkpoints taken with the OLD GUID; restoring one brings the duplicate back. Re-take your snapshots."
    }
}

if ($failed) { exit 1 }
exit 0
