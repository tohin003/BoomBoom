# Plays tone.webm in the installed app, and looks at what Windows makes of it: media controls, sleep, closing, a second start, the
# window's place. About a minute. Windows PowerShell 5.1, as an administrator (powercfg). Keep this file ASCII.
param(
    [Parameter(Mandatory)] [string] $Out,
    [string] $Exe = "$env:LOCALAPPDATA\Programs\BoomBoom\BoomBoom.exe",
    [string] $Tone = "$PSScriptRoot\tone.webm"
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Desk {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wide, IntPtr about);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool paint);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern uint RegisterWindowMessage(string name);
}
'@
$Out = (New-Item -ItemType Directory -Force $Out).FullName
$Tone = (Resolve-Path $Tone).Path
$trace = "$Out\trace.txt"
$words = "--play-file `"$Tone`" --silent --data `"$env:TEMP\boomboom-system`" --trace `"$trace`""
$script:failed = 0

function Check([string] $what, [bool] $isRight) {
    if ($isRight) { Write-Host "ok      $what" } else { $script:failed++; Write-Host "::error::$what" }
}
function Until([scriptblock] $true_, [double] $seconds = 8) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $true_)) {
        if ($clock.Elapsed.TotalSeconds -gt $seconds) { return $false }
        Start-Sleep -Milliseconds 200
    }
    return $true
}
function Lines([string] $like) { @(Get-Content $trace -ErrorAction SilentlyContinue | Where-Object { $_ -like $like }) }
function Position {
    if ((Lines '* play: *' | Select-Object -Last 1) -match 'phase=(\w+) position=([0-9.]+)') {
        $script:phase = $Matches[1]
        return [double]::Parse($Matches[2], [Globalization.CultureInfo]::InvariantCulture)
    }
    $script:phase = ''
    return -1
}
function In-Phase([string] $phase) { [void](Position); return $script:phase -eq $phase }
function Wait-For($work, [Type] $type) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' }
    $task = $asTask.MakeGenericMethod($type).Invoke($null, @($work))
    [void]$task.Wait(5000)
    return $task.Result
}
function Start-App {
    $app = Start-Process $Exe $words -PassThru
    [void]$app.Handle
    if (-not (Until { $app.Refresh(); $app.MainWindowHandle -ne [IntPtr]::Zero } 30)) { throw 'No window after 30 seconds' }
    return $app
}
function Quit-App($app, [IntPtr] $window) {
    # WM_COMMAND with the number of WindowsParts.QuitCommand.
    [void][Desk]::PostMessage($window, 0x0111, [IntPtr]0xB04, [IntPtr]::Zero)
    Check 'the app ends when it is told to quit' ($app.WaitForExit(10000))
    if ($app.HasExited) { Check "exit code $($app.ExitCode)" ($app.ExitCode -eq 0) } else { $app.Kill() }
}

$app = Start-App
$window = $app.MainWindowHandle
Check 'the file plays' (Until { In-Phase 'Playing' } 20)
Check 'every part was made' ([bool](Lines '*parts: hook=True media=True taskbar=True tray=True*'))
Lines '*parts:*'

$manager = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$properties = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$sessions = @((Wait-For ($manager::RequestAsync()) $manager).GetSessions())
Write-Host "media sessions: $(($sessions | ForEach-Object { $_.SourceAppUserModelId }) -join ', ')"
$session = $null
foreach ($each in $sessions) { if ((Wait-For ($each.TryGetMediaPropertiesAsync()) $properties).Title -eq 'Test tone') { $session = $each } }
Check 'Windows shows the song in one session' ($session -and $sessions.Count -eq 1)
Check 'the PC is kept awake while it plays' ([bool]((powercfg /requests) -match 'BoomBoom\.exe'))
if ($session) {
    [void](Wait-For ($session.TryPauseAsync()) ([bool]))
    Check 'the pause key pauses' (Until { In-Phase 'Paused' })
    Check 'the PC may sleep while it is paused' (-not ((powercfg /requests) -match 'BoomBoom\.exe'))
    [void](Wait-For ($session.TryChangePlaybackPositionAsync([long]120000000)) ([bool]))
    [void](Wait-For ($session.TryPlayAsync()) ([bool]))
    Check 'the play key plays, from the place that was asked for' (Until { (Position) -ge 12 -and $script:phase -eq 'Playing' })
    [void](Wait-For ($session.TrySkipNextAsync()) ([bool]))
    Check 'the next key starts the next song' (Until { (Position) -lt 6 -and $script:phase -eq 'Playing' })
}

[void]$app.CloseMainWindow()
Check 'closing hides the window' (Until { -not [Desk]::IsWindowVisible($window) })
$before = Position
Check 'and the music goes on' ((Until { (Position) -gt $before + 2 }) -and -not $app.HasExited)
# The note and the icon by the clock, for the eye.
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$picture = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
[System.Drawing.Graphics]::FromImage($picture).CopyFromScreen(0, 0, 0, 0, $picture.Size)
$picture.Save("$Out\closed.png", [System.Drawing.Imaging.ImageFormat]::Png)
# As Explorer says it after a new start, to every window.
[void][Desk]::PostMessage([IntPtr]0xFFFF, [Desk]::RegisterWindowMessage('TaskbarCreated'), [IntPtr]::Zero, [IntPtr]::Zero)

$second = Start-Process $Exe $words -PassThru
Check 'a second start ends by itself' ($second.WaitForExit(15000))
Check 'and brings the window back' (Until { [Desk]::IsWindowVisible($window) })
Check 'one process runs' (@(Get-Process BoomBoom).Count -eq 1)

[void][Desk]::MoveWindow($window, 30, 20, 940, 640, $true)
$was = New-Object Desk+Rect
[void][Desk]::GetWindowRect($window, [ref] $was)
Quit-App $app $window
$app = Start-App
$is = New-Object Desk+Rect
[void][Desk]::GetWindowRect($app.MainWindowHandle, [ref] $is)
$places = "$($was.Left) $($was.Top) $($was.Right) $($was.Bottom) / $($is.Left) $($is.Top) $($is.Right) $($is.Bottom)"
Check "the window comes back where it was: $places" (($places -split ' / ')[0] -eq ($places -split ' / ')[1])
Quit-App $app $app.MainWindowHandle
Check 'nothing was written as a fault' (-not (Lines '*fault in*'))
if ($script:failed) { exit 1 }
exit 0
