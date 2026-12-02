Set-StrictMode -Version Latest
$script:WorkRoot = 'C:\NetFree-WiFree3-Temporary-Block'
$script:StateFile = Join-Path $script:WorkRoot 'State.json'
$script:CompletedStateFile = Join-Path $script:WorkRoot 'Completed-State.json'
$script:CiTool = Join-Path $env:windir 'System32\CiTool.exe'
$script:PolicyName = 'DriverHunter - Full WiFree3 hash block'
$script:ExpectedDriverHash = 'DFADAB000400EF7F992B9316C05AF598E759D6A4231ECE60C4CD4437D56B8C15'
$script:WiFreeFolder = 'C:\Program Files\NetFree\WiFree3'
$script:RequiredUserFiles = @(
    (Join-Path $script:WiFreeFolder 'service-wifree3.bin'),
    (Join-Path $script:WiFreeFolder 'ui-wifree3.exe')
)

function Resolve-NfImagePath {
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    $path = [Environment]::ExpandEnvironmentVariables($Raw.Trim('"'))
    if ($path.StartsWith('\SystemRoot\', [StringComparison]::OrdinalIgnoreCase)) { return Join-Path $env:windir $path.Substring(12) }
    if ($path.StartsWith('SystemRoot\', [StringComparison]::OrdinalIgnoreCase)) { return Join-Path $env:windir $path.Substring(11) }
    if ($path.StartsWith('\??\')) { return $path.Substring(4) }
    if ($path.Length -ge 3 -and [char]::IsLetter($path[0]) -and $path[1] -eq ':' -and $path[2] -eq '\') { return $path }
    return Join-Path $env:windir $path.TrimStart('\')
}

function Copy-NfShared {
    param([string]$Source, [string]$Destination)
    $input = [IO.File]::Open($Source, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $output = [IO.File]::Open($Destination, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $input.CopyTo($output) } finally { $output.Dispose() }
    }
    finally { $input.Dispose() }
}

function Get-NfHashViaCopy {
    param([string]$Path)
    $temporary = Join-Path $env:TEMP ('netfree-hash-' + [guid]::NewGuid().ToString('N') + '.bin')
    try {
        Copy-NfShared -Source $Path -Destination $temporary
        return (Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash.ToUpperInvariant()
    }
    finally { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
}

function Get-NfTargets {
    $raw = [string](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\tsh3' -ErrorAction Stop).ImagePath
    $driverPath = Resolve-NfImagePath $raw
    if (-not (Test-Path -LiteralPath $driverPath -PathType Leaf)) { throw "Current tsh3 driver is missing: $driverPath" }
    $driverHash = Get-NfHashViaCopy $driverPath
    if ($driverHash -ne $script:ExpectedDriverHash) { throw "Safety stop: current tsh3 hash changed to $driverHash. Expected $script:ExpectedDriverHash." }
    $targets = @([pscustomobject]@{ Role = 'Kernel driver'; Path = $driverPath; SHA256 = $driverHash; Signature = 'Pinned expected hash'; Signer = '' })
    foreach ($path in $script:RequiredUserFiles) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required WiFree3 process file is missing: $path" }
        $hash = Get-NfHashViaCopy $path
        $signature = Get-AuthenticodeSignature -LiteralPath $path
        $targets += [pscustomobject]@{
            Role = 'User process'
            Path = $path
            SHA256 = $hash
            Signature = [string]$signature.Status
            Signer = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '' }
        }
    }
    return @($targets)
}

function Get-NfInventory {
    $lines = @('' | & $script:CiTool -lp 2>&1)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) { throw "CiTool -lp failed with exit code ${exitCode}: $($lines -join ' | ')" }
    [pscustomobject]@{ ExitCode = $exitCode; Lines = $lines; Text = ($lines -join "`r`n") }
}

function Get-NfSavedState {
    if (-not (Test-Path -LiteralPath $script:StateFile -PathType Leaf)) { return $null }
    return (Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json)
}

function Test-NfPolicyPresent {
    param([string]$PolicyId, [string]$InventoryText)
    if ([string]::IsNullOrWhiteSpace($PolicyId)) { return $false }
    return ($InventoryText -match [regex]::Escape($PolicyId.Trim('{}')))
}
