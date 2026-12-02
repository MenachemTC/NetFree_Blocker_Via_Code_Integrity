#Requires -Version 5.1
#Requires -RunAsAdministrator
. (Join-Path $PSScriptRoot 'NetFree-Temporary-Common.ps1')
$Log = Join-Path $PSScriptRoot 'NetFree-Temporary-Status.log'
try {
    $inventory = Get-NfInventory
    $state = Get-NfSavedState
    $completed = if (Test-Path -LiteralPath $script:CompletedStateFile -PathType Leaf) { Get-Content -LiteralPath $script:CompletedStateFile -Raw | ConvertFrom-Json } else { $null }
    $savedId = if ($null -ne $state) { ([string]$state.PolicyId).Trim('{}') } else { $null }
    $present = if ($savedId) { Test-NfPolicyPresent -PolicyId $savedId -InventoryText $inventory.Text } else { $false }
    $targetError = ''
    $targets = @(); try { $targets = @(Get-NfTargets) } catch { $targetError = $_.Exception.Message }
    $serviceText = (& sc.exe query tsh3 2>&1 | Out-String).Trim()
    $tsh3Running = ($serviceText -match '(?im)STATE\s*:\s*4\s+RUNNING')
    $tsh3Stopped = ($serviceText -match '(?im)STATE\s*:\s*1\s+STOPPED')
    $wiFreeService = Get-Service -Name WiFree3 -ErrorAction SilentlyContinue
    $processes = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -in @('service-wifree3.bin','ui-wifree3.exe') })
    $eventStart = if ($null -ne $state -and $state.PSObject.Properties.Name -contains 'InstalledAt') { [datetime]$state.InstalledAt } else { (Get-Date).AddDays(-7) }
    $relevantEvents = @(Get-WinEvent -FilterHashtable @{ LogName='Microsoft-Windows-CodeIntegrity/Operational'; Id=3076,3077; StartTime=$eventStart } -MaxEvents 200 -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'service-wifree3|ui-wifree3|tsh3' } | Sort-Object TimeCreated -Descending)
    $enforcedBlocks = @($relevantEvents | Where-Object Id -eq 3077)
    $blockVerified = ($present -and $tsh3Stopped -and $processes.Count -eq 0 -and $enforcedBlocks.Count -gt 0)
    $recoveryPending = ($null -eq $state -and $null -ne $completed -and $completed.PSObject.Properties.Name -contains 'RecoveryRebootRequired' -and [bool]$completed.RecoveryRebootRequired)
    $recoveryVerified = ($recoveryPending -and (-not $present) -and ($tsh3Running -or $processes.Count -gt 0 -or ($null -ne $wiFreeService -and $wiFreeService.Status -eq 'Running')))

    if ($null -ne $state -and $present) {
        $newState = if ($blockVerified) { 'BlockVerifiedAfterReboot' } else { 'PolicyInstalledVerificationPending' }
        if ($state.PSObject.Properties.Name -contains 'DeploymentState') { $state.DeploymentState = $newState }
        else { $state | Add-Member -NotePropertyName DeploymentState -NotePropertyValue $newState }
        $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:StateFile -Encoding UTF8
    }
    if ($recoveryVerified) {
        $completed.RecoveryRebootRequired = $false
        if ($completed.PSObject.Properties.Name -contains 'RecoveryVerifiedAt') { $completed.RecoveryVerifiedAt = (Get-Date).ToString('o') }
        else { $completed | Add-Member -NotePropertyName RecoveryVerifiedAt -NotePropertyValue (Get-Date).ToString('o') }
        $completed | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:CompletedStateFile -Encoding UTF8
    }

    $deploymentState = if ($null -eq $state) { 'None' } elseif ($state.PSObject.Properties.Name -contains 'DeploymentState') { [string]$state.DeploymentState } else { 'LegacyState' }
    $recommendation = if ($blockVerified) {
        'BLOCK VERIFIED AFTER REBOOT. Exact policy installed; tsh3 stopped; WiFree3 processes absent; enforced Code Integrity block event found.'
    } elseif ($present) {
        'Policy is installed, but full blocking verification is incomplete. Reboot once, launch WiFree3 normally, then check status again.'
    } elseif ($recoveryVerified) {
        'RECOVERY VERIFIED. Policy absent and at least one normal WiFree3/tsh3 component is active again.'
    } elseif ($recoveryPending) {
        'POLICY REMOVED - RECOVERY REBOOT REQUIRED. Reboot Windows, then check status again.'
    } elseif ($null -ne $state) {
        'Saved state exists but exact policy is absent. Use Remove block / recover to clear stale state safely.'
    } else { 'No active NetFree test policy/state detected.' }

    [pscustomobject]@{
        CheckedAt = (Get-Date).ToString('o')
        SavedPolicyId = $savedId
        SavedDeploymentState = $deploymentState
        PolicyPresent = $present
        TargetValidation = if ($targets.Count -eq 3) { 'PASS: 3 exact targets validated' } else { 'Unavailable: ' + $targetError }
        Tsh3Running = $tsh3Running
        Tsh3Stopped = $tsh3Stopped
        WiFree3Service = if ($wiFreeService) { [string]$wiFreeService.Status } else { 'Not found' }
        WiFreeProcessesRunning = $processes.Count
        RunningProcesses = ($processes | Select-Object ProcessId,Name,ExecutablePath | Format-Table -AutoSize | Out-String).Trim()
        RelevantCIEvents = $relevantEvents.Count
        EnforcedBlockEvents3077 = $enforcedBlocks.Count
        BlockVerified = $blockVerified
        RecoveryRebootRequired = if ($null -ne $completed -and $completed.PSObject.Properties.Name -contains 'RecoveryRebootRequired') { [bool]$completed.RecoveryRebootRequired } else { $false }
        RecoveryVerified = $recoveryVerified
        Tsh3ServiceOutput = $serviceText
        LatestCIEvents = ($relevantEvents | Select-Object -First 8 TimeCreated,Id,Message | Format-List | Out-String).Trim()
        Recommendation = $recommendation
    } | Format-List | Tee-Object -FilePath $Log
    exit 0
}
catch {
    $_ | Out-String | Tee-Object -FilePath $Log
    exit 1
}
