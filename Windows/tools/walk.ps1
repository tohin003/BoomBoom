# Installs BoomBoom, goes through its pages in light and dark, photographs and measures them, and uninstalls it.
# Runs in Windows PowerShell 5.1. Keep this file ASCII: 5.1 reads it in the PC's own code page.
#
# pages.json is a list of { name, page | click, ids }:
#   page   starts the app anew with --page <page>
#   click  presses the element with this AutomationId in the app that is already open
#   scroll scrolls the list with this AutomationId to its end
#   ids    the AutomationIds which must then be on the page
#   measure  true: its processor time and memory go into the report
param(
    [Parameter(Mandatory)] [string] $Setup,
    [Parameter(Mandatory)] [string] $Pages,
    [Parameter(Mandatory)] [string] $Out,
    [string[]] $Themes = @('dark', 'light'),
    # Several machines can share the pages: this one takes every Of-th start of the app, with what is clicked in it.
    [int] $Part = 1,
    [int] $Of = 1,
    [int] $Width = 1280,
    [int] $Height = 800
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Native {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr window, int what, out Rect value, int size);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
}
'@
[void][Native]::SetProcessDpiAwarenessContext([IntPtr](-4))

$Out = (New-Item -ItemType Directory -Force $Out).FullName
$Setup = (Resolve-Path $Setup).Path
$start = -1
$list = @(Get-Content $Pages -Raw | ConvertFrom-Json | ForEach-Object { $_ } | Where-Object { if ($_.page) { $start++ }; $start % $Of -eq $Part - 1 })
$data = Join-Path $env:TEMP 'boomboom-walk'
$exe = Join-Path $env:LOCALAPPDATA 'Programs\BoomBoom\BoomBoom.exe'
$failures = New-Object System.Collections.Generic.List[string]
$report = [ordered]@{ starts = @(); pages = @(); load = $null; playing = [ordered]@{}; failures = $failures }
$script:app = $null

function Fail([string] $text) {
    $failures.Add($text)
    Write-Host "::error::$text"
}

function Find([string] $id, [double] $seconds = 10) {
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $script:app.Refresh()
        if ($script:app.HasExited) { throw "The app ended by itself, code $($script:app.ExitCode)" }
        if ($script:app.MainWindowHandle -ne [IntPtr]::Zero) {
            # The tree changes while it is read; an element that went away is simply looked for again.
            try {
                $window = [System.Windows.Automation.AutomationElement]::FromHandle($script:app.MainWindowHandle)
                $found = $window.FindFirst([System.Windows.Automation.TreeScope]::Subtree, $condition)
                if ($found) { return $found }
            } catch [System.Windows.Automation.ElementNotAvailableException], [System.Runtime.InteropServices.COMException] { }
        }
        Start-Sleep -Milliseconds 20
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $null
}

function Press([string] $id) {
    $element = Find $id
    if (-not $element) { throw "Nothing to press: $id" }
    $pattern = $null
    if ($element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref] $pattern)) { $pattern.Invoke() }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref] $pattern)) { $pattern.Select() }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref] $pattern)) { $pattern.Toggle() }
    else { throw "Cannot be pressed: $id" }
}

function Close-App {
    if ($script:app -and -not $script:app.HasExited) {
        [void]$script:app.CloseMainWindow()
        if (-not $script:app.WaitForExit(5000)) { $script:app.Kill(); $script:app.WaitForExit() }
    }
    $script:app = $null
}

function Arguments([string] $theme, [string] $page) {
    $words = "--preview --theme $theme --size ${Width}x${Height} --data `"$data`" --trace `"$Out\trace.txt`""
    if ($page) { $words += " --page $page" }
    return $words
}

function Start-App([string] $theme, $page) {
    Close-App
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $script:app = Start-Process $exe (Arguments $theme $page.page) -PassThru
    # Keeps the exit code readable after the app ended.
    [void]$script:app.Handle
    while ($script:app.MainWindowHandle -eq [IntPtr]::Zero) {
        if ($script:app.HasExited) { throw "The app ended by itself, code $($script:app.ExitCode)" }
        if ($clock.Elapsed.TotalSeconds -gt 60) { throw 'No window after 60 seconds' }
        Start-Sleep -Milliseconds 10
        $script:app.Refresh()
    }
    $window = $clock.ElapsedMilliseconds
    $ready = if (Find $page.ids[-1] 30) { $clock.ElapsedMilliseconds } else { $null }
    $report.starts += [ordered]@{ page = $page.name; theme = $theme; windowMs = $window; readyMs = $ready }
}

function Photograph([string] $file) {
    $handle = $script:app.MainWindowHandle
    [void][Native]::SetForegroundWindow($handle)
    # Page changes are animated.
    Start-Sleep -Milliseconds 700
    $rect = New-Object Native+Rect
    # 9: the frame as it is seen, without the invisible border for resizing.
    [void][Native]::DwmGetWindowAttribute($handle, 9, [ref] $rect, 16)
    $picture = New-Object System.Drawing.Bitmap ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)
    try {
        $graphics = [System.Drawing.Graphics]::FromImage($picture)
        $graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0, $picture.Size)
        $graphics.Dispose()
        $picture.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
        $colours = @{}
        for ($x = 4; $x -lt $picture.Width - 4; $x += 7) {
            for ($y = 4; $y -lt $picture.Height - 4; $y += 7) { $colours[$picture.GetPixel($x, $y).ToArgb()] = $true }
        }
        return $colours.Count
    } finally { $picture.Dispose() }
}

