# How fast, how large and how sharp the installed app is: starts, memory and processor time (C), ten thousand songs under the mouse
# wheel (A), and the pages at 200 percent (B). Under five minutes, on GitHub's throwaway machine only: it installs, takes the
# mouse and changes the screen's resolution and scale. Windows PowerShell 5.1, as an administrator. Keep this file ASCII.
param(
    [Parameter(Mandatory)] [string] $Setup,
    [Parameter(Mandatory)] [string] $Out,
    [string] $Tone = "$PSScriptRoot\tone.webm"
)
if ($env:GITHUB_ACTIONS -ne 'true') { Write-Host 'This script runs on GitHub''s machine only: it changes the screen and takes the mouse.'; exit 2 }
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase, System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Desk {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr window, int what, out Rect value, int size);
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int how);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr window, int x, int y, int width, int height, bool paint);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wide, IntPtr about);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, int data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int what);
    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW")] public static extern bool SystemParametersInfo(uint what, int number, IntPtr pointer, uint how);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(Point point, uint how);
    [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr monitor, int kind, out uint x, out uint y);
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint pathCount, [Out] byte[] paths, ref uint modeCount, [Out] byte[] modes, IntPtr topology);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo([In, Out] byte[] packet);
    [DllImport("user32.dll")] static extern int DisplayConfigSetDeviceInfo([In, Out] byte[] packet);

    // What Windows says the main screen's scale is now, in percent.
    public static int Percent() {
        uint x, y;
        GetDpiForMonitor(MonitorFromPoint(new Point(), 1), 0, out x, out y);
        return (int)(x * 100 / 96);
    }
    // An undocumented request about the first screen's scale: its adapter and number are the first 12 bytes of its path.
    static byte[] Packet(int type, int size) {
        uint paths, modes;
        if (GetDisplayConfigBufferSizes(2, out paths, out modes) != 0 || paths == 0) return null;
        byte[] path = new byte[paths * 72];
        byte[] mode = new byte[modes * 64];
        if (QueryDisplayConfig(2, ref paths, path, ref modes, mode, IntPtr.Zero) != 0) return null;
        byte[] packet = new byte[size];
        BitConverter.GetBytes(type).CopyTo(packet, 0);
        BitConverter.GetBytes(size).CopyTo(packet, 4);
        Array.Copy(path, 0, packet, 8, 12);
        return packet;
    }
    // In steps from the recommended scale: the lowest, the current, the highest.
    public static int[] Steps() {
        byte[] packet = Packet(-3, 32);
        if (packet == null || DisplayConfigGetDeviceInfo(packet) != 0) return null;
        return new int[] { BitConverter.ToInt32(packet, 20), BitConverter.ToInt32(packet, 24), BitConverter.ToInt32(packet, 28) };
    }
    public static int SetStep(int step) {
        byte[] packet = Packet(-4, 24);
        if (packet == null) return -1;
        BitConverter.GetBytes(step).CopyTo(packet, 20);
        return DisplayConfigSetDeviceInfo(packet);
    }
}
'@
[void][Desk]::SetProcessDpiAwarenessContext([IntPtr](-4))

$Out = (New-Item -ItemType Directory -Force $Out).FullName
$Setup = (Resolve-Path $Setup).Path
$Tone = (Resolve-Path $Tone).Path
$exe = "$env:LOCALAPPDATA\Programs\BoomBoom\BoomBoom.exe"
$work = (New-Item -ItemType Directory -Force "$env:TEMP\boomboom-measure").FullName
$preview = "$work\preview"
$script:failed = 0
$clockOfAll = [Diagnostics.Stopwatch]::StartNew()
$report = [ordered]@{ lines = New-Object System.Collections.Generic.List[string]; starts = [ordered]@{}; rest = [ordered]@{}
    playing = [ordered]@{}; frames = [ordered]@{}; memory = [ordered]@{}; scale = [ordered]@{} }

