#Requires -Version 5.1
#Requires -RunAsAdministrator
. (Join-Path $PSScriptRoot 'NetFree-Temporary-Common.ps1')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PolicyXml = Join-Path $script:WorkRoot 'Full-WiFree3-Block.xml'
$TempXml = Join-Path $script:WorkRoot 'Full-WiFree3-Block-Temp.xml'
$AllowXml = Join-Path $script:WorkRoot 'AllowAll-WorkingCopy.xml'
$ManifestPath = Join-Path $script:WorkRoot 'blocked-files-manifest.csv'
$Log = Join-Path $PSScriptRoot 'NetFree-Temporary-Start.log'
$CiLog = 'Microsoft-Windows-CodeIntegrity/Operational'

function Write-NfLog {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 's'), $Level, $Message
    # Preserve visible console output and the persistent log without returning
    # the log line through PowerShell's success-output pipeline.
    $line | Tee-Object -FilePath $Log -Append | Write-Host
}

function Invoke-NfStage {
    param([string]$Name, [scriptblock]$Action)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Write-NfLog "BEGIN: $Name"
    try {
        $result = & $Action
        Write-NfLog ("END: {0} ({1:n1}s)" -f $Name, $watch.Elapsed.TotalSeconds) 'OK'
        return $result
    }
    catch {
        Write-NfLog ("FAILED: {0} after {1:n1}s - {2}" -f $Name, $watch.Elapsed.TotalSeconds, $_.Exception.Message) 'ERROR'
        throw
    }
}

function Get-NfPolicyIdFromXml {
    param([string]$Path)
    [xml]$xml = Get-Content -LiteralPath $Path -Raw
    $namespace = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
    $namespace.AddNamespace('s', 'urn:schemas-microsoft-com:sipolicy')
    $node = $xml.SelectSingleNode('//s:PolicyID', $namespace)
    if ($null -eq $node) { throw 'PolicyID is missing from generated policy XML.' }
    return $node.InnerText.Trim('{}')
}

