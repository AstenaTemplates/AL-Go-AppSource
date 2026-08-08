Param(
    [Parameter(Position = 0)]
    [string] $appType,
    [Parameter(Position = 1)]
    [ref] $compilationParams
)

$ErrorActionPreference = 'Stop'

# Target BC version for every app in this repo, read from the 'astenaBuildTargets' setting.
# AL-Go's ReadSettings action merges .github/AL-Go-Settings.json with the ALGoOrgSettings and
# ALGoRepoSettings GitHub variables and publishes the result in $env:Settings, so this picks up
# an org- or repo-level override for free.
#
# The values below are only the fallback for running outside a workflow (localDevEnv.ps1 /
# cloudDevEnv.ps1), where $env:Settings does not exist.
$buildTargets = [ordered]@{
    version              = '28.3.0.0'   # major.minor drive the app version; AL-Go fills build/revision
    platform             = '28.0.0.0'
    application          = '28.3.0.0'
    runtime              = '17.0'       # BC 28 == runtime 17.0 (major.minor only)
    dependencyPublishers = @('Microsoft')
}

if ($env:Settings) {
    $astenaBuildTargets = ($env:Settings | ConvertFrom-Json).astenaBuildTargets
    if ($null -ne $astenaBuildTargets) {
        foreach ($property in $astenaBuildTargets.PSObject.Properties) {
            if (-not $buildTargets.Contains($property.Name)) {
                Write-Host "::warning::Ignoring unknown astenaBuildTargets setting '$($property.Name)'"
                continue
            }
            $buildTargets[$property.Name] = $property.Value
        }
        Write-Host "Using astenaBuildTargets from settings"
    }
    else {
        Write-Host "::warning::astenaBuildTargets is not defined in the settings - falling back to the defaults in PreCompileApp.ps1"
    }
}
else {
    Write-Host "Settings environment variable is not set - falling back to the defaults in PreCompileApp.ps1"
}

# Never write a blank version into app.json - fail the build instead
@('version', 'platform', 'application', 'runtime') | ForEach-Object {
    if ([string]::IsNullOrWhiteSpace("$($buildTargets[$_])")) {
        throw "astenaBuildTargets.$_ is empty - refusing to update app.json"
    }
}

$targetVersion     = $buildTargets.version
$targetPlatform    = $buildTargets.platform
$targetApplication = $buildTargets.application
$targetRuntime     = $buildTargets.runtime

# Dependencies on apps from these publishers are pinned to $targetDependencyVersion.
# Microsoft's system, base and test-toolkit apps all carry the application version,
# and app.json dependency versions are a minimum, so 28.3.0.0 is satisfied by 28.3.<build>.<rev>.
$dependencyPublishers    = @($buildTargets.dependencyPublishers)
$targetDependencyVersion = $targetApplication

$appProjectFolder = $compilationParams.Value.appProjectFolder
$appJsonPath = Join-Path $appProjectFolder 'app.json'
if (-not (Test-Path $appJsonPath)) {
    throw "app.json not found at $appJsonPath"
}

$app = Get-Content $appJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json

# Add-Member -Force also creates the property when the source app.json omits it
$app | Add-Member -NotePropertyName 'version'     -NotePropertyValue $targetVersion     -Force
$app | Add-Member -NotePropertyName 'platform'    -NotePropertyValue $targetPlatform    -Force
$app | Add-Member -NotePropertyName 'application' -NotePropertyValue $targetApplication -Force
$app | Add-Member -NotePropertyName 'runtime'     -NotePropertyValue $targetRuntime     -Force

# Pin the version of every dependency published by one of $dependencyPublishers.
# -contains on strings is case-insensitive, so 'microsoft' matches too.
$updatedDependencies = @()
if ($null -ne $app.dependencies) {
    foreach ($dependency in @($app.dependencies)) {
        if ($null -eq $dependency) { continue }
        $publisher = "$($dependency.publisher)".Trim()
        if ($dependencyPublishers -contains $publisher) {
            if ("$($dependency.version)" -ne $targetDependencyVersion) {
                $updatedDependencies += "$($dependency.name) [$publisher] $($dependency.version) -> $targetDependencyVersion"
            }
            $dependency | Add-Member -NotePropertyName 'version' -NotePropertyValue $targetDependencyVersion -Force
        }
    }
}

$json = $app | ConvertTo-Json -Depth 99
[System.IO.File]::WriteAllText($appJsonPath, $json, [System.Text.UTF8Encoding]::new($false))

Write-Host "Updated app.json"
Write-Host "[$appType] $appJsonPath -> version $($app.version), platform $($app.platform), application $($app.application), runtime $($app.runtime)"
foreach ($updated in $updatedDependencies) {
    Write-Host "[$appType]   dependency $updated"
}
Write-Host "$app"