function Say([bool] $isRight, [string] $what) {
    $line = if ($isRight) { "ok      $what" } else { "not ok  $what" }
    $report.lines.Add($line)
    Add-Content "$Out\result.txt" $line
    if ($isRight) { Write-Host $line } else { $script:failed++; Write-Host "::error::$line" }
}
function Stop-Apps {
    Get-Process BoomBoom -ErrorAction SilentlyContinue | Stop-Process -Force
    for ($i = 0; $i -lt 50 -and (Get-Process BoomBoom -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 100 }
}
function Step([string] $what, [scriptblock] $step) {
    Write-Host "== $what at $([int]$clockOfAll.Elapsed.TotalSeconds) s"
    try { & $step } catch { Say $false "${what}: $($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))" }
    finally { Stop-Apps }
}
function Until([scriptblock] $true_, [double] $seconds = 8) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $true_)) {
        if ($clock.Elapsed.TotalSeconds -gt $seconds) { return $false }
        Start-Sleep -Milliseconds 200
    }
    return $true
}
function Lines([string] $trace, [string] $like) { @(Get-Content $trace -ErrorAction SilentlyContinue | Where-Object { $_ -like $like }) }
function Number([string] $text) { [double]::Parse($text, [Globalization.CultureInfo]::InvariantCulture) }

function Start-App([string] $words) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $start = @{ FilePath = $exe; PassThru = $true }
    if ($words) { $start.ArgumentList = $words }
    $process = Start-Process @start
    # Keeps the exit code readable after the app ended.
    [void]$process.Handle
    while ($process.MainWindowHandle -eq [IntPtr]::Zero) {
        if ($process.HasExited) { throw "the app ended by itself, code $($process.ExitCode)" }
        if ($clock.Elapsed.TotalSeconds -gt 30) { throw 'no window after 30 seconds' }
        Start-Sleep -Milliseconds 10
        $process.Refresh()
    }
    return @{ Process = $process; Window = $process.MainWindowHandle; Ms = $clock.ElapsedMilliseconds; Clock = $clock }
}
# The real app ends by WM_COMMAND with the number of WindowsParts.QuitCommand; closing only hides it. The preview ends when closed.
function Stop-App($app, [switch] $byCommand) {
    if (-not $app -or $app.Process.HasExited) { return }
    if ($byCommand) { [void][Desk]::PostMessage($app.Window, 0x0111, [IntPtr]0xB04, [IntPtr]::Zero) }
    else { [void]$app.Process.CloseMainWindow() }
    if (-not $app.Process.WaitForExit(10000)) { $app.Process.Kill(); $app.Process.WaitForExit() }
}

function Find-Id($app, [string] $id, [double] $seconds = 15) {
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $found = [System.Windows.Automation.AutomationElement]::FromHandle($app.Window).FindFirst([System.Windows.Automation.TreeScope]::Subtree, $condition)
            if ($found) { return $found }
        } catch [System.Windows.Automation.ElementNotAvailableException], [System.Runtime.InteropServices.COMException] { }
        Start-Sleep -Milliseconds 20
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $null
}
# Home's first shelf, or what it says when it could not load one.
function Find-Shelf($app, [double] $seconds = 30) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $window = [System.Windows.Automation.AutomationElement]::FromHandle($app.Window)
            foreach ($element in $window.FindAll([System.Windows.Automation.TreeScope]::Subtree, [System.Windows.Automation.Condition]::TrueCondition)) {
                $id = $element.Current.AutomationId
                if ($id -like 'Shelf.*' -or $id -eq 'home.Failed') { return $id }
            }
        } catch [System.Windows.Automation.ElementNotAvailableException], [System.Runtime.InteropServices.COMException] { }
        Start-Sleep -Milliseconds 100
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $null
}
function Press($app, [string] $id) {
    $element = Find-Id $app $id
    if (-not $element) { throw "nothing to press: $id" }
    $pattern = $null
    if ($element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref] $pattern)) { $pattern.Invoke() }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref] $pattern)) { $pattern.Select() }
    else { throw "cannot be pressed: $id" }
}