function Measure-App {
    Start-Sleep -Seconds 3
    $script:app.Refresh()
    $before = $script:app.TotalProcessorTime.TotalMilliseconds
    Start-Sleep -Seconds 5
    $script:app.Refresh()
    return [ordered]@{
        workingSetMB = [math]::Round($script:app.WorkingSet64 / 1MB, 1)
        privateMB = [math]::Round($script:app.PrivateMemorySize64 / 1MB, 1)
        idleCpuPercentOfOneCore = [math]::Round(($script:app.TotalProcessorTime.TotalMilliseconds - $before) / 50, 2)
        cpuSinceStartMs = [math]::Round($script:app.TotalProcessorTime.TotalMilliseconds)
    }
}

function Step([string] $what, [scriptblock] $work) {
    Write-Host "== $what"
    try { & $work } catch { Fail "${what}: $($_.Exception.Message)" }
}

Step 'screen' {
    if (Get-Command Set-DisplayResolution -ErrorAction SilentlyContinue) { Set-DisplayResolution -Width 1920 -Height 1080 -Force | Out-Null }
}

Step 'install' {
    $run = Start-Process $Setup "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$Out\install.log`"" -PassThru
    [void]$run.Handle
    # Not -Wait: that also waits for updaters which the WebView2 installer leaves running.
    if (-not $run.WaitForExit(300000)) { throw 'not done after five minutes' }
    if ($run.ExitCode) { throw "code $($run.ExitCode)" }
    if (-not (Test-Path $exe)) { throw 'the app is not where it belongs' }
}

if (Test-Path $exe) {
    foreach ($theme in $Themes) {
        foreach ($page in $list) {
            Step "$($page.name), $theme" {
                if ($page.page -or -not $script:app -or $script:app.HasExited) { Start-App $theme $page }
                if ($page.click) { Press $page.click }
                if ($page.scroll) { (Find $page.scroll).GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern).SetScrollPercent(-1, 100) }
                $missing = @($page.ids | Where-Object { -not (Find $_) })
                $picture = "$($page.name)-$theme.png"
                $colours = Photograph (Join-Path $Out $picture)
                $report.pages += [ordered]@{ name = $page.name; theme = $theme; picture = $picture; colours = $colours; missing = $missing }
                if ($missing) { Fail "$($page.name), ${theme}: missing $($missing -join ', ')" }
                if ($colours -lt 12) { Fail "$($page.name), ${theme}: the window is blank ($colours colours)" }
            }
            if ($theme -eq 'dark' -and $page -eq $list[0] -and $script:app) { Step 'load' { $report.load = Measure-App } }
            if ($theme -eq 'dark' -and $page.measure) { Step "load, $($page.name)" { $report.playing[$page.name] = Measure-App } }
        }
        if ($theme -eq 'light') {
            Step 'a second start' {
                $second = Start-Process $exe (Arguments $theme $null) -PassThru
                if (-not $second.WaitForExit(15000)) { Fail 'The second start did not end' }
                $count = @(Get-Process BoomBoom -ErrorAction SilentlyContinue).Count
                if ($count -ne 1) { Fail "After a second start $count processes run" }
            }
        }
        Step 'close' { Close-App }
    }

    Step 'uninstall' {
        $folder = Split-Path $exe
        $kept = Join-Path $env:LOCALAPPDATA 'BoomBoom\walk-marker.txt'
        New-Item -ItemType Directory -Force (Split-Path $kept) | Out-Null
        Set-Content $kept 'the listener''s data'
        Start-Process (Join-Path $folder 'unins000.exe') '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        # The uninstaller goes on in a copy of itself, so its own end says nothing.
        for ($i = 0; $i -lt 120 -and (Test-Path $folder); $i++) { Start-Sleep -Milliseconds 500 }
        $left = @(
            $folder
            Join-Path ([Environment]::GetFolderPath('Programs')) 'BoomBoom.lnk'
            Join-Path ([Environment]::GetFolderPath('Desktop')) 'BoomBoom.lnk'
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{6B1C7F0E-52D7-4C0B-9B2E-6E0B4F3B7A11}_is1'
        ) | Where-Object { Test-Path $_ }
        if ($left) { Fail "Left behind: $($left -join ', ')" }
        if (-not (Test-Path $kept)) { Fail 'The uninstaller removed the listener''s data' }
    }
}

$report | ConvertTo-Json -Depth 6 | Set-Content (Join-Path $Out 'report.json') -Encoding UTF8
Get-Content (Join-Path $Out 'report.json')
if ($failures.Count) { exit 1 }
exit 0
