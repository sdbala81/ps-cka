<#
.SYNOPSIS
    Boot all three CKA lab VMs (control1, worker1, worker2), provisioning only
    the nodes that were never successfully provisioned.

.DESCRIPTION
    Powers on the Vagrant Hyper-V VMs with --no-provision (so a normal start
    never re-runs the prereq shell scripts on a healthy node), then VERIFIES
    each node's provisioned end state:
      - /etc/netplan/01-cka-static.yaml exists (static IP on CKA-NAT)
      - /var/log/cka-provision.log contains "NODE READY" (prereqs finished)
    Any node failing that check is provisioned with `vagrant provision <node>`.
    This closes the trap where the first-ever `vagrant up --no-provision`
    created bare VMs with no IPv4 address (CKA-NAT has no DHCP), so ping
    between nodes failed while `vagrant ssh` still worked over IPv6 link-local.

    Finally checks every node can ping every other node and exits non-zero
    if not.

.EXAMPLE
    .\Start-CkaLab.ps1

.NOTES
    Author: Tim Warner | CKA lab (control1, worker1, worker2)
    Run as: Administrator PowerShell 7+, from C:\github\ps-cka\src\cka-lab
    Pairs with: Stop-CkaLab.ps1, Get-CkaLabStatus.ps1
#>

#Requires -Version 7.0
#Requires -RunAsAdministrator

. (Join-Path -Path $PSScriptRoot -ChildPath 'lib\CkaLab.ps1')
Initialize-LabEncoding

$Nodes = Get-CkaLabNodes

Push-Location $PSScriptRoot
try {
    Write-Step 'Starting CKA lab VMs (no re-provision)'
    vagrant up --no-provision
    if ($LASTEXITCODE -ne 0) {
        Write-ErrorMsg "vagrant up failed (exit $LASTEXITCODE). Fix the error above, then re-run."
        exit 1
    }

    # --- Provision any node that never completed provisioning --------------
    # Checks the GUEST end state, not Vagrant's action_provision marker: Vagrant
    # writes that marker when a run STARTS, so an interrupted run still has one.
    $probe = 'test -f /etc/netplan/01-cka-static.yaml && grep -q "NODE READY" /var/log/cka-provision.log 2>/dev/null && echo CKA_PROVISIONED'
    Write-Step 'Verifying each node is provisioned'
    foreach ($n in $Nodes) {
        $out = vagrant ssh $n.Name -c $probe 2>&1 | Out-String
        if ($out -match 'CKA_PROVISIONED') {
            Write-Success "$($n.Name) provisioned"
            continue
        }
        Write-Warn "$($n.Name) is NOT provisioned (no static IP / prereqs incomplete) -- provisioning now"
        vagrant provision $n.Name
        $out = vagrant ssh $n.Name -c $probe 2>&1 | Out-String
        if ($out -notmatch 'CKA_PROVISIONED') {
            Write-ErrorMsg "$($n.Name) still not provisioned. See /var/log/cka-provision.log on the node, then: vagrant provision $($n.Name)"
            exit 1
        }
        Write-Success "$($n.Name) provisioned"
    }

    # --- Node-to-node connectivity gate -------------------------------------
    Write-Step 'Checking node-to-node ping'
    $targets = ($Nodes | ForEach-Object { $_.IP }) -join ' '
    $pingCmd = "for ip in $targets; do ping -c1 -W2 `$ip >/dev/null && echo PING_OK_`$ip || echo PING_FAIL_`$ip; done"
    $failed = 0
    foreach ($n in $Nodes) {
        $out = vagrant ssh $n.Name -c $pingCmd 2>&1 | Out-String
        $ok  = ([regex]::Matches($out, 'PING_OK_')).Count
        if ($ok -eq $Nodes.Count) {
            Write-Success "$($n.Name) reaches all $($Nodes.Count) nodes"
        } else {
            Write-ErrorMsg "$($n.Name) reaches only $ok of $($Nodes.Count) nodes"
            $failed++
        }
    }
    if ($failed -gt 0) {
        Write-Info 'If the host side of CKA-NAT lost 192.168.50.1, run .\Repair-CkaNatSwitch.ps1'
        exit 1
    }
}
finally {
    Pop-Location
}

& (Join-Path -Path $PSScriptRoot -ChildPath 'Get-CkaConnectionInfo.ps1')