# The processes of the app's browser: all msedgewebview2.exe under it.
function Browser-Ids([int] $root) {
    $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name)
    $parents = @($root)
    $found = @()
    for ($depth = 0; $depth -lt 6 -and $parents.Count; $depth++) {
        $next = @($all | Where-Object { $parents -contains $_.ParentProcessId })
        $found += @($next | Where-Object { $_.Name -eq 'msedgewebview2.exe' } | ForEach-Object { [int]$_.ProcessId })
        $parents = @($next | ForEach-Object { $_.ProcessId })
    }
    return $found
}
function Times([int[]] $ids) {
    $times = @{}
    foreach ($process in Get-Process -Id $ids -ErrorAction SilentlyContinue) { $times[$process.Id] = $process.TotalProcessorTime.TotalMilliseconds }
    return $times
}
# Memory, and processor time over ten seconds in percent of one core: the app, and apart from it its browser. Shared pages count
# once for every browser process that has them, so the browser's working set reads high.
function Measure-Tree($app, [int] $seconds = 10) {
    $root = $app.Process.Id
    $ids = @($root) + @(Browser-Ids $root)
    $before = Times $ids
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Seconds $seconds
    $ids = @($root) + @(Browser-Ids $root)
    $passed = $clock.Elapsed.TotalMilliseconds
    $after = Times $ids
    $result = [ordered]@{}
    foreach ($part in 'app', 'browser') {
        $mine = @(Get-Process -Id $ids -ErrorAction SilentlyContinue | Where-Object { ($_.Id -eq $root) -eq ($part -eq 'app') })
        $spent = 0.0
        foreach ($process in $mine) { if ($after.ContainsKey($process.Id)) { $spent += $after[$process.Id] - [double]$before[$process.Id] } }
        $result[$part] = [ordered]@{
            processes = $mine.Count
            workingSetMB = [math]::Round([double]($mine | Measure-Object WorkingSet64 -Sum).Sum / 1MB, 1)
            privateMB = [math]::Round([double]($mine | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB, 1)
            cpuPercent = [math]::Round($spent / $passed * 100, 2)
        }
    }
    $kinds = @{}
    foreach ($one in Get-CimInstance Win32_Process -Property ProcessId, CommandLine) { $kinds[[int]$one.ProcessId] = $(if ($one.CommandLine -match '--(?:utility-sub-)?type=(\S+)(?:.*--utility-sub-type=(\S+))?') { "$($Matches[1]) $($Matches[2])".Trim() } else { 'main' }) }
    $result.who = (@($after.Keys | Where-Object { $after[$_] -gt [double]$before[$_] } | ForEach-Object { "$(if ($_ -eq $root) { 'app' } else { "browser $($kinds[$_])" }) $([math]::Round(($after[$_] - [double]$before[$_]) / $passed * 100, 2)) %" }) -join ', ')
    $result.cpuPercent = [math]::Round($result.app.cpuPercent + $result.browser.cpuPercent, 2)
    $result.privateMB = [math]::Round($result.app.privateMB + $result.browser.privateMB, 1)
    return $result
}
function Told-Tree($m) {
    return "app $($m.app.workingSetMB) MB working set, $($m.app.privateMB) MB private, $($m.app.cpuPercent) % of a core; " +
        "browser ($($m.browser.processes) processes) $($m.browser.workingSetMB) MB working set, $($m.browser.privateMB) MB private, $($m.browser.cpuPercent) %"
}

# C. Start, memory, processor: the real app, signed out, in a data folder of its own.
Step 'C install and start' {
    $run = Start-Process $Setup "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$Out\install.log`"" -PassThru
    [void]$run.Handle
    # Not -Wait: that also waits for updaters which the WebView2 installer leaves running.
    if (-not $run.WaitForExit(200000)) { $run.Kill(); throw 'the installer was not done' }
    if ($run.ExitCode -or -not (Test-Path $exe)) { throw "the installer ended with $($run.ExitCode)" }
    # The first question to UI Automation takes long by itself: not on the app's clock.
    [void][System.Windows.Automation.AutomationElement]::RootElement.Current.Name

    $starts = @()
    foreach ($i in 0..5) {
        $app = Start-App "--data `"$work\real`""
        $frame = if (Find-Id $app 'home.Title') { $app.Clock.ElapsedMilliseconds } else { $null }
        $shelf = Find-Shelf $app
        $starts += [ordered]@{ windowMs = $app.Ms; frameMs = $frame; shelfMs = $(if ($shelf) { $app.Clock.ElapsedMilliseconds }); shelf = $shelf }
        Stop-App $app -byCommand
        Start-Sleep -Seconds 1
    }
    $report.starts.all = $starts
    $first = $starts[0]
    Say ($first.windowMs -le 2000 -and $first.frameMs -and $first.frameMs -le 2000) ("C first start after installing: window after $($first.windowMs) ms, " +
        "Home's frame after $($first.frameMs) ms, first shelf or its failure after $($first.shelfMs) ms ($($first.shelf))")
    $later = @($starts[1..5])
    $told = @()
    $isRight = $true
    foreach ($key in 'windowMs', 'frameMs', 'shelfMs') {
        $sorted = @($later | ForEach-Object { $_[$key] } | Where-Object { $_ -ne $null } | Sort-Object)
        $told += "$key median $($sorted[[int][math]::Floor($sorted.Count / 2)]), longest $($sorted[-1]) ($($sorted.Count) of 5)"
        if ($key -ne 'shelfMs' -and ($sorted.Count -lt 5 -or $sorted[-1] -gt 2000)) { $isRight = $false }
    }
    Say $isRight "C five later starts: $($told -join '; ')"
}

Step 'C at rest' {
    $trace = "$Out\rest.txt"
    $app = Start-App "--data `"$work\real`" --trace `"$trace`""
    [void](Find-Shelf $app)
    # The hidden page keeps its frames for 45 seconds after its last work; the look for a newer version is over by then too.
    $rests = Until { [string](Lines $trace '* play: *' | Select-Object -Last 1) -like '*frames=no*' } 90
    Say $rests "C the hidden page rests after $([int]$app.Clock.Elapsed.TotalSeconds) s"
    foreach ($state in 'open', 'minimised', 'hidden') {
        if ($state -eq 'minimised') { [void][Desk]::ShowWindow($app.Window, 6) }
        if ($state -eq 'hidden') {
            [void][Desk]::ShowWindow($app.Window, 9)
            Start-Sleep -Seconds 1
            $app.Process.Refresh()
            [void]$app.Process.CloseMainWindow()
            if (-not (Until { -not [Desk]::IsWindowVisible($app.Window) })) { throw 'closing did not hide the window' }
        }
        Start-Sleep -Seconds 2
        # Three times ten seconds, judged together: one sample is a few ticks of a clock on a machine shared with others.
        $samples = @(1..3 | ForEach-Object { Measure-Tree $app })
        $m = $samples[-1]
        $report.rest[$state] = $samples
        $mean = [math]::Round(($samples | ForEach-Object { $_.cpuPercent } | Measure-Object -Average).Average, 2)
        Say ($mean -le 1 -and $m.privateMB -le 400) "C at rest, window ${state}: $mean % of a core over 30 s and $($m.privateMB) MB private together; by tens: $(($samples | ForEach-Object { "$($_.cpuPercent) % ($($_.who))" }) -join '; '); at the end $(Told-Tree $m)"
    }
    Stop-App $app -byCommand
}

# The tone plays twice (28 s): measured with the window open, then hidden behind its icon. --play-file starts no hidden page,
# so Home would turn its ring for ever.
foreach ($sound in 'as installed', 'everything on') {
    Step "C playing, sound $sound" {
        $data = (New-Item -ItemType Directory -Force "$work\tone-$($sound -replace ' ', '-')").FullName
        if ($sound -eq 'everything on') {
            # The names of SoundJson.cs and EqualizerStore.cs. Separation is heard only on a laptop's own loudspeakers.
            $chosen = '{"isEnabled":true,"mode":"graphic","gains":[6,5,3,1,0,0,1,3,4,5],"bass":6,"isFullSoundEnabled":true}'
            [IO.File]::WriteAllText("$data\settings.json", ([ordered]@{ 'sound.settingsVersion' = 2; 'sound.separation' = $true; 'sound.settings' = $chosen } | ConvertTo-Json -Compress))
        }
        $trace = "$Out\tone-$($sound -replace ' ', '-').txt"
        $app = Start-App "--play-file `"$Tone`" --page downloads --silent --data `"$data`" --trace `"$trace`""
        if (-not (Until { [bool]((Lines $trace '* play: *' | Select-Object -Last 1) -match 'phase=Playing position=0*[1-9]') } 30)) { throw 'the tone does not play' }
        foreach ($state in 'open', 'hidden') {
            if ($state -eq 'hidden') {
                [void]$app.Process.CloseMainWindow()
                if (-not (Until { -not [Desk]::IsWindowVisible($app.Window) })) { throw 'closing did not hide the window' }
                Start-Sleep -Seconds 1
            }
            $m = Measure-Tree $app
            $last = [string](Lines $trace '* play: *' | Select-Object -Last 1)
            $stillPlays = $last -match 'phase=Playing'
            $underruns = if ($last -match 'underruns=(\d+)') { [int]$Matches[1] } else { -1 }
            $device = if ($last -match 'output="([^"]*)"') { $Matches[1] } else { '-' }
            $report.playing["$sound, $state"] = $m
            $isRight = $stillPlays -and $underruns -eq 0 -and ($state -eq 'open' -or $m.cpuPercent -le 15)
            Say $isRight ("C playing, sound ${sound}, window ${state}: $($m.cpuPercent) % of a core, underruns $underruns, still playing $stillPlays, " +
                "output '$device'; $(Told-Tree $m)")
        }
        if ($sound -eq 'everything on') {
            Stop-App $app -byCommand
            $kept = (Get-Content "$data\settings.json" -Raw) -notlike '*sound.settings.damaged*'
            Say $kept "C the app read the settings that switch everything on: $kept (separation is not heard on this machine: no laptop loudspeakers)"
        }
        Stop-App $app -byCommand
    }
}

# A. Ten thousand songs under the wheel.
function Frame-Lines([string] $trace) { @(Lines $trace '* frames: *') }
function Wheel([int] $delta, [int] $everyMs, [double] $seconds) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $seconds) {
        [Desk]::mouse_event(0x0800, 0, 0, $delta, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds $everyMs
    }
}
function Point-At($app, $element) {
    [void][Desk]::SetForegroundWindow($app.Window)
    $box = $element.Current.BoundingRectangle
    [void][Desk]::SetCursorPos([int]($box.Left + $box.Width / 2), [int]($box.Top + $box.Height / 2))
    Start-Sleep -Milliseconds 300
}
# One scroll with real wheel turns, and what the app's --frames wrote about it.
function Scrolled([string] $what, $app, [string] $id, [string] $trace, [int] $delta, [int] $everyMs, [double] $seconds = 8) {
    $list = Find-Id $app $id
    if (-not $list) { throw "no $id" }
    $pattern = $list.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)
    if (-not $pattern.Current.VerticallyScrollable) { Say $true "A ${what}: nothing to scroll in this window"; return }
    Point-At $app $list
    $had = @(Frame-Lines $trace).Count
    $from = $pattern.Current.VerticalScrollPercent
    Wheel $delta $everyMs $seconds
    $to = $pattern.Current.VerticalScrollPercent
    [void](Until { @(Frame-Lines $trace).Count -gt $had } 5)
    $written = @(Frame-Lines $trace | Select-Object -Skip $had | ForEach-Object { $_ -replace '^.*? frames: ', '' })
    $longest = 0.0
    foreach ($line in $written) { if ($line -match 'longest ([0-9.]+) ms') { $longest = [math]::Max($longest, (Number $Matches[1])) } }
    $report.frames[$what] = $written
    Say ($written.Count -and $longest -le 250 -and $to -gt $from) ("A ${what}: scrolled from $([math]::Round($from, 1)) % to $([math]::Round($to, 1)) %; " +
        "$(if ($written.Count) { $written -join ' | ' } else { 'no frames line' })")
}
# The song rows in sight, asked for in one question. A row is filled when the words drawn in it are those of its name.
function Shown-Rows($list) {
    $request = New-Object System.Windows.Automation.CacheRequest
    foreach ($property in 'NameProperty', 'AutomationIdProperty', 'BoundingRectangleProperty', 'ControlTypeProperty') {
        $request.Add([System.Windows.Automation.AutomationElement]::$property)
    }
    $scope = $request.Activate()
    try {
        $found = @($list.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition))
        $box = $list.Current.BoundingRectangle
    } finally { $scope.Dispose() }
    $texts = @($found | Where-Object { $_.Cached.ControlType -eq [System.Windows.Automation.ControlType]::Text })
    $rows = 0
    $filled = 0
    $numbers = @()
    foreach ($row in $found) {
        if ($row.Cached.AutomationId -ne 'row.song') { continue }
        $at = $row.Cached.BoundingRectangle
        # Whole rows only: of one that is cut off, the title may be the part that is away.
        if ($at.IsEmpty -or $at.Height -lt 47 -or $at.Top -lt $box.Top -or $at.Bottom -gt $box.Bottom) { continue }
        $rows++
        $name = $row.Cached.Name
        if ($name -match ' (\d+), ') { $numbers += [int]$Matches[1] }
        foreach ($text in $texts) {
            $words = $text.Cached.Name
            $where_ = $text.Cached.BoundingRectangle
            if ($words -match ' \d+$' -and -not $where_.IsEmpty -and $where_.Top -ge $at.Top -and $where_.Bottom -le $at.Bottom -and $name.StartsWith("$words, ")) { $filled++; break }
        }
    }
    $sorted = @($numbers | Sort-Object)
    return @{ Rows = $rows; Filled = $filled; First = $sorted[0]; Last = $sorted[-1] }
}
function Jump([string] $what, $list, [double] $percent, [int] $from, [int] $to) {
    $pattern = $list.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $pattern.SetScrollPercent(-1, $percent)
    do {
        $now = Shown-Rows $list
        $asked = $clock.ElapsedMilliseconds
        $isRight = $now.Rows -ge 1 -and $now.Filled -eq $now.Rows -and $now.Last -ge $from -and $now.Last -le $to
        if (-not $isRight) { Start-Sleep -Milliseconds 30 }
    } while (-not $isRight -and $asked -lt 3000)
    Say ($isRight -and $asked -le 1000) "A jump to ${what}: rows $($now.First) to $($now.Last) in view, $($now.Filled) of $($now.Rows) filled, after $asked ms (asking included)"
}
function Private-MB($app) {
    $app.Process.Refresh()
    return [math]::Round($app.Process.PrivateMemorySize64 / 1MB, 1)
}

