# This test owns only an empty ephemeral GitHub-hosted Windows profile.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Use an isolated Actions runner' }
$exe = (Resolve-Path "$PSScriptRoot/../release/windows/win-x64/ShiftSwitcher.exe").Path
$folder = Join-Path $env:LOCALAPPDATA 'VHVost/ShiftSwitcher'
if ((Test-Path $folder) -or (Get-Process ShiftSwitcher -ErrorAction SilentlyContinue)) { throw 'Requires a fresh profile' }
New-Item $folder -ItemType Directory | Out-Null
$settings = Join-Path $folder 'settings.json'
$license = Join-Path $folder 'license-state-v1.dat'
'{"AutomaticUpdates":false,"CorrectWhileTyping":true,"QuickUndo":true,"KnownWords":["voron"],"IgnoredWords":["mesh"]}' | Set-Content $settings -Encoding utf8NoBOM
Add-Type @'
using System.Runtime.InteropServices;
public static class HotkeyProbe {
    [DllImport("user32.dll", SetLastError=true)] public static extern bool RegisterHotKey(System.IntPtr window, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(System.IntPtr window, int id);
    public static bool Free(uint key) {
        if (!RegisterHotKey(System.IntPtr.Zero, 101, 3, key)) {
            if (Marshal.GetLastWin32Error() != 1409) throw new System.ComponentModel.Win32Exception();
            return false;
        }
        return UnregisterHotKey(System.IntPtr.Zero, 101);
    }
}
'@
foreach ($pass in 1,2) {
    if ($pass -eq 2) {
        $device = dotnet run --no-build --project "$PSScriptRoot/ShiftSwitcher.LicensingNativeChecks" -c Release -- --device | ConvertFrom-Json
        if (!$device.device) { throw 'First launch did not create an installation' }
        $config = Get-Content $settings -Raw | ConvertFrom-Json
        $config | Add-Member -NotePropertyName Shortcuts -NotePropertyValue @(@{Key=32;Modifiers=3},@{Key=90;Modifiers=3},@{Key=190;Modifiers=3})
        $config | ConvertTo-Json -Depth 4 | Set-Content $settings -Encoding utf8NoBOM
    }
    $before = (Get-FileHash $settings).Hash
    if (![HotkeyProbe]::Free(90) -or ![HotkeyProbe]::Free(32)) { throw 'Unexpected reserved hotkey in runner' }
    $app = Start-Process -FilePath $exe -PassThru
    try {
        for ($i=0; $i -lt 100; $i++) {
            Start-Sleep -Milliseconds 200
            $app.Refresh()
            if ($app.HasExited) { throw "Early exit: $($app.ExitCode)" }
            if ($app.MainWindowHandle -ne 0 -and (Test-Path $license)) { break }
        }
        if (!$app.Responding -or $app.MainWindowTitle -notlike 'Shift Switcher*' -or !(Test-Path $license)) { throw 'Window or license store not ready' }
        if ([HotkeyProbe]::Free(90) -or [HotkeyProbe]::Free(190)) { throw 'Missing undo or character hotkey' }
        if ([HotkeyProbe]::Free(32) -ne ($pass -eq 1)) { throw 'Custom key not applied on restart' }
        if ((Get-FileHash $settings).Hash -ne $before) { throw 'Startup modified preferences' }
    } finally {
        if (!$app.HasExited) { $app.Kill(); $app.WaitForExit() }
    }
}
$after = dotnet run --no-build --project "$PSScriptRoot/ShiftSwitcher.LicensingNativeChecks" -c Release -- --device | ConvertFrom-Json
if ($device.device -ne $after.device) { throw 'Installation did not survive restart' }
Write-Host "PASS: cold start, legacy preferences, custom shortcut, DPAPI installation retained across restart"
Get-FileHash $exe
