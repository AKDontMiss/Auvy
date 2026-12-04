# Install the Windows release build for the current user (no administrator
# rights needed).
#
#   .\tool\build_windows.ps1        build first: build\windows\x64\runner\Release
#   .\tool\install_windows.ps1      then install it
#   .\tool\install_windows.ps1 -Uninstall
#
# Installs into %LOCALAPPDATA%\Programs\Auvy, adds a Start menu and a desktop
# shortcut, and registers Auvy under Installed apps (Settings > Apps) with an
# uninstaller. Reinstalling replaces the program files; the app's own data (in
# %APPDATA%\Auvy) is never touched, so the library and sign-in carry over.

param([switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'build\windows\x64\runner\Release'
$target = Join-Path $env:LOCALAPPDATA 'Programs\Auvy'
$exe = Join-Path $target 'auvy.exe'
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Auvy.lnk'
$desktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Auvy.lnk'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Auvy'
# The app's identity to Windows, the same ID windows/runner/main.cpp declares.
# Windows names the app in its media panel ("Unknown app" without it) and groups
# its taskbar button through the shortcut that carries this ID.
$appId = 'Auvy.Desktop'

function Stop-Auvy {
    # Only the installed copy: a development run elsewhere is left alone.
    $targetPrefix = $target.TrimEnd('\') + '\'
    Get-Process auvy -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($targetPrefix, [StringComparison]::OrdinalIgnoreCase) } |
        ForEach-Object { $_ | Stop-Process -Force; $_.WaitForExit(5000) | Out-Null }
}

if ($Uninstall) {
    Stop-Auvy
    foreach ($p in @($startMenu, $desktop)) { if (Test-Path $p) { Remove-Item $p -Force } }
    if (Test-Path $uninstallKey) { Remove-Item $uninstallKey -Recurse -Force }
    if (Test-Path $target) { Remove-Item $target -Recurse -Force }
    Write-Output 'Auvy uninstalled. Its data in %APPDATA%\Auvy is kept.'
    return
}

if (-not (Test-Path (Join-Path $source 'auvy.exe'))) {
    throw "No release build at $source. Run .\tool\build_windows.ps1 first."
}

Stop-Auvy
if (Test-Path $target) { Remove-Item $target -Recurse -Force }
New-Item -ItemType Directory -Force $target | Out-Null
# The build folder also holds the linker's .lib and .exp files, which the app
# never loads.
Copy-Item (Join-Path $source '*') $target -Recurse -Force -Exclude '*.lib', '*.exp'
# The uninstaller lives with the program, so Installed apps can run it.
Copy-Item $PSCommandPath (Join-Path $target 'install_windows.ps1') -Force

# WScript.Shell cannot set a shortcut's app ID; the shell's own property store
# for the shortcut can (System.AppUserModel.ID).
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class AuvyShortcut {
    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    class ShellLink {}

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("0000010b-0000-0000-C000-000000000046")]
    interface IPersistFile {
        void GetClassID(out Guid id);
        [PreserveSig] int IsDirty();
        void Load([MarshalAs(UnmanagedType.LPWStr)] string file, uint mode);
        void Save([MarshalAs(UnmanagedType.LPWStr)] string file, [MarshalAs(UnmanagedType.Bool)] bool remember);
        void SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string file);
        void GetCurFile([MarshalAs(UnmanagedType.LPWStr)] out string file);
    }

    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct PropertyKey { public Guid FormatId; public uint PropertyId; }

    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(8)] public IntPtr Value;
        [FieldOffset(16)] public IntPtr Unused;
    }

    [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
    interface IPropertyStore {
        void GetCount(out uint count);
        void GetAt(uint index, out PropertyKey key);
        void GetValue(ref PropertyKey key, out PropVariant value);
        void SetValue(ref PropertyKey key, ref PropVariant value);
        void Commit();
    }

    public static void SetAppId(string path, string appId) {
        var link = new ShellLink();
        try {
            var file = (IPersistFile)link;
            file.Load(path, 2);  // STGM_READWRITE
            var key = new PropertyKey {
                FormatId = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"),
                PropertyId = 5,
            };
            var value = new PropVariant { Type = 31, Value = Marshal.StringToCoTaskMemUni(appId) };  // VT_LPWSTR
            try {
                var store = (IPropertyStore)link;
                store.SetValue(ref key, ref value);
                store.Commit();
            } finally {
                Marshal.FreeCoTaskMem(value.Value);
            }
            file.Save(path, true);
        } finally {
            Marshal.ReleaseComObject(link);
        }
    }
}
'@

$shell = New-Object -ComObject WScript.Shell
foreach ($p in @($startMenu, $desktop)) {
    $link = $shell.CreateShortcut($p)
    $link.TargetPath = $exe
    $link.WorkingDirectory = $target
    $link.IconLocation = "$exe,0"
    $link.Description = 'Auvy'
    $link.Save()
    [AuvyShortcut]::SetAppId($p, $appId)
}

$version = ((Get-Content (Join-Path $root 'pubspec.yaml') | Where-Object { $_ -match '^version:' }) -replace '^version:\s*', '' -replace '\+.*$', '').Trim()
$sizeKb = [int]((Get-ChildItem $target -Recurse -File | Measure-Object Length -Sum).Sum / 1KB)
New-Item -Path $uninstallKey -Force | Out-Null
$uninstallCommand = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$target\install_windows.ps1`" -Uninstall"
$values = @{
    DisplayName = 'Auvy'
    DisplayVersion = $version
    DisplayIcon = "$exe,0"
    InstallLocation = $target
    UninstallString = $uninstallCommand
    QuietUninstallString = $uninstallCommand
}
foreach ($k in $values.Keys) { Set-ItemProperty -Path $uninstallKey -Name $k -Value $values[$k] }
Set-ItemProperty -Path $uninstallKey -Name EstimatedSize -Value $sizeKb -Type DWord
Set-ItemProperty -Path $uninstallKey -Name NoModify -Value 1 -Type DWord
Set-ItemProperty -Path $uninstallKey -Name NoRepair -Value 1 -Type DWord

Write-Output "Auvy $version installed to $target"
Write-Output "Shortcuts: Start menu and desktop. Uninstall from Settings > Apps > Installed apps."
