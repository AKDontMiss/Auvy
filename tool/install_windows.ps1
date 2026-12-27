# Install Auvy on Windows via its standard Inno Setup installer.
#
#   .\tool\install_windows.ps1            # builds and runs Auvy-Setup-<ver>.exe
#   .\tool\install_windows.ps1 -Uninstall # runs Auvy's registered Inno uninstaller
#
# Delegating to the standard Inno Setup installer keeps one clean Windows
# installation, proper AppUserModelID/protocol registration, and avoids
# antivirus behavioral heuristics.

param([switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$target = Join-Path $env:LOCALAPPDATA 'Programs\Auvy'

if ($Uninstall) {
    $uninstaller = Join-Path $target 'unins000.exe'
    if (Test-Path $uninstaller) {
        Start-Process -FilePath $uninstaller -Wait
        return
    }
    Write-Output "No Inno Setup uninstaller found at $uninstaller. Uninstall Auvy from Settings > Apps > Installed apps."
    return
}

$pubspec = Get-Content (Join-Path $root 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*([0-9.]+)') {
    throw 'version not found in pubspec.yaml'
}
$version = $Matches[1]
$setup = Join-Path $root "build\release\Auvy-Setup-$version.exe"
if (-not (Test-Path $setup)) {
    Write-Output "Building Auvy-Setup-$version.exe via tool\release_windows.ps1..."
    & (Join-Path $PSScriptRoot 'release_windows.ps1') -Version $version
}
Write-Output "Launching $setup..."
Start-Process -FilePath $setup -Wait
