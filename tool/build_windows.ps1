# Build (or run) the Windows app with every setting it expects.
#
#   .\tool\build_windows.ps1                       release build, build\windows\x64\runner\Release
#   .\tool\build_windows.ps1 -Run                  debug run with logs (flutter run -d windows)
#   .\tool\build_windows.ps1 -Run -Mode profile    optimised like release, logs kept: judge
#                                                  speed here, never in debug (JIT, checks)
#
# Optional extra defines, as in build_android.sh:
#
#   .\tool\build_windows.ps1 -ExtraDefine AUVY_DEBUG_LOG=true
#
# The counterpart of build_android.sh (Android): the settings in .env are passed
# as --dart-define, compiled into the binary, never bundled as a file, with the
# same refusal of anything named like a secret.
#
# Windows also needs Firebase's settings as defines: the phones read them from
# android/app/google-services.json and ios/Runner/GoogleService-Info.plist, and
# Windows has no such file. They are read here from google-services.json (the
# same project) and passed as AUVY_FIREBASE_* (see DesktopPlatform.firebaseOptions).
# None is a secret: every APK carries the same values. Without them the app runs
# with cloud backup off.

param(
    [switch]$Run,
    [ValidateSet('debug', 'profile')]
    [string]$Mode = 'debug',
    # Each entry is a bare NAME=VALUE, appended as an extra --dart-define.
    [string[]]$ExtraDefine = @()
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$defines = @()

$envFile = Join-Path $root '.env'
if (Test-Path $envFile) {
    foreach ($line in Get-Content $envFile) {
        $trimmed = $line.Trim()
        if ($trimmed -eq '' -or $trimmed.StartsWith('#')) { continue }
        $idx = $trimmed.IndexOf('=')
        if ($idx -lt 1) { continue }
        $name = $trimmed.Substring(0, $idx).Trim()
        $value = $trimmed.Substring($idx + 1).Trim()
        if ($value.Length -ge 2 -and
            (($value.StartsWith('"') -and $value.EndsWith('"')) -or
             ($value.StartsWith("'") -and $value.EndsWith("'")))) {
            $value = $value.Substring(1, $value.Length - 2)
        }
        if ($value -eq '') {
            Write-Host "  $name is empty in .env - skipping"
            continue
        }
        if ($name -match '(?i)SECRET|PASSWORD|PRIVATE|TOKEN|API_KEY') {
            throw "REFUSING - '$name' looks like a secret, and every define is readable inside the app. Keep it on the Worker."
        }
        $defines += "--dart-define=$name=$value"
        Write-Host "  $name supplied ($($value.Length) chars)"
    }
} else {
    Write-Host "No .env found. Building WITHOUT the Worker host - sign-in cannot reach the backend."
}

$firebaseFile = Join-Path $root 'android\app\google-services.json'
if (Test-Path $firebaseFile) {
    $config = Get-Content $firebaseFile -Raw | ConvertFrom-Json
    $client = $config.client | Select-Object -First 1
    $firebase = [ordered]@{
        AUVY_FIREBASE_PROJECT_ID = $config.project_info.project_id
        AUVY_FIREBASE_SENDER_ID  = $config.project_info.project_number
        AUVY_FIREBASE_BUCKET     = $config.project_info.storage_bucket
        AUVY_FIREBASE_APP_ID     = $client.client_info.mobilesdk_app_id
        AUVY_FIREBASE_KEY        = ($client.api_key | Select-Object -First 1).current_key
    }
    foreach ($entry in $firebase.GetEnumerator()) {
        if ([string]::IsNullOrWhiteSpace($entry.Value)) { continue }
        $defines += "--dart-define=$($entry.Key)=$($entry.Value)"
        Write-Host "  $($entry.Key) supplied"
    }
} else {
    Write-Host "No google-services.json found. Building WITHOUT cloud backup."
}

foreach ($extra in $ExtraDefine) {
    if ($extra.Trim() -eq '') { continue }
    $defines += "--dart-define=$extra"
    Write-Host "  extra define: $($extra.Split('=')[0])"
}

# The Rust library (metadata_god) compiles its crates' source paths into its
# panic messages. Remapped so the exe names no folder under this user's home.
$env:CARGO_ENCODED_RUSTFLAGS = "--remap-path-prefix=$($env:USERPROFILE)=~"

# CMake 4 (Visual Studio 2026's) refuses a project that declares support for
# CMake older than 3.5, and Google's Firebase C++ SDK still declares 3.1. This
# lets it configure with 3.5's behaviour; CMake 3 ignores it.
if (-not $env:CMAKE_POLICY_VERSION_MINIMUM) { $env:CMAKE_POLICY_VERSION_MINIMUM = '3.5' }

# firebase_core unpacks Google's Firebase C++ SDK into build\windows\x64\extracted
# only when that folder is missing. After an upgrade it downloads the new zip
# but goes on compiling against the old folder, so a build could link an SDK
# older than the one firebase_core asks for. The version it asks for is read
# from the resolved package; an unpacked copy of any other version is removed,
# and the plugin unpacks the right one.
$extracted = Join-Path $root 'build\windows\x64\extracted'
$versionHeader = Join-Path $extracted 'firebase_cpp_sdk_windows\include\firebase\version.h'
$packageConfig = Join-Path $root '.dart_tool\package_config.json'
if ((Test-Path $versionHeader) -and (Test-Path $packageConfig)) {
    $core = (Get-Content $packageConfig -Raw | ConvertFrom-Json).packages |
        Where-Object { $_.name -eq 'firebase_core' } | Select-Object -First 1
    $wanted = ''
    if ($core) {
        $base = [Uri]((Join-Path $root '.dart_tool') + '\')
        $coreCmake = Join-Path ([Uri]::new($base, $core.rootUri)).LocalPath 'windows\CMakeLists.txt'
        if (Test-Path $coreCmake) {
            $wanted = [regex]::Match((Get-Content $coreCmake -Raw),
                'set\(FIREBASE_SDK_VERSION "([0-9.]+)"\)').Groups[1].Value
        }
    }
    $header = Get-Content $versionHeader -Raw
    $have = (@('MAJOR', 'MINOR', 'REVISION') | ForEach-Object {
        [regex]::Match($header, "FIREBASE_VERSION_$_ (\d+)").Groups[1].Value
    }) -join '.'
    if ($wanted -eq '') {
        Write-Host "  Firebase C++ SDK: could not read the version firebase_core wants; using the unpacked $have"
    } elseif ($have -ne $wanted) {
        Write-Host "  Firebase C++ SDK: unpacked $have, firebase_core wants $wanted - removing the old copy"
        Remove-Item -Recurse -Force $extracted
    }
}

Write-Host ''
# Flutter and CMake print warnings on stderr. With this script's output
# redirected (a log file), Windows PowerShell turns each stderr line into an
# error record, and under 'Stop' the first CMake warning ended the build. The
# exit code is what decides success from here.
$ErrorActionPreference = 'Continue'
if ($Run) {
    & flutter run -d windows "--$Mode" @defines
    exit $LASTEXITCODE
}

Write-Host 'Building the Windows release...'
& flutter build windows --release @defines
if ($LASTEXITCODE -ne 0) { throw "flutter build failed with exit code $LASTEXITCODE" }
$exe = Join-Path $root 'build\windows\x64\runner\Release\auvy.exe'
if (Test-Path $exe) {
    Write-Host ''
    Write-Host "Built $exe (the whole Release folder is the app)"
}