Step 'screen' {
    if (Get-Command Set-DisplayResolution -ErrorAction SilentlyContinue) { Set-DisplayResolution -Width 1920 -Height 1080 -Force | Out-Null }
}

Step 'A ten thousand songs' {
    $trace = "$Out\frames-playlist.txt"
    $app = Start-App "--preview --page playlist:PLbb_tenthousand --size 1280x800 --frames --data `"$preview`" --trace `"$trace`""
    [void][Desk]::MoveWindow($app.Window, 40, 20, 1280, 800, $true)
    if (-not (Find-Id $app 'row.song' 30)) { throw 'no songs' }
    Start-Sleep -Seconds 2
    $list = Find-Id $app 'playlist.List'
    $report.memory.before = Private-MB $app
    Scrolled 'playlist, slowly' $app 'playlist.List' $trace -120 200
    $slow = Shown-Rows $list
    Say ($slow.Rows -ge 3 -and $slow.Filled -eq $slow.Rows) "A after the slow scroll $($slow.Filled) of $($slow.Rows) rows in view are filled"
    Scrolled 'playlist, fast' $app 'playlist.List' $trace -600 20
    $fast = Shown-Rows $list
    Say ($fast.Rows -ge 3 -and $fast.Filled -eq $fast.Rows) "A after the fast scroll $($fast.Filled) of $($fast.Rows) rows in view are filled"
    Jump 'the middle' $list 50 4850 5200
    Jump 'the end' $list 100 9990 10000
    Start-Sleep -Seconds 2
    $report.memory.after = Private-MB $app
    $pattern = $list.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)
    $rounds = @()
    foreach ($round in 1..3) {
        foreach ($percent in 0, 50) {
            $pattern.SetScrollPercent(-1, $percent)
            Point-At $app $list
            Wheel -600 20 1.5
        }
        $pattern.SetScrollPercent(-1, 100)
        Start-Sleep -Seconds 2
        $rounds += Private-MB $app
    }
    $report.memory.rounds = $rounds
    $grows = $rounds[2] -gt $rounds[1] -and $rounds[1] -gt $rounds[0] -and $rounds[2] - $rounds[0] -gt 30
    Say (-not $grows) "A private memory: $($report.memory.before) MB before scrolling, $($report.memory.after) MB after, after three more rounds $($rounds -join ', ') MB"
    Stop-App $app
}

