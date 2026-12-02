#Requires -Version 5.1
#Requires -RunAsAdministrator
. (Join-Path $PSScriptRoot 'NetFree-Temporary-Common.ps1')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Log = Join-Path $PSScriptRoot 'NetFree-Temporary-Reverse.log'
function Write-NfLog {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 's'), $Level, $Message
    $line | Tee-Object -FilePath $Log -Append
}
try {
    if (-not (Test-Path -LiteralPath $script:StateFile -PathType Leaf)) {
        Write-NfLog 'No active NetFree package state exists. No removal was attempted.' 'WARN'
        exit 0
    }
    $state = Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json
    $policyId = ([string]$state.PolicyId).Trim('{}').Trim()
    if ($policyId -notmatch '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$') { throw "Invalid PolicyId in State.json: '$policyId'." }
    $inventory = Get-NfInventory
    if (-not (Test-NfPolicyPresent -PolicyId $policyId -InventoryText $inventory.Text)) {
        Write-NfLog "Exact PolicyId {$policyId} is already absent; clearing stale package state only." 'WARN'
    } else {
        Write-NfLog "Removing exact saved PolicyId {$policyId}."
        $output = @('' | & $script:CiTool -rp $policyId 2>&1)
        $exitCode = $LASTEXITCODE
        foreach ($line in $output) {
            $text = ([string]$line).Trim()
            if ([string]::IsNullOrWhiteSpace($text) -or $text -match '(?i)^Press Enter to Continue\s*$') { continue }
            Write-NfLog ('CiTool: ' + $text)
        }
        if ($exitCode -ne 0) { throw "CiTool removal failed with exit code $exitCode. State was preserved." }
    }
    [ordered]@{
        ReversedAt = (Get-Date).ToString('o')
        PriorPolicyId = $policyId
        Targets = $state.Targets
        RecoveryRebootRequired = $true
        RecoveryVerifiedAt = $null
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:CompletedStateFile -Encoding UTF8
    Remove-Item -LiteralPath $script:StateFile -Force
    Write-NfLog 'Exact policy removal accepted. No NetFree files, services, registry values, or ACLs were changed.' 'OK'
    Write-NfLog 'POLICY REMOVED - RECOVERY REBOOT REQUIRED. Reboot Windows, then run Check status.' 'WARN'
    exit 0
}
catch {
    Write-NfLog $_.Exception.Message 'ERROR'
    exit 1
}
