Param(
    [Parameter(Position = 0)]
    [string] $appFilePath,
    [Parameter(Position = 1)]
    [string] $appType,
    [Parameter(Position = 2)]
    [hashtable] $compilationParams
)

$ErrorActionPreference = 'Stop'

# Runs after every app in this repo is compiled (appType is 'app', 'testApp' or 'bcptApp').
# AL-Go picks this script up automatically because it lives in .AL-Go - no setting is needed.
#
# It closes the loop on PreCompileApp.ps1: that script rewrites app.json from the
# 'astenaBuildTargets' setting, and this one verifies the produced .app actually carries those
# values. Mismatches are reported as warnings, not errors, so a manifest quirk can never fail an
# otherwise healthy build.
#
# Note: this script is dot-sourced into a scriptblock by AL-Go, so $PSScriptRoot is not reliable
# here. Keep it self-contained - do not dot-source helpers next to it.

if ([string]::IsNullOrWhiteSpace($appFilePath) -or -not (Test-Path $appFilePath -PathType Leaf)) {
    throw "[$appType] Compilation reported success but no .app file was found at '$appFilePath'"
}

$appFile = Get-Item $appFilePath

# Read NavxManifest.xml straight out of the .app package. An .app file is a fixed-size header
# followed by a zip archive, so locate the zip signature instead of hardcoding the header length.
function Get-NavxManifest {
    Param([string] $path)

    $bytes = [System.IO.File]::ReadAllBytes($path)
    $offset = -1
    $scanLimit = [Math]::Min($bytes.Length - 4, 1024)
    for ($i = 0; $i -le $scanLimit; $i++) {
        if ($bytes[$i] -eq 0x50 -and $bytes[$i + 1] -eq 0x4B -and $bytes[$i + 2] -eq 0x03 -and $bytes[$i + 3] -eq 0x04) {
            $offset = $i
            break
        }
    }
    if ($offset -lt 0) {
        throw "No zip payload found in '$path'"
    }

    Add-Type -AssemblyName 'System.IO.Compression' -ErrorAction SilentlyContinue

    $memory = [System.IO.MemoryStream]::new()
    try {
        $memory.Write($bytes, $offset, $bytes.Length - $offset)
        $memory.Position = 0
        $archive = [System.IO.Compression.ZipArchive]::new($memory, [System.IO.Compression.ZipArchiveMode]::Read)
        try {
            $entry = $archive.Entries | Where-Object { $_.FullName -eq 'NavxManifest.xml' } | Select-Object -First 1
            if (-not $entry) {
                throw "NavxManifest.xml not found in '$path'"
            }
            $reader = [System.IO.StreamReader]::new($entry.Open())
            try {
                return [xml]$reader.ReadToEnd()
            }
            finally {
                $reader.Dispose()
            }
        }
        finally {
            $archive.Dispose()
        }
    }
    finally {
        $memory.Dispose()
    }
}

$manifest = $null
try {
    $manifest = Get-NavxManifest -path $appFile.FullName
}
catch {
    Write-Host "::warning::[$appType] Could not read the manifest from $($appFile.Name) - skipping verification. $($_.Exception.Message)"
}

if ($null -eq $manifest) {
    Write-Host "[$appType] $($appFile.FullName) ($([Math]::Round($appFile.Length / 1KB)) KB)"
    return
}

$packageApp = $manifest.Package.App

Write-Host "[$appType] $($appFile.FullName) ($([Math]::Round($appFile.Length / 1KB)) KB)"
Write-Host "[$appType] $($packageApp.Publisher) - $($packageApp.Name) $($packageApp.Version) (platform $($packageApp.Platform), application $($packageApp.Application), runtime $($packageApp.Runtime))"

# Compare the manifest against the app.json PreCompileApp.ps1 produced. AL-Go fills in build and
# revision, so only major.minor of the version can be compared - the rest must match exactly.
$appJsonPath = Join-Path "$($compilationParams.appProjectFolder)" 'app.json'
if (-not (Test-Path $appJsonPath -PathType Leaf)) {
    Write-Host "::warning::[$appType] app.json not found at $appJsonPath - skipping verification"
    return
}

$app = Get-Content $appJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json

function Get-MajorMinor {
    Param([string] $version)

    $parts = "$version".Split('.')
    if ($parts.Count -lt 2) { return "$version" }
    return "$($parts[0]).$($parts[1])"
}

$mismatches = @()

$expectedMajorMinor = Get-MajorMinor $app.version
$actualMajorMinor   = Get-MajorMinor $packageApp.Version
if ($expectedMajorMinor -ne $actualMajorMinor) {
    $mismatches += "version $($packageApp.Version) does not start with $expectedMajorMinor"
}

@('platform', 'application', 'runtime') | ForEach-Object {
    $expected = "$($app.$_)"
    if ([string]::IsNullOrWhiteSpace($expected)) { return }

    # NavxManifest attributes are PascalCase
    $attribute = $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1)
    $actual = "$($packageApp.$attribute)"
    if ([string]::IsNullOrWhiteSpace($actual)) {
        Write-Host "::warning::[$appType] The manifest does not report $_ - cannot verify it against app.json ($expected)"
        return
    }
    if ($actual -ne $expected) {
        $mismatches += "$_ $actual does not match app.json ($expected)"
    }
}

# Verify the dependency pinning PreCompileApp.ps1 applied survived into the package
$manifestDependencies = @()
if ($manifest.Package.Dependencies) {
    $manifestDependencies = @($manifest.Package.Dependencies.Dependency)
}
foreach ($dependency in @($app.dependencies)) {
    if ($null -eq $dependency) { continue }

    $actual = $manifestDependencies | Where-Object { "$($_.Name)" -eq "$($dependency.name)" -and "$($_.Publisher)" -eq "$($dependency.publisher)" } | Select-Object -First 1
    if ($null -eq $actual) {
        # The compiler decides what ends up in the manifest and can resolve a dependency
        # implicitly (via platform/application), so a missing entry is not a mismatch
        continue
    }
    if ("$($actual.MinVersion)" -ne "$($dependency.version)") {
        $mismatches += "dependency $($dependency.name) [$($dependency.publisher)] resolved to $($actual.MinVersion) instead of $($dependency.version)"
    }
}

foreach ($mismatch in $mismatches) {
    Write-Host "::warning::[$appType] $mismatch"
}
if ($mismatches.Count -eq 0) {
    Write-Host "[$appType] Verified against app.json - version, platform, application, runtime and dependencies all match"
}

# Add repo-specific post-compilation steps here (extra artifacts, package inspection, reporting).
# Throw to fail the build; the .app has already been produced at $appFilePath.