function Save-NfState {
    param([string]$PolicyId, [object[]]$Targets, [string]$DeploymentState, [Nullable[int]]$CiToolPid)
    [ordered]@{
        PolicyId = $PolicyId
        PolicyName = $script:PolicyName
        Targets = $Targets
        InstalledAt = (Get-Date).ToString('o')
        DeploymentState = $DeploymentState
        CiToolPid = $CiToolPid
        Mode = 'EnforcedKeepUntilManualReverse'
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:StateFile -Encoding UTF8
}

function Find-NfActivationEvent {
    param([string]$PolicyId, [datetime]$Since)
    $escaped = [regex]::Escape($PolicyId.Trim('{}'))
    foreach ($eventRecord in @(Get-WinEvent -FilterHashtable @{ LogName = $CiLog; Id = 3099; StartTime = $Since } -ErrorAction SilentlyContinue)) {
        if ($eventRecord.Message -match $escaped -and $eventRecord.Message -match 'Status\s+0x0\b') { return $eventRecord }
    }
    return $null
}

function Start-NfDeployment {
    param([string]$PolicyPath, [string]$PolicyId, [object[]]$Targets, [int]$WaitSeconds = 45)
    $startedAt = Get-Date
    $process = Start-Process -FilePath $script:CiTool -ArgumentList @('--update-policy', $PolicyPath) -PassThru -WindowStyle Hidden
    Save-NfState -PolicyId $PolicyId -Targets $Targets -DeploymentState 'DeploymentRunning' -CiToolPid $process.Id
    Write-NfLog "CiTool PID $($process.Id). Watching event 3099 for exact PolicyId {$PolicyId}."
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $nextReport = 10
    while ($watch.Elapsed.TotalSeconds -lt $WaitSeconds) {
        Start-Sleep -Seconds 1
        $eventRecord = Find-NfActivationEvent -PolicyId $PolicyId -Since $startedAt.AddSeconds(-2)
        if ($null -ne $eventRecord) {
            Save-NfState -PolicyId $PolicyId -Targets $Targets -DeploymentState 'WindowsActivatedPolicyRebootRequired' -CiToolPid $process.Id
            Write-NfLog "Windows confirmed exact PolicyId {$PolicyId}: event 3099, Status 0x0, $($eventRecord.TimeCreated)." 'OK'
            Write-NfLog 'APP_RESULT:WINDOWS_ACTIVATED_REBOOT_REQUIRED' 'OK'
            return 'WindowsActivated'
        }
        $process.Refresh()
        if ($process.HasExited) {
            if ($process.ExitCode -ne 0) { throw "CiTool deployment failed with exit code $($process.ExitCode)." }
            Save-NfState -PolicyId $PolicyId -Targets $Targets -DeploymentState 'CiToolCompletedRebootRequired' -CiToolPid $null
            Write-NfLog 'CiTool exited successfully before event 3099 was observed.' 'OK'
            return 'CiToolCompleted'
        }
        if ($watch.Elapsed.TotalSeconds -ge $nextReport) {
            Write-NfLog ("Waiting for Windows activation confirmation; elapsed {0:n0}s." -f $watch.Elapsed.TotalSeconds)
            $nextReport += 10
        }
    }
    Save-NfState -PolicyId $PolicyId -Targets $Targets -DeploymentState 'SubmittedAwaitingRebootVerification' -CiToolPid $process.Id
    Write-NfLog "No matching event 3099 appeared within $WaitSeconds seconds. CiTool was not terminated." 'WARN'
    Write-NfLog 'APP_RESULT:SUBMITTED_REBOOT_VERIFICATION_REQUIRED' 'WARN'
    return 'SubmittedUnconfirmed'
}

$copies = @()
try {
    New-Item -ItemType Directory -Path $script:WorkRoot -Force | Out-Null
    if (Test-Path -LiteralPath $script:StateFile -PathType Leaf) {
        $existing = Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json
        throw "An earlier WiFree3 block state exists for PolicyId {$(([string]$existing.PolicyId).Trim('{}'))}. Use Status or Remove block / recover first."
    }
    if (Test-Path -LiteralPath $script:CompletedStateFile -PathType Leaf) {
        $completed = Get-Content -LiteralPath $script:CompletedStateFile -Raw | ConvertFrom-Json
        if ($completed.PSObject.Properties.Name -contains 'RecoveryRebootRequired' -and [bool]$completed.RecoveryRebootRequired) {
            throw 'Previous removal still requires a verified recovery reboot. Reboot and run Status before starting another block.'
        }
    }
    foreach ($command in @('New-CIPolicyRule','New-CIPolicy','Merge-CIPolicy','Set-CIPolicyIdInfo','Set-RuleOption','ConvertFrom-CIPolicy')) {
        if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { throw "Missing ConfigCI cmdlet: $command" }
    }
    $targets = @(Invoke-NfStage 'Validate and hash exact NetFree targets' { Get-NfTargets })
    if ($targets.Count -ne 3) { throw "Expected exactly 3 block targets; found $($targets.Count)." }
    $targets | Export-Csv -LiteralPath $ManifestPath -NoTypeInformation
    $template = Join-Path $env:windir 'schemas\CodeIntegrity\ExamplePolicies\AllowAll.xml'
    if (-not (Test-Path -LiteralPath $template -PathType Leaf)) { throw "AllowAll.xml missing: $template" }
    Copy-Item -LiteralPath $template -Destination $AllowXml -Force
    foreach ($target in $targets) {
        $extension = [IO.Path]::GetExtension([string]$target.Path)
        if ([string]::IsNullOrWhiteSpace($extension)) { $extension = '.bin' }
        $copy = Join-Path $env:TEMP ('netfree-rule-' + [guid]::NewGuid().ToString('N') + $extension)
        Copy-NfShared -Source ([string]$target.Path) -Destination $copy
        $copies += $copy
    }
    $rules = Invoke-NfStage 'Create 3 exact hash deny rules' { New-CIPolicyRule -Level Hash -DriverFilePath $copies -Deny }
    if (@($rules).Count -lt 3) { throw "Expected at least 3 hash deny rules; ConfigCI returned $(@($rules).Count)." }
    Invoke-NfStage 'Create temporary deny policy XML' { New-CIPolicy -FilePath $TempXml -Rules $rules -MultiplePolicyFormat | Out-Null }
    Invoke-NfStage 'Merge with AllowAll policy' { Merge-CIPolicy -PolicyPaths $AllowXml, $TempXml -OutputFilePath $PolicyXml | Out-Null }
    Invoke-NfStage 'Assign policy name and new ID' { Set-CIPolicyIdInfo -FilePath $PolicyXml -PolicyName $script:PolicyName -ResetPolicyID | Out-Null }
    Invoke-NfStage 'Configure enforced UMCI removable policy options' {
        Set-RuleOption -FilePath $PolicyXml -Option 0 | Out-Null
        Set-RuleOption -FilePath $PolicyXml -Option 3 -Delete -ErrorAction SilentlyContinue | Out-Null
        Set-RuleOption -FilePath $PolicyXml -Option 6 | Out-Null
        Set-RuleOption -FilePath $PolicyXml -Option 16 | Out-Null
        Set-RuleOption -FilePath $PolicyXml -Option 17 | Out-Null
    }
    $policyId = Get-NfPolicyIdFromXml -Path $PolicyXml
    $cipPath = Join-Path $script:WorkRoot ("{$policyId}.cip")
    Invoke-NfStage 'Convert XML policy to CIP' { ConvertFrom-CIPolicy -XmlFilePath $PolicyXml -BinaryFilePath $cipPath | Out-Null }
    $result = Start-NfDeployment -PolicyPath $cipPath -PolicyId $policyId -Targets $targets -WaitSeconds 45
    Write-NfLog 'Reboot Windows once, then run Check status to verify tsh3 and WiFree3 processes are blocked.' 'WARN'
    if ($result -eq 'SubmittedUnconfirmed') { exit 10 }
    exit 0
}
catch {
    Write-NfLog $_.Exception.Message 'ERROR'
    exit 1
}
finally {
    foreach ($copy in $copies) { Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue }
}
