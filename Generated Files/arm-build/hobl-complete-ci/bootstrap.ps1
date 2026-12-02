$ErrorActionPreference = 'Stop'
$runtime = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'python-runtime.json') | ConvertFrom-Json -AsHashtable
$root = Join-Path $env:GITHUB_WORKSPACE 'hobl-complete'
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
if ($env:HOBL_MODE -eq 'hobl-paired-runtime') {
    "HOBL_ROOT=$root" | Out-File -Append -Encoding utf8 $env:GITHUB_ENV
    '{"status":"bootstrap-started"}' | Set-Content -Encoding utf8 (Join-Path $root 'bootstrap.json')
}
$python = $env:HOBL_MAC_PYTHON
$receipt = @{ version = $runtime.stock_version; distribution = 'actions/setup-python arm64' }
if ($env:RUNNER_OS -eq 'Windows') {
    $receipt.distribution = 'PSF official portable ARM64 ZIP'
    $receipt.url = "https://www.python.org/ftp/python/$($receipt.version)/python-$($receipt.version)-arm64.zip"
    $zip = Join-Path $root 'python.zip'
    Invoke-WebRequest $receipt.url -OutFile $zip
    $receipt.zip_sha256 = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($receipt.zip_sha256 -ne $runtime.windows_arm64_zip_sha256) {
        throw 'Official portable CPython ZIP hash mismatch'
    }
    $distribution = Join-Path $root 'python'
    Expand-Archive -LiteralPath $zip -DestinationPath $distribution
    $python = Join-Path $distribution 'python.exe'
    foreach ($component in $runtime.windows_arm64_components.GetEnumerator()) {
        $path = Join-Path $distribution $component.Key
        $actual = (Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $component.Value) { throw 'Official CPython component hash mismatch' }
        $bytes = [IO.File]::ReadAllBytes($path)
        $offset = [BitConverter]::ToInt32($bytes, 60)
        if ([BitConverter]::ToUInt16($bytes, $offset + 4) -ne 0xAA64) {
            throw 'Native ARM64 PE required before invocation'
        }
    }
}
if (-not $python -or -not (Test-Path -LiteralPath $python)) { throw 'Absolute base Python required' }
if ($env:RUNNER_OS -eq 'macOS') {
    $slices = & /usr/bin/lipo -archs $python
    if ($LASTEXITCODE -or $slices -notmatch '\barm64\b') { throw 'Native ARM64 Mach-O slice required' }
}
$venv = Join-Path $root 'venv'
& $python -m venv $venv
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$payloadPython = if ($env:RUNNER_OS -eq 'Windows') {
    Join-Path $venv 'Scripts/python.exe'
} else {
    Join-Path $venv 'bin/python'
}
if ($env:HOBL_MODE -eq 'hobl-paired-runtime') {
    $candidate = $env:HOBL_CANDIDATE_BASE
    if (-not $candidate -or -not [IO.Path]::IsPathRooted($candidate) -or -not (Test-Path -LiteralPath $candidate)) {
        throw 'Absolute setup-python candidate required'
    }
    if ($env:RUNNER_OS -eq 'Windows') {
        $bytes = [IO.File]::ReadAllBytes($candidate)
        $offset = [BitConverter]::ToInt32($bytes, 60)
        if ([BitConverter]::ToUInt16($bytes, $offset + 4) -ne 0xAA64) {
            throw 'Native ARM64 candidate PE required before invocation'
        }
    } else {
        $slices = & /usr/bin/lipo -archs $candidate
        if ($LASTEXITCODE -or $slices -notmatch '\barm64\b') { throw 'Native candidate Mach-O slice required' }
    }
    $candidateVenv = Join-Path $root 'candidate-venv'
    & $candidate -m venv $candidateVenv
    if ($LASTEXITCODE) { exit $LASTEXITCODE }
    $candidatePython = if ($env:RUNNER_OS -eq 'Windows') {
        Join-Path $candidateVenv 'Scripts/python.exe'
    } else {
        Join-Path $candidateVenv 'bin/python'
    }
    $receipt.candidate = @{
        version = $runtime.candidate_version; distribution = 'actions/setup-python arm64'
        base = $candidate; executable = $candidatePython
        base_sha256 = (Get-FileHash $candidate -Algorithm SHA256).Hash.ToLowerInvariant()
        qualification = 'Runner-only availability; actual ABI/version/GIL/JIT attestation precedes measurement'
    }
    "HOBL_CANDIDATE_PYTHON=$candidatePython" | Out-File -Append -Encoding utf8 $env:GITHUB_ENV
}
$receipt | ConvertTo-Json -Depth 4 | Set-Content -Encoding utf8 (Join-Path $root 'bootstrap.json')
@(
    "HOBL_ROOT=$root"
    "HOBL_PYTHON=$payloadPython"
    "HOBL_BASE_PYTHON=$python"
) | Out-File -Append -Encoding utf8 $env:GITHUB_ENV
