# Uses everything in the installed app once, as a screen reader's user would (A: made-up songs; keys), looks at the real
# service's pages signed out (B: counts and seconds only), and reads back what must last after a new start.
# One "ok" or "not ok" line for each step, with what was seen; "--" is what cannot be seen this way. About four minutes.
# Windows PowerShell 5.1, a signed-in desktop. Keep this file ASCII: 5.1 reads it in the PC's own code page.
# Nothing of the real service (titles, names, pictures) is printed, saved or photographed: this log is public.
param(
    [Parameter(Mandatory)] [string] $Out,
    [string] $Exe = "$env:LOCALAPPDATA\Programs\BoomBoom\BoomBoom.exe"
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Drawing, System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Hand {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr window, int what, out Rect value, int size);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, IntPtr extra);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wide, IntPtr about);
}
'@
[void][Hand]::SetProcessDpiAwarenessContext([IntPtr](-4))

$Out = (New-Item -ItemType Directory -Force $Out).FullName
# New folders for each run, so nothing has to be deleted.
$run = [guid]::NewGuid().ToString('N')
$made = Join-Path $env:TEMP "boomboom-use-made-up-$run"
$real = Join-Path $env:TEMP "boomboom-use-real-$run"
$AE = [System.Windows.Automation.AutomationElement]
$Scope = [System.Windows.Automation.TreeScope]
$Types = [System.Windows.Automation.ControlType]
$dots = [string][char]0x2026
$script:failed = 0
$script:app = $null

# Saying

function Line([string] $text) {
    Write-Host $text
    Add-Content (Join-Path $Out 'use.txt') $text
}
function Seen([bool] $right, [string] $what) {
    $script:said = $true
    if ($right) { Line "ok      $($script:step): $what" } else { $script:failed++; Line "not ok  $($script:step): $what" }
}
function Skip([string] $what) { Line "--      $what" }
# A step goes wrong alone: the next one still runs.
function Step([string] $name, [scriptblock] $work) {
    $script:step = $name
    $script:said = $false
    try { & $work; if (-not $script:said) { Seen $false 'nothing was seen' } }
    catch { Seen $false "$($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))" }
}

# Finding and pressing

function Until([scriptblock] $__test, [double] $__seconds = 8) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        # The tree changes while it is read; an element that went away is simply looked for again.
        try { if (& $__test) { return $true } } catch { }
        Start-Sleep -Milliseconds 150
    } while ($clock.Elapsed.TotalSeconds -lt $__seconds)
    return $false
}
function AppWindows {
    if (-not $script:app -or $script:app.HasExited) { throw 'the app is not running' }
    $mine = New-Object System.Windows.Automation.PropertyCondition($AE::ProcessIdProperty, $script:app.Id)
    $AE::RootElement.FindAll($Scope::Children, $mine)
}
function Find([string] $id, $under = $null, [double] $seconds = 8) {
    $condition = New-Object System.Windows.Automation.PropertyCondition($AE::AutomationIdProperty, $id)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $roots = if ($under) { @($under) } else { @(AppWindows) }
            foreach ($root in $roots) {
                $found = $root.FindFirst($Scope::Subtree, $condition)
                if ($found) { return $found }
            }
        } catch [System.Windows.Automation.ElementNotAvailableException], [System.Runtime.InteropServices.COMException] { }
        Start-Sleep -Milliseconds 100
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $null
}
function Need([string] $id, $under = $null, [double] $seconds = 8) {
    $found = Find $id $under $seconds
    if (-not $found) { throw "not found: $id" }
    return $found
}
function Gone([string] $id, [double] $seconds = 8) { return (Until { -not (Find $id $null 0) } $seconds) }
function Kind($type, $under) {
    $condition = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $type)
    $roots = if ($under) { @($under) } else { @(AppWindows) }
    foreach ($root in $roots) { $root.FindAll($Scope::Descendants, $condition) }
}
function Named([string] $name, $type, $under = $null, [double] $seconds = 6) {
    $script:hit = $null
    [void](Until { $script:hit = @(Kind $type $under | Where-Object { $_.Current.Name -ceq $name })[0]; $script:hit } $seconds)
    return $script:hit
}
function Pattern($element, $kind) {
    $pattern = $null
    if ($element.TryGetCurrentPattern($kind::Pattern, [ref] $pattern)) { return $pattern }
    return $null
}
function Press($what, $under = $null) {
    $element = if ($what -is [string]) { Need $what $under } else { $what }
    if (-not $element) { throw 'nothing to press' }
    $id = $element.Current.AutomationId
    if ($p = Pattern $element ([System.Windows.Automation.InvokePattern])) { $p.Invoke() }
    elseif ($p = Pattern $element ([System.Windows.Automation.SelectionItemPattern])) { $p.Select() }
    elseif ($p = Pattern $element ([System.Windows.Automation.TogglePattern])) { $p.Toggle() }
    elseif ($p = Pattern $element ([System.Windows.Automation.ExpandCollapsePattern])) { $p.Expand() }
    else { throw "cannot be pressed through UI Automation: $id" }
    Start-Sleep -Milliseconds 250
}
function Name-Of([string] $id) { $e = Find $id $null 2; if ($e) { return $e.Current.Name } return '(gone)' }
function Switched($element) { return (Pattern $element ([System.Windows.Automation.TogglePattern])).Current.ToggleState.ToString() }
function Range([string] $id) { return (Pattern (Need $id) ([System.Windows.Automation.RangeValuePattern])).Current }
function Set-Range([string] $id, [double] $value) {
    (Pattern (Need $id) ([System.Windows.Automation.RangeValuePattern])).SetValue($value)
    Start-Sleep -Milliseconds 300
}
function Set-Text([string] $id, [string] $text) {
    (Pattern (Need $id) ([System.Windows.Automation.ValuePattern])).SetValue($text)
    Start-Sleep -Milliseconds 250
}
function Chosen([string] $id) {
    $box = Need $id
    $selection = Pattern $box ([System.Windows.Automation.SelectionPattern])
    if ($selection) { $all = @($selection.Current.GetSelection()); if ($all.Count) { return $all[0].Current.Name } }
    $open = Pattern $box ([System.Windows.Automation.ExpandCollapsePattern])
    $open.Expand(); Start-Sleep -Milliseconds 300
    $name = @(Kind $Types::ListItem $box | Where-Object { (Pattern $_ ([System.Windows.Automation.SelectionItemPattern])).Current.IsSelected } | ForEach-Object { $_.Current.Name })[0]
    $open.Collapse()
    return $name
}
function Choose([string] $id, [string] $item) {
    $box = Need $id
    $open = Pattern $box ([System.Windows.Automation.ExpandCollapsePattern])
    $open.Expand(); Start-Sleep -Milliseconds 300
    $entry = Named $item $Types::ListItem
    if (-not $entry) { throw "no choice '$item' in $id" }
    (Pattern $entry ([System.Windows.Automation.SelectionItemPattern])).Select()
    try { $open.Collapse() } catch { }
    Start-Sleep -Milliseconds 300
}

