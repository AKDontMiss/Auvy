# Build the published Windows installer.
#
#   .\tool\release_windows.ps1 1.4.2        # -> build\release\Auvy-Setup-1.4.2.exe
#
# The counterpart of release_android.sh, for the same reasons: built from a
# clean checkout of the current commit in a neutral folder (C:\auvy-release-win),
# so a release is exactly what is committed and names no folder on this PC.
# Flutter compiles the project's own location into the app, so building in
# place would ship the user folder's name. Every file that goes into the
# installer is searched for this PC's user folder, and the release is refused
# if it appears anywhere.
#
# Needs: Visual Studio with "Desktop development with C++" (it also supplies
# the C++ runtime files bundled here) and Inno Setup 6 (https://jrsoftware.org).
#
# The installer is optionally Authenticode-signed when -SignCertThumbprint (or
# $env:AUVY_WIN_CERT_THUMBPRINT) is provided; otherwise Windows SmartScreen
# warns until enough people have installed it ("More info" -> "Run anyway").
# Detached ECDSA P-256 update signing (./tool/sign_update.sh -> .sig) is always
# required for in-app auto-updates.

param(
    [Parameter(Mandatory = $true)][string]$Version,
    # Where the clean checkout is built. Outside the user folder on purpose.
    [string]$WorkDir = "$($env:SystemDrive)\auvy-release-win",
    # Optional SHA-1 thumbprint of a Windows code-signing cert in CurrentUser\My
    # or LocalMachine\My for Authenticode signing (auvy.exe + installer).
    [string]$SignCertThumbprint = $env:AUVY_WIN_CERT_THUMBPRINT,
    [string]$TimestampUrl = 'http://timestamp.digicert.com',
    # Leaves the checkout, and the app folder that was packed, for inspection.
    # Remove it afterwards with: git worktree remove --force <WorkDir>
    [switch]$Keep
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

# git writes progress to stderr, which Windows PowerShell 5.1 turns into an
# error under 'Stop'; run it with 'Continue' and judge it by its exit code.
function Invoke-Git {
    param([string[]]$GitArgs, [switch]$AllowFail)
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & git @GitArgs 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    if ($code -ne 0 -and -not $AllowFail) {
        throw "git $($GitArgs -join ' ') failed ($code): $($out | Out-String)"
    }
    return ($out | Out-String)
}

# ── The version asked for must be the version built ─────────────────────────
$pubspec = Get-Content (Join-Path $root 'pubspec.yaml') -Raw
if ($pubspec -notmatch '(?m)^version:\s*([0-9.]+)\+(\d+)') { throw 'version not found in pubspec.yaml' }
$built = $Matches[1]
$build = $Matches[2]
if ($built -ne $Version) {
    throw "REFUSING - asked for $Version but pubspec.yaml says $built (bump it, commit, and run again)"
}

# ── The tools, found before anything is built ───────────────────────────────
$iscc = @(
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe')
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) {
    $onPath = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($onPath) { $iscc = $onPath.Source }
}
if (-not $iscc) { throw 'REFUSING - Inno Setup 6 is not installed (https://jrsoftware.org/isdl.php)' }

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vswhere)) { throw 'REFUSING - Visual Studio was not found' }
$vs = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1)
if (-not $vs) { throw 'REFUSING - Visual Studio has no C++ tools ("Desktop development with C++")' }
# The C++ runtime Auvy and its plugins are built against, which Microsoft lets
# apps carry next to their exe: a PC without the Visual C++ Redistributable
# then still starts Auvy. (The Universal CRT is part of Windows 10 and 11.)
$crt = Get-ChildItem (Join-Path $vs 'VC\Redist\MSVC') -Directory -ErrorAction SilentlyContinue |
    Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending |
    ForEach-Object { Get-ChildItem (Join-Path $_.FullName 'x64') -Directory -Filter 'Microsoft.VC14*.CRT' -ErrorAction SilentlyContinue } |
    Select-Object -First 1
if (-not $crt) { throw 'REFUSING - the Visual C++ runtime files were not found under Visual Studio' }
$dumpbin = Get-ChildItem (Join-Path $vs 'VC\Tools\MSVC') -Directory |
    Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending |
    ForEach-Object { Join-Path $_.FullName 'bin\Hostx64\x64\dumpbin.exe' } |
    Where-Object { Test-Path $_ } | Select-Object -First 1

# ── Only committed code goes out ────────────────────────────────────────────
$status = Invoke-Git @('status', '--porcelain')
if ($status.Trim() -ne '') {
    throw 'REFUSING - commit or stash your changes first: a release is built from the committed code'
}