foreach ($name in 'home', 'albums') {
    Step "A $name" {
        $trace = "$Out\frames-$name.txt"
        $app = Start-App "--preview --page $name --size 1280x800 --frames --data `"$preview`" --trace `"$trace`""
        [void][Desk]::MoveWindow($app.Window, 40, 20, 1280, 800, $true)
        if (-not (Find-Id $app "$name.List" 30)) { throw "no $name.List" }
        Start-Sleep -Seconds 2
        Scrolled "$name, slowly" $app "$name.List" $trace -120 200
        Stop-App $app
    }
}

# B. 200 percent.
$percents = 100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500
function Screen-Size { "$([Desk]::GetSystemMetrics(0))x$([Desk]::GetSystemMetrics(1))" }
# Every way Windows has that needs no signing out. Each says in one line what it did; true when the screen is at that scale.
function Set-Scale([int] $want) {
    $index = [array]::IndexOf($percents, $want)
    foreach ($way in 'DisplayConfigSetDeviceInfo', 'SystemParametersInfo SPI_SETLOGICALDPIOVERRIDE') {
        $told = @()
        foreach ($size in '3840x2160', '2560x1600', '2560x1440', '1920x1440', '1920x1200', '1920x1080') {
            $width, $height = $size.Split('x')
            try { Set-DisplayResolution -Width ([int]$width) -Height ([int]$height) -Force -ErrorAction Stop | Out-Null }
            catch { $told += "${size}: no such resolution here"; continue }
            Start-Sleep -Seconds 1
            $steps = [Desk]::Steps()
            # Without the scales, take 100 percent for the recommended one.
            $step = if ($steps) { $index + $steps[0] } else { $index }
            $offered = if ($steps) { "offers up to $($percents[$steps[2] - $steps[0]]) %" } else { 'does not tell its scales' }
            if ($steps -and $step -gt $steps[2]) { $told += "$(Screen-Size) $offered"; continue }
            $answer = if ($way -like 'DisplayConfig*') { [Desk]::SetStep($step) } else { [Desk]::SystemParametersInfo(0x009F, $step, [IntPtr]::Zero, 1) }
            Start-Sleep -Seconds 2
            $now = [Desk]::Percent()
            $told += "$(Screen-Size) $offered, step $step answered $answer, the screen is at $now %"
            if ($now -eq $want) {
                Say $true "B way $way for $want %: $($told -join '; ')"
                return $true
            }
        }
        # Not a fault by itself: the next way, or the smaller scale, may work.
        Say $true "B way $way for $want % did not work: $($told -join '; ')"
    }
    return $false
}
function Photograph($app, [string] $file) {
    [void][Desk]::SetForegroundWindow($app.Window)
    Start-Sleep -Milliseconds 700
    $rect = New-Object Desk+Rect
    # 9: the frame as it is seen, without the invisible border for resizing.
    [void][Desk]::DwmGetWindowAttribute($app.Window, 9, [ref] $rect, 16)
    $picture = New-Object System.Drawing.Bitmap ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)
    try {
        $graphics = [System.Drawing.Graphics]::FromImage($picture)
        $graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0, $picture.Size)
        $graphics.Dispose()
        $picture.Save("$Out\$file.png", [System.Drawing.Imaging.ImageFormat]::Png)
    } finally { $picture.Dispose() }
}
$pages = @(
    @{ name = 'home'; page = 'home'; id = 'Page.home' }
    @{ name = 'search'; page = 'search:juniper'; id = 'row.song' }
    @{ name = 'explore'; page = 'explore'; id = 'Shelf.new' }
    @{ name = 'liked'; page = 'playlist:LM'; id = 'row.song' }
    @{ name = 'album'; page = 'album:MPREb_velour'; id = 'row.song' }
    @{ name = 'artist'; page = 'artist:UCbbjunipervale'; id = 'artist.Title' }
    @{ name = 'top'; page = 'top'; id = 'row.song' }
    @{ name = 'history'; page = 'history'; id = 'row.song' }
    @{ name = 'downloads'; page = 'downloads'; id = 'row.song' }
    @{ name = 'settings'; page = 'settings'; id = 'settings.Title' }
    @{ name = 'equalizer'; page = 'equalizer'; id = 'sound.graph' }
    @{ name = 'home-playing'; page = 'home'; click = 'card.song'; id = 'player.playPause' }
    @{ name = 'nowplaying'; click = 'player.cover'; id = 'nowPlaying.Close' }
)
# Each page in a window of the given size, or one that fills the screen. `$scale`: what the app must say it got.
function Walk-Pages([string] $label, [string] $size, [double] $scale) {
    $app = $null
    $trace = "$Out\pages-$label.txt"
    foreach ($page in $pages) {
        try {
            if ($page.page) {
                Stop-App $app
                $words = "--preview --page $($page.page) --data `"$preview`" --trace `"$trace`""
                if ($size) { $words += " --size $size" }
                $app = Start-App $words
                if (-not $size) { [void][Desk]::ShowWindow($app.Window, 3) }
            }
            if ($page.click) { Press $app $page.click }
            $there = [bool](Find-Id $app $page.id)
            Photograph $app "$($page.name)-$label"
            $said = [string](Lines $trace '* screen scale: *' | Select-Object -Last 1)
            $got = if ($said -match 'screen scale: ([0-9.]+)') { Number $Matches[1] } else { 0 }
            Say ($there -and $got -eq $scale) "B $($page.name), ${label}: $($page.id) there: $there, the app's scale: $got, window filled the screen: $(-not $size)"
        } catch { Say $false "B $($page.name), ${label}: $($_.Exception.Message)" }
    }
    Stop-App $app
}