# Keys, as a keyboard sends them

function Front {
    $handle = $script:app.MainWindowHandle
    if ([Hand]::GetForegroundWindow() -ne $handle) {
        # A tap of Alt lets a script take the front.
        [Hand]::keybd_event(0x12, 0, 0, [IntPtr]::Zero); [Hand]::keybd_event(0x12, 0, 2, [IntPtr]::Zero)
        [void][Hand]::SetForegroundWindow($handle)
        Start-Sleep -Milliseconds 200
    }
    if ([Hand]::GetForegroundWindow() -ne $handle) { throw 'the window did not come to the front: keys cannot be tried' }
}
function Key([int[]] $keys) {
    Front
    foreach ($key in $keys) {
        $extended = if (($key -ge 0x25 -and $key -le 0x28) -or $key -eq 0x2E) { 1 } else { 0 }
        [Hand]::keybd_event($key, 0, $extended, [IntPtr]::Zero)
    }
    for ($i = $keys.Count - 1; $i -ge 0; $i--) {
        $extended = if (($keys[$i] -ge 0x25 -and $keys[$i] -le 0x28) -or $keys[$i] -eq 0x2E) { 1 } else { 0 }
        [Hand]::keybd_event($keys[$i], 0, ($extended -bor 2), [IntPtr]::Zero)
    }
    Start-Sleep -Milliseconds 120
}
# Letters and spaces only: the rest means something to SendKeys.
function Type-Words([string] $words) { Front; [System.Windows.Forms.SendKeys]::SendWait($words); Start-Sleep -Milliseconds 80 }

# The app

function Start-App([string] $words, [string] $page = '') {
    Stop-App
    if ($page) { $words += " --page $page" }
    $script:app = Start-Process $Exe "$words --size 1280x1000" -PassThru
    [void]$script:app.Handle
    if (-not (Until { $script:app.Refresh(); $script:app.MainWindowHandle -ne [IntPtr]::Zero } 40)) { throw 'no window after 40 seconds' }
    [void](Need 'Shell.Navigation' $null 30)
    Front
}
function Stop-App {
    if ($script:app -and -not $script:app.HasExited) {
        # WM_COMMAND with the number of WindowsParts.QuitCommand; the preview has no such part and just closes.
        [void][Hand]::PostMessage($script:app.MainWindowHandle, 0x0111, [IntPtr]0xB04, [IntPtr]::Zero)
        if (-not $script:app.WaitForExit(2000)) { [void]$script:app.CloseMainWindow() }
        if (-not $script:app.WaitForExit(10000)) { $script:app.Kill(); $script:app.WaitForExit() }
    }
    $script:app = $null
}
$preview = "--preview --data `"$made`" --trace `"$Out\trace-preview.txt`""
$live = "--silent --data `"$real`" --trace `"$Out\trace.txt`""

# Only for part A: there everything on the screen is made up.
function Photograph([string] $name) {
    try {
        Front
        Start-Sleep -Milliseconds 700
        $rect = New-Object Hand+Rect
        [void][Hand]::DwmGetWindowAttribute($script:app.MainWindowHandle, 9, [ref] $rect, 16)
        $picture = New-Object System.Drawing.Bitmap ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)
        $graphics = [System.Drawing.Graphics]::FromImage($picture)
        $graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0, $picture.Size)
        $graphics.Dispose()
        $picture.Save((Join-Path $Out "$name.png"), [System.Drawing.Imaging.ImageFormat]::Png)
        $picture.Dispose()
    } catch { Skip "no picture ${name}: $($_.Exception.Message)" }
}

# What is on the pages

function Title-Of([string] $name) { return ($name -split ', ')[0] }
function Bar {
    $name = Name-Of 'player.cover'
    if ($name -like 'Now Playing: *') { return (Title-Of $name.Substring(13)) }
    return ''
}
# The rows of a ListView: its entries are named "title, artists".
function Entries([string] $list) { @(Kind $Types::ListItem (Need $list) | Where-Object { $_.Current.Name -like '*, *' }) }
function Titles([string] $list) { @(Entries $list | ForEach-Object { Title-Of $_.Current.Name }) }
function ById([string] $id, $under = $null) {
    $condition = New-Object System.Windows.Automation.PropertyCondition($AE::AutomationIdProperty, $id)
    $roots = if ($under) { @($under) } else { @(AppWindows) }
    foreach ($root in $roots) { $root.FindAll($Scope::Descendants, $condition) }
}
function Open-Menu($row) {
    $more = @(Kind $Types::Button $row | Where-Object { $_.Current.Name -ceq 'More' })[0]
    if ($more) { Press $more }
    else {
        # The menu key, as on a keyboard without a mouse.
        Front; $row.SetFocus(); Key 0x5D
    }
    if (-not (Until { @(Kind $Types::MenuItem $null).Count } 4)) { throw 'no menu opened on a row' }
}
function Menu-Names { @(Kind $Types::MenuItem $null | ForEach-Object { $_.Current.Name }) }
function Menu-Pick([string] $what) {
    $entry = Find $what $null 1
    if (-not $entry) { $entry = Named $what $Types::MenuItem }
    if (-not $entry) { $seen = (Menu-Names) -join ' / '; Key 0x1B; throw "no '$what' in the menu, which has: $seen" }
    $open = Pattern $entry ([System.Windows.Automation.ExpandCollapsePattern])
    if ($open) { $open.Expand(); Start-Sleep -Milliseconds 400 } else { Press $entry }
}
function Confirm([string] $button) {
    $dialog = Need 'Dialog'
    $primary = Find 'PrimaryButton' $dialog 2
    if (-not $primary) { $primary = Named $button $Types::Button $dialog }
    if (-not (Until { $primary.Current.IsEnabled } 3)) { throw "'$button' stays disabled" }
    Press $primary
    if (-not (Gone 'Dialog' 10)) { throw "the question stays after '$button'" }
}
function Search-Box { @(Kind $Types::Edit (Need 'Shell.Search'))[0] }
function Suggestions {
    $list = Find 'SuggestionsList' $null 0
    if (-not $list) { return @() }
    @(Kind $Types::ListItem $list | ForEach-Object { $_.Current.Name })
}
function Volume {
    Press 'player.volume'
    $value = (Range 'player.volume.Slider').Value
    Key 0x1B
    return $value
}
function Sound-Name { return (Name-Of 'sound.presets') }
function Choose-Sound([string] $group, [string] $id, [string] $name) {
    Press 'sound.presets'
    Menu-Pick $group
    $entry = if ($id) { Need $id } else { Named $name $Types::MenuItem }
    Press $entry
    if (-not (Until { (Sound-Name) -eq "Sound: $name" } 3)) {
        # A screen reader's other way, should "select" not be a click.
        Key 0x1B
        Press 'sound.presets'; Menu-Pick $group
        Front; $(if ($id) { Need $id } else { Named $name $Types::MenuItem }).SetFocus(); Key 0x0D
    }
    Key 0x1B
}
function Save-Sound([string] $name) {
    Press 'sound.presets'
    Menu-Pick 'sound.preset.save'
    Set-Text 'Dialog.Name' $name
    Confirm 'Save'
}
function Points { @(Kind $Types::Slider (Need 'Page.equalizer') | Where-Object { $_.Current.AutomationId -match '^sound\.point\.\d+$' }) }
function Said($element) { return (Pattern $element ([System.Windows.Automation.ValuePattern])).Current.Value }

