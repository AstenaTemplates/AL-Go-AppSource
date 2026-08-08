Param(
    [Parameter(Position = 0)]
    [string] $appType,
    [Parameter(Position = 1)]
    [ref] $compilationParams
)

$ErrorActionPreference = 'Stop'

# Target BC version for every app in this repo
$targetVersion     = '28.3.0.0'   # major.minor drive the app version; AL-Go fills build/revision
$targetPlatform    = '28.0.0.0'
$targetApplication = '28.3.0.0'
$targetRuntime     = '17.0'       # BC 27 == runtime 16.0 (major.minor only)

# Dependencies on apps from these publishers are pinned to $targetDependencyVersion.
# Microsoft's system, base and test-toolkit apps all carry the application version,
# and app.json dependency versions are a minimum, so 28.3.0.0 is satisfied by 28.3.<build>.<rev>.
$dependencyPublishers    = @('Microsoft')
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