Step 'B scale' {
    $trace = "$Out\across.txt"
    $open = Start-App "--preview --page home --size 1280x800 --data `"$preview`" --trace `"$trace`""
    [void](Find-Id $open 'Page.home')
    $first = [Desk]::Steps()
    try {
        $got = 0
        foreach ($want in 200, 175, 150) { if (Set-Scale $want) { $got = $want; break } }
        $report.scale.percent = $got
        if ($got) {
            Say ($got -ge 175) "B the screen is at $got % ($(Screen-Size)), the most that Windows offers there up to 200; covers are sized by the scale the trace shows"
            $told = Until { [bool](Lines $trace "* screen scale: $(($got / 100).ToString([Globalization.CultureInfo]::InvariantCulture))") } 10
            $open.Process.Refresh()
            $answers = -not $open.Process.HasExited -and $open.Process.Responding
            Photograph $open 'open-across-scale-change'
            Say ($told -and $answers) "B the app that was open across the change: it was told the new scale: $told, answers: $answers"
            Stop-App $open
            Walk-Pages "$got" '' ($got / 100)
        } else {
            Say $false 'B 200 percent could not be set without signing out, nor 150: the pages in the room a 200 percent screen leaves, at 100 percent'
            Stop-App $open
            Set-DisplayResolution -Width 1920 -Height 1080 -Force | Out-Null
            foreach ($size in '640x480', '960x540') { Walk-Pages $size $size 1 }
        }
    } finally {
        if ($first) { [void][Desk]::SetStep($first[1]) }
    }
}

Say $true "all done after $([int]$clockOfAll.Elapsed.TotalSeconds) s"
$report | ConvertTo-Json -Depth 8 | Set-Content "$Out\measure.json" -Encoding UTF8
if ($script:failed) { exit 1 }
exit 0