try {
    if (Get-Command Set-DisplayResolution -ErrorAction SilentlyContinue) { Set-DisplayResolution -Width 1920 -Height 1080 -Force | Out-Null }
} catch { Skip "the screen stays as it is: $($_.Exception.Message)" }

try {

Line '== A. made-up songs'

Step 'search, a suggestion' {
    Start-App $preview
    $box = Search-Box
    Front; $box.SetFocus()
    Type-Words 'low orb'
    $there = Until { (Suggestions) -ccontains 'low orbit' } 6
    # Enter all the same, so the next steps still have their results.
    if (-not $there) { Seen $false "the suggestions are: $((Suggestions) -join ' / ')"; Key 0x0D; return }
    Key 0x28; Key 0x0D
    [void](Until { (Name-Of 'search.Title') -like '*low orbit*' } 6)
    $title = Name-Of 'search.Title'
    Seen ($title -like '*low orbit*') "Down and Enter took it; the page says: $title"
}
Step 'search, a filter' {
    $chip = Need 'chip.0' (Need 'search.Filters' $null 15)
    Press $chip
    $all = Until { @(ById 'row.song').Count -ge 8 -and @(ById 'row.album').Count -eq 0 } 8
    Seen ($all -and (Switched $chip) -eq 'On') "chip '$($chip.Current.Name)' is $(Switched $chip), $(@(ById 'row.song').Count) song rows, $(@(ById 'row.album').Count) album rows"
}
Step 'search, a result starts' {
    $row = Need 'row.song'
    $title = Title-Of $row.Current.Name
    Press $row
    $shown = Until { (Bar) -ceq $title } 8
    Seen $shown "pressed '$title', the bar shows '$(Bar)'"
}
Step 'search, fast typing' {
    $box = Search-Box
    Front; $box.SetFocus()
    Key 0x11, 0x41; Key 0x2E
    Type-Words 'lo'
    Start-Sleep -Milliseconds 500
    foreach ($letter in 've s'.ToCharArray()) { Type-Words ([string]$letter) }
    Start-Sleep -Milliseconds 1200
    $older = @()
    $last = @()
    for ($i = 0; $i -lt 5; $i++) {
        $last = @(Suggestions)
        $older += @($last | Where-Object { $_ -notlike '*love s*' })
        Start-Sleep -Milliseconds 300
    }
    Seen ($last.Count -ge 1 -and $older.Count -eq 0) "after 'love s': $($last -join ' / '); older lines seen: $($older.Count) $(($older | Select-Object -Unique) -join ' / ')"
    Key 0x1B
}
Photograph '1-search'

Step 'queue, an album plays' {
    Start-App $preview 'album:MPREb_velour'
    Press (Need 'album.Play' $null 15)
    $rows = @(Titles 'album.List')
    Seen ((Until { (Bar) -ceq $rows[0] } 8) -and $rows.Count -ge 9) "$($rows.Count) rows, the bar shows '$(Bar)'"
}
Step 'queue, Play next and Add to queue' {
    $rows = @(Entries 'album.List')
    $script:next = Title-Of $rows[6].Current.Name
    $script:added = Title-Of $rows[8].Current.Name
    Open-Menu $rows[6]; Menu-Pick 'menu.next'
    Open-Menu (Entries 'album.List')[8]; Menu-Pick 'menu.queue'
    Press 'player.upNext'
    [void](Need 'upnext.List')
    [void](Until { @(ById 'queue.row').Count -ge 11 } 6)
    $queue = @(ById 'queue.row')
    $titles = @($queue | ForEach-Object { Title-Of $_.Current.Name })
    $now = @($queue | ForEach-Object { $_.Current.HelpText }).IndexOf('Playing now')
    Seen ($now -ge 0 -and $titles[$now + 1] -ceq $script:next -and $titles[-1] -ceq $script:added) `
        "$($titles.Count) in Up next, playing at $($now + 1); after it '$($titles[$now + 1])' (asked '$($script:next)'), last '$($titles[-1])' (asked '$($script:added)')"
}
Step 'queue, one taken out' {
    $before = @(ById 'queue.row')
    $victim = Title-Of $before[3].Current.Name
    Front; $before[3].SetFocus(); Key 0x2E
    $less = Until { @(ById 'queue.row').Count -eq $before.Count - 1 } 5
    Seen $less "Delete on '$victim': $($before.Count) before, $(@(ById 'queue.row').Count) after"
}
Skip 'undo after taking a song out of the queue: the app has none'
function Queue-Order { @(ById 'queue.row' | ForEach-Object { Title-Of $_.Current.Name }) -join '|' }
Step 'queue, Shuffle' {
    $before = Queue-Order
    Press 'player.shuffle'
    $on = Until { (Name-Of 'player.shuffle') -eq 'Shuffle on' -and (Queue-Order) -cne $before } 5
    Press 'player.shuffle'
    $back = Until { (Name-Of 'player.shuffle') -eq 'Shuffle off' -and (Queue-Order) -ceq $before } 5
    Seen ($on -and $back) "on changed the order: $on; off brought it back: $back ('$(Name-Of 'player.shuffle')')"
}
Step 'queue, Repeat' {
    $names = @(Name-Of 'player.repeat')
    foreach ($i in 1..3) { Press 'player.repeat'; $names += Name-Of 'player.repeat' }
    Seen (($names -join ' > ') -eq 'Repeat off > Repeat this song > Repeat once > Repeat off') ($names -join ' > ')
}
Step 'queue, next and previous' {
    $first = Bar
    Press 'player.next'
    [void](Until { (Bar) -cne $first } 5)
    $second = Bar
    Start-Sleep -Milliseconds 600
    Press 'player.previous'
    $back = Until { (Bar) -ceq $first } 5
    Seen ($second -ceq $script:next -and $back) "'$first' > next '$second' > previous '$(Bar)'"
}
Step 'seek' {
    [void](Until { (Range 'player.position').Maximum -gt 100 } 5)
    Set-Range 'player.position' 60
    Start-Sleep -Milliseconds 1200
    $at = (Range 'player.position').Value
    Seen ($at -ge 59 -and $at -le 70) "set to 60 s, 1.5 s later at $([int]$at) s"
}
Step 'volume and mute' {
    Press 'player.volume'
    Set-Range 'player.volume.Slider' 40
    $set = (Range 'player.volume.Slider').Value
    Press 'player.volume.Slider.Mute'
    $muted = "$((Range 'player.volume.Slider').Value) '$(Name-Of 'player.volume.Slider.Mute')'"
    Press 'player.volume.Slider.Mute'
    $again = "$((Range 'player.volume.Slider').Value) '$(Name-Of 'player.volume.Slider.Mute')'"
    Key 0x1B
    Seen ($set -eq 40 -and $muted -eq "0 'Unmute'" -and $again -eq "40 'Mute'") "set $set, muted $muted, again $again"
}
Photograph '2-queue'

function Row-Of([string] $title) { @(Entries 'album.List' | Where-Object { (Title-Of $_.Current.Name) -ceq $title })[0] }
Step 'like, in the bar, the row and Now Playing' {
    $script:liked = Bar
    # Some made-up songs are liked from the start.
    if ((Name-Of 'player.like') -eq 'Remove like') { Press 'player.like' }
    Press 'player.like'
    $bar = Name-Of 'player.like'
    Open-Menu (Row-Of $script:liked)
    $row = (Menu-Names) -ccontains 'Remove like'
    Key 0x1B
    Press 'player.cover'
    $playing = "'$(Name-Of 'nowPlaying.Title')', like button '$(Name-Of 'nowPlaying.like')'"
    Seen ($bar -eq 'Remove like' -and $row -and (Name-Of 'nowPlaying.like') -eq 'Remove like' -and (Name-Of 'nowPlaying.Title') -ceq $script:liked) `
        "bar '$bar', the row's menu offers Remove like: $row, Now Playing $playing"
}
Photograph '3-like'
Step 'like, taken back' {
    Press 'nowPlaying.like'
    $there = Name-Of 'nowPlaying.like'
    Press 'nowPlaying.Close'
    [void](Gone 'nowPlaying.Close')
    Open-Menu (Row-Of $script:liked)
    $row = (Menu-Names) -ccontains 'Like'
    Key 0x1B
    Seen ($there -eq 'Like' -and $row -and (Name-Of 'player.like') -eq 'Like') "Now Playing '$there', bar '$(Name-Of 'player.like')', the row's menu offers Like: $row"
}
Skip 'a like showing up in (and leaving) Liked songs: the made-up service keeps no likes; its list never changes. Rows carry no like mark, only their menu says it'

$long = 'Nav.playlist:PLbb_tenthousand'
Step 'playlist, make one' {
    Start-App $preview 'playlists'
    Press (Need 'playlists.New' $null 15)
    Set-Text 'Dialog.Name' 'Walk list'
    Confirm 'Create'
    $opened = [bool](Find 'Page.playlist' $null 10)
    Seen $opened "a playlist page opened, title '$(Name-Of 'playlist.Title')'"
}
Skip 'a new playlist in the sidebar: the made-up service does not keep it'
Step 'playlist, a song put in' {
    Press 'Nav.songs'
    [void](Need 'songs.List' $null 15)
    [void](Until { @(Entries 'songs.List').Count } 10)
    Open-Menu (Entries 'songs.List')[0]; Menu-Pick 'Save to playlist'
    $dialog = Need 'Dialog'
    [void](Need 'save.Row' $dialog 10)
    $target = @(ById 'save.Row' $dialog | Where-Object { $_.Current.Name -like 'Ten thousand songs*' })[0]
    Press $target
    $note = ''
    if (Until { @(Kind $Types::Text (Need 'Shell.Note' $null 1) | Where-Object { $_.Current.Name -like 'Saved to*' }).Count } 10) { $note = 'Saved to Ten thousand songs' }
    Open-Menu (Entries 'songs.List')[0]; Menu-Pick 'Save to playlist'
    $dialog = Need 'Dialog'
    [void](Need 'save.Row' $dialog 10)
    $holds = @(ById 'save.Row' $dialog | Where-Object { $_.Current.Name -like 'Ten thousand songs*' })[0].Current.Name
    Press (Named 'Cancel' $Types::Button $dialog)
    Seen ($note -and $holds -like '*already saved here') "note '$note'; asked again the list says '$holds'"
}
Step 'playlist, a song taken out' {
    Press $long
    [void](Need 'playlist.List' $null 20)
    [void](Until { @(Entries 'playlist.List').Count -gt 3 } 15)
    $first = (Titles 'playlist.List')[0]
    Open-Menu (Entries 'playlist.List')[0]; Menu-Pick 'menu.remove'
    $gone = Until { (Titles 'playlist.List')[0] -cne $first } 8
    Seen $gone "first row was '$first', is now '$((Titles 'playlist.List')[0])'"
}
Step 'playlist, renamed' {
    Press 'playlist.Edit'
    Set-Text 'Dialog.Name' 'Walk renamed'
    Confirm 'Save'
    $both = Until { (Name-Of $long) -eq 'Walk renamed' -and (Name-Of 'playlist.Title') -eq 'Walk renamed' } 15
    Seen $both "sidebar '$(Name-Of $long)', page '$(Name-Of 'playlist.Title')'"
}
Photograph '4-playlists'
Step 'playlist, deleted' {
    Press 'playlist.Delete'
    Confirm 'Delete'
    $gone = Gone $long 10
    Seen ($gone -and [bool](Find 'Page.playlists' $null 8)) "gone from the sidebar: $gone; back on the playlists page: $([bool](Find 'Page.playlists' $null 1))"
}

function Downloaded {
    Press 'Nav.downloads'
    $count = (Need 'downloads.Count' $null 15).Current.Name
    Key 0x12, 0x25
    [void](Need 'album.List' $null 10)
    if ($count -match '^(\d+) song') { return [int]$Matches[1] }
    throw "the count line reads '$count'"
}
Step 'download, a song from its menu' {
    Start-App $preview 'album:MPREb_velour'
    [void](Need 'album.List' $null 15)
    $script:before = Downloaded
    $script:single = (Titles 'album.List')[1]
    Open-Menu (Entries 'album.List')[1]; Menu-Pick 'menu.download'
    Open-Menu (Entries 'album.List')[1]
    $names = Menu-Names
    Key 0x1B
    $now = Downloaded
    Seen ($names -ccontains 'Remove download' -and $now -eq $script:before + 1) "row's menu offers Remove download: $($names -ccontains 'Remove download'); Downloads $($script:before) > $now songs"
}
Step 'download, an album from its page' {
    Press 'album.Download'
    $done = Until { (Name-Of 'album.Status') -like 'Downloaded*' } 15
    $line = Name-Of 'album.Status'
    Open-Menu (Entries 'album.List')[3]
    $row = (Menu-Names) -ccontains 'Remove download'
    Key 0x1B
    $script:withAlbum = Downloaded
    Seen ($done -and $row -and $script:withAlbum -gt $script:before + 1) "page '$line', another row's menu offers Remove download: $row, Downloads has $($script:withAlbum) songs"
}
Step 'download, on the Downloads page' {
    Press 'Nav.downloads'
    [void](Need 'downloads.List' $null 10)
    $there = Until { (Titles 'downloads.List') -ccontains $script:single } 6
    Seen $there "'$($script:single)' is a row there: $there; '$(Name-Of 'downloads.Count')'"
}
Photograph '5-downloads'
Step 'download, the album removed after the question' {
    Key 0x12, 0x25
    Press (Need 'album.Download' $null 10)
    Confirm 'Remove'
    $empty = Gone 'album.Status' 10
    $button = Name-Of 'album.Download'
    $now = Downloaded
    Seen ($empty -and $button -eq 'Download' -and $now -eq $script:before + 1) "button '$button', Downloads $($script:withAlbum) > $now songs (the song taken on its own stays)"
}
Step 'download, the song removed after the question' {
    Press 'Nav.downloads'
    [void](Need 'downloads.List' $null 10)
    $row = @(Entries 'downloads.List' | Where-Object { (Title-Of $_.Current.Name) -ceq $script:single })[0]
    if (-not $row) { throw "no row '$($script:single)' in sight" }
    Open-Menu $row; Menu-Pick 'menu.removeDownload'
    Confirm 'Remove'
    $back = Until { (Name-Of 'downloads.Count') -match "^$($script:before) song" } 8
    Seen $back "'$(Name-Of 'downloads.Count')', before it all began $($script:before) songs"
}

Step 'lyrics, the lines move with the time' {
    Start-App $preview 'album:MPREb_velour'
    Press (Need 'album.Play' $null 15)
    Press 'player.lyrics'
    [void](Need 'lyrics.line' $null 10)
    $scroll = Pattern (Need 'lyrics.List') ([System.Windows.Automation.ScrollPattern])
    Set-Range 'player.position' 50
    Start-Sleep -Milliseconds 900
    $early = $scroll.Current.VerticalScrollPercent
    Set-Range 'player.position' 95
    Start-Sleep -Milliseconds 900
    $late = $scroll.Current.VerticalScrollPercent
    Seen ($late -gt $early -and $early -ge 0) "$(@(ById 'lyrics.line').Count) lines; scrolled to $([int]$early)% at 50 s and $([int]$late)% at 95 s"
}
Photograph '6-lyrics'
Step 'lyrics, a press on a line seeks' {
    Press (Named 'Paper boats along the gutter stream' $Types::Button (Need 'lyrics.List'))
    Start-Sleep -Milliseconds 600
    $at = (Range 'player.position').Value
    $lit = @(ById 'lyrics.line' | Where-Object { $_.Current.ItemStatus -eq 'Sung now' } | ForEach-Object { $_.Current.Name }) -join ' / '
    Seen ($at -ge 44 -and $at -le 52 -and $lit -eq 'Paper boats along the gutter stream') "the line starts at 46 s; playing at $([int]$at) s; lit: '$lit'"
}
Step 'related starts a song' {
    Press 'panel.tab.related'
    $row = Need 'row.song' (Need 'related.List' $null 10) 10
    $title = Title-Of $row.Current.Name
    Press $row
    Seen (Until { (Bar) -ceq $title } 8) "pressed '$title', the bar shows '$(Bar)'"
}
Photograph '6-related'

Step 'equaliser, on and off' {
    Press 'panel.Close'
    Press 'player.equalizer'
    $master = Need 'sound.master' $null 10
    if ((Switched $master) -eq 'On') { Press $master }
    $off = Switched $master
    Press $master
    Seen ($off -eq 'Off' -and (Switched $master) -eq 'On') "switched $off, then $(Switched $master)"
}
Step 'equaliser, a sound chosen' {
    $was = Sound-Name
    Choose-Sound 'sound.presets.builtIn' 'sound.preset.flat' 'Flat'
    Seen ((Sound-Name) -eq 'Sound: Flat') "'$was' > '$(Sound-Name)'"
}
Step 'equaliser, a band moved by keys' {
    $band = Need 'sound.band.3'
    $was = Said $band
    Front; $band.SetFocus(); Key 0x26; Key 0x26; Key 0x26
    $moved = Until { (Said (Need 'sound.band.3')) -cne $was } 5
    Seen $moved "'$($band.Current.Name)': '$was' > '$(Said (Need 'sound.band.3'))'"
}
Step 'equaliser, a point added, moved and removed' {
    Press 'chip.1' (Need 'Page.equalizer')
    [void](Need 'sound.point.add' $null 6)
    $count = @(Points).Count
    Press 'sound.point.add'
    $added = Until { @(Points).Count -eq $count + 1 } 5
    Start-Sleep -Milliseconds 500
    $focus = $AE::FocusedElement
    if ($focus.Current.AutomationId -notmatch '^sound\.point\.\d') { throw "after Add point the keyboard is on '$($focus.Current.AutomationId)', not on the new point" }
    $was = Said $focus
    Key 0x26; Key 0x26; Key 0x27; Key 0x27
    Start-Sleep -Milliseconds 500
    $now = Said $AE::FocusedElement
    Key 0x2E
    $removed = Until { @(Points).Count -eq $count } 5
    Seen ($added -and $now -cne $was -and $removed) "$count points, added: $added; moved '$was' > '$now'; Delete brought the count back: $removed"
}
Step 'equaliser, a sound saved' {
    Save-Sound 'Walk sound'
    Seen (Until { (Sound-Name) -eq 'Sound: Walk sound' } 5) "'$(Sound-Name)'"
}
Step 'equaliser, the saved sound chosen' {
    Choose-Sound 'sound.presets.builtIn' 'sound.preset.flat' 'Flat'
    $was = Sound-Name
    Choose-Sound 'sound.presets.own' '' 'Walk sound'
    Seen ((Sound-Name) -eq 'Sound: Walk sound') "'$was' > '$(Sound-Name)'"
}
Step 'equaliser, renamed' {
    Press 'sound.presets'; Menu-Pick 'Edit my sounds'; Menu-Pick 'Walk sound'; Menu-Pick "Rename$dots"
    Set-Text 'Dialog.Name' 'Walk other'
    Confirm 'Rename'
    Seen (Until { (Sound-Name) -eq 'Sound: Walk other' } 5) "'$(Sound-Name)'"
}
Step 'equaliser, deleted' {
    Press 'sound.presets'; Menu-Pick 'Edit my sounds'; Menu-Pick 'Walk other'; Menu-Pick 'Delete'
    Press 'sound.presets'
    $own = [bool](Find 'sound.presets.own' $null 1)
    Key 0x1B
    Seen (-not $own -and (Sound-Name) -ne 'Sound: Walk other') "My sounds still listed: $own; chosen is '$(Sound-Name)'"
}
Step 'equaliser, Full Sound' {
    $full = Need 'sound.full'
    $was = Switched $full
    Press $full
    $other = Switched $full
    Press $full
    Seen ($other -ne $was -and (Switched $full) -eq $was) "$was > $other > $(Switched $full)"
}
Step 'equaliser, the bypass' {
    $compare = Need 'sound.original'
    if (-not $compare.Current.IsEnabled) { throw 'Compare is disabled' }
    Press $compare
    $held = (Need 'sound.original').Current.ItemStatus
    Press $compare
    $let = (Need 'sound.original').Current.ItemStatus
    Seen ($held -eq 'Hearing the original' -and $let -eq 'Off') "'$held', then '$let'"
}
Photograph '7-equaliser'

Step 'My Top 100, Keep downloaded' {
    Start-App $preview 'top'
    $keep = Need 'top.Keep' $null 15
    Press $keep
    $on = "$(Switched $keep), '$(Name-Of 'top.Progress')'"
    Press $keep
    $off = "$(Switched $keep), '$(Name-Of 'top.Progress')'"
    Seen ($on -like 'On, *downloaded*' -and $off -like 'Off, *') "on: $on; off: $off"
}
function Plays-Of([string] $title) {
    $row = @(Entries 'top.List' | Where-Object { (Title-Of $_.Current.Name) -ceq $title })[0]
    $text = @(Kind $Types::Text $row | ForEach-Object { $_.Current.Name } | Where-Object { $_ -match '^\d+ plays?$' })[0]
    if (-not $text) { throw 'the row does not say how often it was played' }
    return [int]($text -split ' ')[0]
}
Step 'My Top 100, Play' {
    $script:top = (Titles 'top.List')[0]
    $script:plays = Plays-Of $script:top
    Press 'top.Play'
    Seen (Until { (Bar) -ceq $script:top } 8) "first row '$($script:top)' ($($script:plays) plays), the bar shows '$(Bar)'"
}
Step 'My Top 100, a song heard to its end counts' {
    [void](Until { (Range 'player.position').Maximum -gt 60 } 5)
    # The made-up player keeps real time: the last 37 seconds, of which 30 count as heard.
    Set-Range 'player.position' ((Range 'player.position').Maximum - 37)
    $ended = Until { (Bar) -cne $script:top } 50
    Start-Sleep -Seconds 1
    $now = Plays-Of $script:top
    Seen ($ended -and $now -eq $script:plays + 1) "the song ended and '$(Bar)' plays: $ended; plays $($script:plays) > $now"
}
Photograph '8-top'

Line '== keys'
Step 'key Space' {
    Start-App $preview 'album:MPREb_velour'
    Press (Need 'album.Play' $null 15)
    [void](Until { (Name-Of 'player.playPause') -eq 'Pause' } 8)
    # On a button or a row Space presses that; the position line leaves it to the window.
    Front; (Need 'player.position').SetFocus()
    Key 0x20
    $paused = Until { (Name-Of 'player.playPause') -eq 'Play' } 4
    Key 0x20
    $plays = Until { (Name-Of 'player.playPause') -eq 'Pause' } 4
    Seen ($paused -and $plays) "paused: $paused, playing again: $plays"
}
Step 'keys Ctrl+Right and Ctrl+Left' {
    $first = Bar
    Key 0x11, 0x27
    [void](Until { (Bar) -cne $first } 5)
    $second = Bar
    Key 0x11, 0x25
    Seen ($second -cne $first -and (Until { (Bar) -ceq $first } 5)) "'$first' > '$second' > '$(Bar)'"
}
Step 'keys Ctrl+Down and Ctrl+Up' {
    $was = Volume
    Front; (Need 'player.position').SetFocus()
    Key 0x11, 0x28; Key 0x11, 0x28
    $down = Volume
    Front; (Need 'player.position').SetFocus()
    Key 0x11, 0x26
    $up = Volume
    Seen ($down -lt $was -and $up -gt $down) "volume $was > $down > $up"
}
Step 'key Ctrl+F' {
    Key 0x11, 0x46
    $in = Until { $AE::FocusedElement.Current.ControlType -eq $Types::Edit } 4
    Seen ($in -and (Name-Of 'search.Title') -ne '(gone)') "the keyboard is in the search field: $in; page '$(Name-Of 'search.Title')'"
}
Step 'key Escape closes Now Playing' {
    Press 'player.cover'
    [void](Need 'nowPlaying.Close')
    Start-Sleep -Milliseconds 500
    Key 0x1B
    Seen (Gone 'nowPlaying.Close' 5) "Now Playing still open: $([bool](Find 'nowPlaying.Close' $null 0))"
}
Step 'key Alt+Left goes back' {
    Press 'Nav.explore'
    [void](Need 'Page.explore' $null 10)
    Key 0x12, 0x25
    Seen (Gone 'Page.explore' 5) "left Explore: $(-not (Find 'Page.explore' $null 0)); the search page is back: $([bool](Find 'Page.search' $null 1))"
}
Step 'keys, Tab from the sidebar to the page and the bar' {
    Press 'Nav.top'
    [void](Need 'top.List' $null 10)
    Front; (Need 'Nav.home').SetFocus()
    $walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
    $page = $false; $bar = $false; $nothing = 0; $stops = 0
    while ($stops -lt 60 -and -not ($page -and $bar)) {
        Key 0x09
        $stops++
        $at = $AE::FocusedElement
        if (-not $at -or $at.Current.ProcessId -ne $script:app.Id -or $at.Current.ControlType -eq $Types::Window) { $nothing++; continue }
        if ($at.Current.AutomationId -like 'player.*') { $bar = $true }
        for ($up = $at; $up; $up = $walker.GetParent($up)) { if ($up.Current.AutomationId -like 'Page.*') { $page = $true; break } }
    }
    Seen ($page -and $bar -and $nothing -eq 0) "$stops presses of Tab; reached the page: $page, the bar: $bar; focus on nothing: $nothing times"
}
Photograph '9-keys'

Line '== B. the real service, signed out: counts and seconds only'

# True when something on a card or row has many colours: a cover. Looked at in memory, never saved.
function Has-Cover($element) {
    $at = $element.Current.BoundingRectangle
    $side = if ($element.Current.AutomationId -like 'card.*') { [int]($at.Width * 0.5) } else { [int]$at.Height - 8 }
    if ($side -lt 16) { return $false }
    $picture = New-Object System.Drawing.Bitmap $side, $side
    $graphics = [System.Drawing.Graphics]::FromImage($picture)
    $x = if ($element.Current.AutomationId -like 'card.*') { [int]($at.X + $at.Width / 4) } else { [int]$at.X + 8 }
    $graphics.CopyFromScreen($x, [int]$at.Y + 8, 0, 0, $picture.Size)
    $graphics.Dispose()
    $colours = @{}
    for ($i = 0; $i -lt $side; $i += 2) { for ($j = 0; $j -lt $side; $j += 2) { $colours[$picture.GetPixel($i, $j).ToArgb()] = $true } }
    $picture.Dispose()
    return $colours.Count -gt 40
}
function Things([string] $page) {
    $root = Find "Page.$page" $null 0
    if (-not $root) { return @() }
    @(Kind $Types::Button $root; Kind $Types::ListItem $root) | Where-Object { $_.Current.AutomationId -match '^(card\.|row\.|mood\.tile)' -or ($_.Current.ControlType -eq $Types::ListItem -and $_.Current.Name) }
}
function Faults { @(Get-Content "$Out\trace.txt" -ErrorAction SilentlyContinue | Where-Object { $_ -like '*fault in*' }) }
# Opens a page and says what came. A refusal in the app's own words is an answer; nothing at all is not.
function Real-Page([string] $page, [scriptblock] $open) {
    $faults = @(Faults).Count
    $clock = [Diagnostics.Stopwatch]::StartNew()
    & $open
    $came = Until { @(Things $page).Count -or (Find "$page.Failed" $null 0) -or (Find "$page.Empty" $null 0) } 40
    $seconds = [math]::Round($clock.Elapsed.TotalSeconds, 1)
    $new = @(Faults | Select-Object -Skip $faults)
    foreach ($fault in $new) { Line "        $($fault.Substring($fault.IndexOf('fault in')))" }
    $said = Find "$page.Failed" $null 0
    if (-not $said) { $said = Find "$page.Empty" $null 0 }
    if ($said) { Seen ($new.Count -eq 0) "after $seconds s the app says: $($said.Current.Name) ($($new.Count) faults)"; return }
    if (-not $came) { Seen $false "nothing after $seconds s and the app says nothing ($($new.Count) faults)"; return }
    Start-Sleep -Seconds 2
    $things = @(Things $page)
    $cards = @($things | Where-Object { $_.Current.AutomationId -like 'card.*' }).Count
    $tiles = @($things | Where-Object { $_.Current.AutomationId -eq 'mood.tile' }).Count
    $rows = $things.Count - $cards - $tiles
    $named = @($things | Where-Object { $_.Current.Name.Length -gt 0 }).Count
    Front
    $window = $AE::FromHandle($script:app.MainWindowHandle).Current.BoundingRectangle
    $seen = @($things | Where-Object { $_.Current.AutomationId -match '^(card|row)\.' -and -not $_.Current.IsOffscreen -and $window.Contains($_.Current.BoundingRectangle) } | Select-Object -First 8)
    $covers = @($seen | Where-Object { Has-Cover $_ }).Count
    Seen ($new.Count -eq 0 -and $named -eq $things.Count -and ($seen.Count -eq 0 -or $covers -gt 0)) `
        "rows after $seconds s; $cards cards, $rows rows, $tiles tiles; $named of $($things.Count) have a title; covers drawn in $covers of $($seen.Count) looked at; $($new.Count) faults"
}

Step 'Home' { Real-Page 'home' { Start-App $live } }
Step 'Explore' { Real-Page 'explore' { Press 'Nav.explore' } }
Step 'Charts' { Real-Page 'charts' { Press (Need 'explore.Charts' $null 30) } }
Step 'Moods and genres' {
    Press 'Nav.explore'
    Real-Page 'moods' { Press (Need 'explore.Moods' $null 30) }
}
Step 'one mood' { Real-Page 'browse' { Press (Need 'mood.tile' $null 5) } }
Step 'search for bach cello suite' {
    $box = Search-Box
    Front; $box.SetFocus()
    Type-Words 'bach cello suite'
    Real-Page 'search' { Key 0x0D }
}
Step 'an album from the results' {
    Press 'chip.2' (Need 'search.Filters' $null 10)
    $row = Need 'row.album' $null 30
    Real-Page 'album' { Press $row }
}
Step 'download one song' {
    [void](Need 'album.List' $null 10)
    Open-Menu (Entries 'album.List')[0]; Menu-Pick 'menu.download'
    $script:asked = $true
    Seen $true 'asked for from the first row of the album'
}
Step 'an artist from the results' {
    Key 0x12, 0x25
    Press 'chip.3' (Need 'search.Filters' $null 10)
    $row = Need 'row.artist' $null 30
    Real-Page 'artist' { Press $row }
}
Step 'the download, or the app says why not' {
    if (-not $script:asked) { throw 'no song was asked for' }
    Press 'Nav.downloads'
    [void](Need 'downloads.List' $null 15)
    $end = Until { (Name-Of 'downloads.Count') -like '1 song*' -or (Find 'downloads.Retry' $null 0) } 60
    $retry = [bool](Find 'downloads.Retry' $null 0)
    $words = if ($retry) { "it was refused: the page says so and offers Try again ('$(@(Kind $Types::Text (Need 'Page.downloads') | Where-Object { $_.Current.Name -like '*be downloaded' })[0].Current.Name)')" }
        else { "'$(Name-Of 'downloads.Count')'" }
    Seen $end $words
}
Step 'Library signed out' {
    Press 'Nav.playlists'
    $offer = [bool](Find 'playlists.SignIn' $null 10)
    Seen ($offer -and [bool](Find 'playlists.SignedOut' $null 2)) "offers to sign in: $offer"
}
Step 'the sign-in window' {
    Press 'playlists.SignIn'
    $script:sheet = $null
    [void](Until { $script:sheet = @(AppWindows | Where-Object { $_.Current.Name -eq 'Sign in' })[0]; $script:sheet } 20)
    if (-not $script:sheet) { throw 'no window named Sign in' }
    $script:at = ''
    [void](Until {
        $document = @(Kind $Types::Document $script:sheet)[0]
        $address = $null
        # A cast that fails would print the whole address.
        if ($document -and [uri]::TryCreate((Said $document), [UriKind]::Absolute, [ref] $address)) { $script:at = $address.Host }
        $script:at
    } 30)
    $failed = Find 'SignIn.Failed' $script:sheet 0
    (Pattern $script:sheet ([System.Windows.Automation.WindowPattern])).Close()
    $closed = Until { -not @(AppWindows | Where-Object { $_.Current.Name -eq 'Sign in' }).Count } 10
    Start-Sleep -Seconds 1
    $same = [bool](Find 'playlists.SignIn' $null 5)
    $shown = if ($failed) { "it says: $($failed.Current.Name)" } else { "the page's host is '$($script:at)'" }
    Seen ($script:at -like '*.google.com' -and $closed -and $same) "$shown; nothing typed; closed: $closed; the Library still offers to sign in: $same"
}

Line '== what must last, after a new start (the real app, signed out)'

Step 'kept, set' {
    Press 'Nav.settings'
    Choose 'settings.Theme' 'Light'
    $script:closes = [bool](Find 'settings.Close' $null 5)
    if ($script:closes) { Choose 'settings.Close' 'Quit BoomBoom' }
    Press 'player.volume'; Set-Range 'player.volume.Slider' 40; Key 0x1B
    Press 'Nav.downloads'
    $script:sorts = [bool](Find 'downloads.Sort' $null 8)
    if ($script:sorts) { Choose 'downloads.Sort' 'Size' }
    Press 'player.equalizer'
    $master = Need 'sound.master' $null 10
    if ((Switched $master) -ne 'On') { Press $master }
    Press 'chip.1' (Need 'Page.equalizer')
    [void](Need 'sound.point.add')
    $count = @(Points).Count
    Press 'sound.point.add'
    [void](Until { @(Points).Count -eq $count + 1 } 5)
    $script:count = @(Points).Count
    $full = Need 'sound.full'
    if ((Switched $full) -ne 'On') { Press $full }
    Save-Sound 'Walk kept'
    Seen ($script:count -eq $count + 1 -and (Sound-Name) -eq 'Sound: Walk kept') "Light, a close choice to set: $($script:closes), volume 40, sorted by Size: $($script:sorts), $($script:count) points, Full Sound, '$(Sound-Name)'"
}
Step 'kept, theme, close choice and volume' {
    Start-App $live
    Press 'Nav.settings'
    $theme = Chosen 'settings.Theme'
    $close = if ($script:closes) { Chosen 'settings.Close' } else { 'no choice: there is no icon by the clock' }
    $volume = Volume
    Seen ($theme -eq 'Light' -and (-not $script:closes -or $close -eq 'Quit BoomBoom') -and $volume -eq 40) "theme '$theme', closing '$close', volume $volume"
}
Step 'kept, the order of Downloads' {
    Press 'Nav.downloads'
    if (-not $script:sorts) { Skip 'the order of Downloads: there was no download to sort'; $script:said = $true; return }
    [void](Need 'downloads.Sort' $null 10)
    $sort = Chosen 'downloads.Sort'
    Seen ($sort -eq 'Size') "sorted by '$sort'"
}
Step 'kept, the equaliser' {
    Press 'player.equalizer'
    [void](Need 'sound.point.add' $null 10)
    $full = Switched (Need 'sound.full')
    $mode = Switched (Need 'chip.1' (Need 'Page.equalizer'))
    Seen ((Sound-Name) -eq 'Sound: Walk kept' -and $full -eq 'On' -and $mode -eq 'On' -and @(Points).Count -eq $script:count) `
        "'$(Sound-Name)', Full Sound $full, Parametric $mode, $(@(Points).Count) of $($script:count) points"
}
Step 'closing the window quits, as chosen' {
    [void]$script:app.CloseMainWindow()
    Seen ($script:app.WaitForExit(10000)) "the app ended: $($script:app.HasExited)"
}
Step 'no fault in either trace' {
    $faults = @(Get-Content "$Out\trace.txt", "$Out\trace-preview.txt" -ErrorAction SilentlyContinue | Where-Object { $_ -like '*fault in*' })
    Seen ($faults.Count -eq 0) "$($faults.Count) faults $((@($faults | ForEach-Object { $_.Substring($_.IndexOf('fault in')) } | Select-Object -Unique -First 5)) -join '; ')"
}

} finally {
    try { Stop-App } catch { }
}

Line "== $($script:failed) not ok"
if ($script:failed) { exit 1 }
exit 0