# ── A clean checkout of this commit in the neutral folder ───────────────────
$null = Invoke-Git @('worktree', 'remove', '--force', $WorkDir) -AllowFail
if (Test-Path $WorkDir) { Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue }
if (Test-Path $WorkDir) {
    throw "REFUSING - $WorkDir is left from an earlier run and is in use. Close what holds it (an Auvy started from it?) and try again."
}
# Forgets a checkout whose folder was deleted by hand, which would otherwise
# make 'worktree add' refuse.
$null = Invoke-Git @('worktree', 'prune') -AllowFail
$null = Invoke-Git @('worktree', 'add', '--detach', $WorkDir, 'HEAD')
$commit = (Invoke-Git @('rev-parse', '--short', 'HEAD')).Trim()
Write-Host "Building $commit in $WorkDir"

$oldSdk = $env:FIREBASE_CPP_SDK_DIR
try {
    # What git doesn't carry: the build's settings (see build_windows.ps1).
    $envFile = Join-Path $root '.env'
    if (Test-Path $envFile) { Copy-Item $envFile (Join-Path $WorkDir '.env') }
    $firebaseFile = Join-Path $root 'android\app\google-services.json'
    if (Test-Path $firebaseFile) { Copy-Item $firebaseFile (Join-Path $WorkDir 'android\app\google-services.json') }

    # firebase_core downloads Google's Firebase C++ SDK (several GB unpacked)
    # into every fresh build folder. A development build's copy is used instead
    # when there is one; the plugin checks its version and downloads anyway if
    # it does not match.
    $devSdk = Join-Path $root 'build\windows\x64\extracted\firebase_cpp_sdk_windows'
    if (Test-Path (Join-Path $devSdk 'include\firebase\version.h')) { $env:FIREBASE_CPP_SDK_DIR = $devSdk }

    Push-Location $WorkDir
    try {
        & (Join-Path $WorkDir 'tool\build_windows.ps1')
    } finally {
        Pop-Location
    }

    $release = Join-Path $WorkDir 'build\windows\x64\runner\Release'
    if (-not (Test-Path (Join-Path $release 'auvy.exe'))) { throw 'no auvy.exe was built' }

    # The linker's leftovers name the build folders and are never loaded. Gone
    # before the search, so what is searched is exactly what is packed.
    Get-ChildItem $release -Recurse -File -Include '*.lib', '*.exp', '*.pdb', '*.ilk' | Remove-Item -Force

    foreach ($dll in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
        Copy-Item (Join-Path $crt.FullName $dll) (Join-Path $release $dll) -Force
    }

    # ── The licences the bundled native code asks to travel with it ─────────
    # Auvy's own (GPL-3.0); libmpv's notice and the LGPL it is under
    # (windows\licenses); and the notices of the two SDKs linked into auvy.exe,
    # taken from the copies this build used. Dart packages' notices are on the
    # app's own licence page.
    $licenses = Join-Path $release 'licenses'
    New-Item -ItemType Directory -Force -Path $licenses | Out-Null
    Copy-Item (Join-Path $WorkDir 'LICENSE') (Join-Path $licenses 'GPL-3.0.txt')
    Copy-Item (Join-Path $WorkDir 'windows\licenses\*') $licenses
    $sdkUsed = if ($env:FIREBASE_CPP_SDK_DIR) { $env:FIREBASE_CPP_SDK_DIR } else { Join-Path $WorkDir 'build\windows\x64\extracted\firebase_cpp_sdk_windows' }
    $webview2 = Get-ChildItem (Join-Path $WorkDir 'build\windows\x64') -Directory -Filter 'webview2-*' | Select-Object -First 1
    $notices = @{
        'Firebase C++ SDK.txt' = @(Join-Path $sdkUsed 'NOTICES')
        'WebView2 SDK.txt'     = @(if ($webview2) { Join-Path $webview2.FullName 'LICENSE.txt'; Join-Path $webview2.FullName 'NOTICE.txt' })
    }
    foreach ($n in $notices.GetEnumerator()) {
        if ($n.Value.Count -eq 0 -or ($n.Value | Where-Object { -not (Test-Path $_) })) {
            throw "REFUSING - the notices for '$($n.Key)' were not found in the build"
        }
        ($n.Value | ForEach-Object { Get-Content $_ -Raw }) -join "`r`n`r`n" |
            Set-Content (Join-Path $licenses $n.Key) -Encoding utf8
    }

    # ── Every C++ runtime file the app loads must be in the folder ──────────
    # A plugin built against a part of the runtime not copied above would start
    # on this PC (Visual Studio installs it) and fail on a listener's.
    if ($dumpbin) {
        $present = @{}
        Get-ChildItem $release -File | ForEach-Object { $present[$_.Name.ToLower()] = $true }
        $missing = @()
        foreach ($bin in Get-ChildItem $release -File -Include '*.exe', '*.dll' -Recurse) {
            $imports = & $dumpbin /nologo /dependents $bin.FullName |
                ForEach-Object { $_.Trim().ToLower() } |
                Where-Object { $_ -match '^(msvcp|vcruntime|concrt|vccorlib|vcomp)\S*\.dll$' }
            foreach ($i in $imports) { if (-not $present[$i]) { $missing += "$($bin.Name) -> $i" } }
        }
        if ($missing.Count -gt 0) {
            $missing | Select-Object -Unique | ForEach-Object { Write-Host "   $_" -ForegroundColor Red }
            throw 'REFUSING - the app needs C++ runtime files that are not bundled (add them to the list above)'
        }
    } else {
        Write-Host 'dumpbin not found - the C++ runtime check was skipped' -ForegroundColor Yellow
    }

    # ── Nothing private in the folder ───────────────────────────────────────
    $private = Get-ChildItem $release -Recurse -Force -File | Where-Object {
        $_.Name -in @('.env', 'key.properties', 'google-services.json', 'GoogleService-Info.plist', '.identity.local') -or
        $_.Extension -in @('.jks', '.keystore', '.pem', '.p12', '.pfx', '.mobileprovision')
    }
    if ($private) {
        $private | ForEach-Object { Write-Host "   $($_.FullName.Substring($release.Length + 1))" -ForegroundColor Red }
        throw 'REFUSING - private files ended up in the app folder'
    }

    # ── Optional Authenticode signing helper ────────────────────────────────
    $signTool = $null
    if (-not [string]::IsNullOrWhiteSpace($SignCertThumbprint)) {
        $SignCertThumbprint = ($SignCertThumbprint -replace '[^0-9A-Fa-f]', '')
        $kitRoots = @(
            (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'),
            (Join-Path $env:ProgramFiles 'Windows Kits\10\bin')
        ) | Where-Object { Test-Path $_ }
        foreach ($kr in $kitRoots) {
            $cand = Get-ChildItem $kr -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending |
                ForEach-Object { Join-Path $_.FullName 'x64\signtool.exe' } |
                Where-Object { Test-Path $_ } | Select-Object -First 1
            if ($cand) { $signTool = $cand; break }
        }
        if (-not $signTool) {
            $onPath = Get-Command signtool.exe -ErrorAction SilentlyContinue
            if ($onPath) { $signTool = $onPath.Source }
        }
        if (-not $signTool) {
            throw 'REFUSING - SignCertThumbprint was provided but signtool.exe was not found (install Windows 10/11 SDK)'
        }
    }
    function Invoke-AuthenticodeSign([string]$targetPath, [string]$description) {
        if (-not $signTool) { return }
        & $signTool sign /sha1 $SignCertThumbprint /fd SHA256 /tr $TimestampUrl /td SHA256 /d $description $targetPath
        if ($LASTEXITCODE -ne 0) { throw "REFUSING - signtool sign failed ($LASTEXITCODE) on $targetPath" }
        & $signTool verify /pa /q $targetPath
        if ($LASTEXITCODE -ne 0) { throw "REFUSING - signtool verify failed ($LASTEXITCODE) on $targetPath" }
    }

    # ── Refuse any file that still names this PC's user folder or identity ──
    # Searched in every file, both slash directions, any case, as plain text
    # and as UTF-16 (Windows keeps its own strings that way). Matches
    # release_android.sh / release_macos.sh / package_sideload_ipa.sh by also
    # scanning tool/.identity.local (team= and non-shipped block= entries) and
    # git config user.email without printing the matched secret value.
    $shippedAllowed = New-Object System.Collections.Generic.List[string]
    if (Test-Path $envFile) {
        foreach ($line in Get-Content $envFile) {
            $t = $line.Trim()
            if ($t -eq '' -or $t.StartsWith('#') -or -not $t.Contains('=')) { continue }
            $val = $t.Substring($t.IndexOf('=') + 1).Trim()
            if ($val -ne '') { $shippedAllowed.Add($val) }
        }
    }
    if (Test-Path $firebaseFile) {
        try {
            $fbRaw = Get-Content $firebaseFile -Raw
            foreach ($m in [regex]::Matches($fbRaw, '"([^"\\]*(?:\\.[^"\\]*)*)"')) {
                if ($m.Groups[1].Value -ne '') { $shippedAllowed.Add($m.Groups[1].Value) }
            }
        } catch {}
    }
    $shippedBlob = ($shippedAllowed -join "`n")

    $userDir = Split-Path -Leaf $env:USERPROFILE
    $plain = New-Object System.Collections.Generic.List[string]
    foreach ($p in @("\Users\$userDir", "/Users/$userDir", $env:USERPROFILE, ($env:USERPROFILE -replace '\\', '/'))) {
        if (-not [string]::IsNullOrWhiteSpace($p)) { $plain.Add($p) }
    }
    $identityFile = if ($env:AUVY_IDENTITY_FILE) { $env:AUVY_IDENTITY_FILE } else { Join-Path $root 'tool\.identity.local' }
    if (Test-Path $identityFile) {
        foreach ($rawLine in Get-Content $identityFile) {
            $line = $rawLine.TrimEnd("`r")
            if ($line -match '^team=(.+)$') {
                $v = ($Matches[1] -replace '\s', '')
                if ($v -ne '') { $plain.Add($v) }
            } elseif ($line -match '^block=(.+)$') {
                $v = ($Matches[1] -replace '\s', '')
                if ($v -ne '' -and $shippedBlob.IndexOf($v, [System.StringComparison]::Ordinal) -lt 0) {
                    $plain.Add($v)
                }
            }
        }
    }
    $gitEmail = (Invoke-Git @('config', 'user.email') -AllowFail).Trim()
    if ($gitEmail -ne '') { $plain.Add($gitEmail) }
    $uniquePlain = @($plain | Select-Object -Unique)
    $needles = @($uniquePlain) + @($uniquePlain | ForEach-Object { ($_.ToCharArray() | ForEach-Object { "$_`0" }) -join '' })
    $latin1 = [System.Text.Encoding]::GetEncoding(28591)
    function Find-Leaks([System.IO.FileInfo[]]$files, [string]$base) {
        $found = @()
        foreach ($f in $files) {
            $text = $latin1.GetString([System.IO.File]::ReadAllBytes($f.FullName))
            foreach ($n in $needles) {
                if ($text.IndexOf($n, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $found += $f.FullName.Substring($base.Length).TrimStart('\')
                    break
                }
            }
        }
        return $found
    }
    $shipped = @(Get-ChildItem $release -Recurse -File)
    $hits = Find-Leaks $shipped $release
    if ($hits.Count -gt 0) {
        Write-Host 'REFUSING - these files contain a user path or identifying string:' -ForegroundColor Red
        $hits | ForEach-Object { Write-Host "   $_" -ForegroundColor Red }
        throw 'installer not built'
    }

    if ($signTool) {
        Invoke-AuthenticodeSign (Join-Path $release 'auvy.exe') "Auvy $Version"
    }

    # ── The installer ───────────────────────────────────────────────────────
    $outDir = Join-Path $root 'build\release'
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    $final = Join-Path $outDir "Auvy-Setup-$Version.exe"
    if (Test-Path $final) { Remove-Item $final -Force }
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $iscc /Q "/DAppVersion=$Version" "/DSourceDir=$release" "/DOutputDir=$outDir" (Join-Path $WorkDir 'tool\windows_installer.iss')
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    if ($code -ne 0 -or -not (Test-Path $final)) { throw "Inno Setup failed ($code)" }

    if ($signTool) {
        Invoke-AuthenticodeSign $final "Auvy $Version Setup"
    }

    $item = Get-Item $final
    # The packed files are compressed, so this only sees the installer's own
    # header and strings; the folder search above is what covers the app.
    if ((Find-Leaks @($item) $outDir).Count -gt 0) {
        Remove-Item $final -Force
        throw 'REFUSING - the installer itself contains a user path or identifying string'
    }
    $hash = (Get-FileHash $final -Algorithm SHA256).Hash.ToLower()
    $shaFile = "$final.sha256"
    Set-Content -Path $shaFile -Value "$hash  Auvy-Setup-$Version.exe" -NoNewline -Encoding Ascii
    Write-Host ''
    Write-Host "wrote $final" -ForegroundColor Green
    Write-Host "  version : $Version ($build)"
    Write-Host "  files   : $($shipped.Count) ($('{0:N1}' -f (($shipped | Measure-Object Length -Sum).Sum / 1MB)) MB installed)"
    Write-Host "  size    : $($item.Length) bytes"
    Write-Host "  sha256  : $hash"
    Write-Host "  checked : no user path or identifying string in any file packed, nor in the installer header"
    if ($signTool) { Write-Host "  signed  : Authenticode verified (SHA-256 + timestamp)" -ForegroundColor Green }
    if ($Keep) { Write-Host "  kept    : $release" }
    Write-Host "  tag     : v$Version   <- the same release as the phone files"
    Write-Host "  next    : on the release Mac, ./tool/sign_update.sh Auvy-Setup-$Version.exe" -ForegroundColor Yellow
    Write-Host "            and upload the .sig with it: installed copies refuse an unsigned update"
} finally {
    $env:FIREBASE_CPP_SDK_DIR = $oldSdk
    Set-Location $root
    if (-not $Keep) {
        $null = Invoke-Git @('worktree', 'remove', '--force', $WorkDir) -AllowFail
        if (Test-Path $WorkDir) { Remove-Item -Recurse -Force $WorkDir -ErrorAction SilentlyContinue }
    }
}
