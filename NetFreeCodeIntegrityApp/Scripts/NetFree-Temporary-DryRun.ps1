#Requires -Version 5.1
#Requires -RunAsAdministrator
. (Join-Path $PSScriptRoot 'NetFree-Temporary-Common.ps1')
$Log = Join-Path $PSScriptRoot 'NetFree-Temporary-DryRun.log'
try {
    'DRY RUN - no policy deployment, service changes, file changes, or reboot.' | Tee-Object -FilePath $Log
    $targets = @(Get-NfTargets)
    $targets | Format-Table Role, Path, SHA256, Signature -AutoSize | Tee-Object -FilePath $Log -Append
    if ($targets.Count -ne 3) { throw "Expected exactly 3 block targets; found $($targets.Count)." }
    foreach ($command in @('New-CIPolicyRule','New-CIPolicy','Merge-CIPolicy','Set-CIPolicyIdInfo','Set-RuleOption','ConvertFrom-CIPolicy')) {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Missing ConfigCI cmdlet: $command" }
    }
    $template = Join-Path $env:windir 'schemas\CodeIntegrity\ExamplePolicies\AllowAll.xml'
    if (-not (Test-Path -LiteralPath $template -PathType Leaf)) { throw "Missing template: $template" }
    $inventory = Get-NfInventory
    'CiTool inventory: PASS' | Tee-Object -FilePath $Log -Append
    'DRY RUN PASSED' | Tee-Object -FilePath $Log -Append
    exit 0
}
catch {
    $_ | Out-String | Tee-Object -FilePath $Log -Append
    exit 1
}
