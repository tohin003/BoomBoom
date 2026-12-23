# What must not break the installed app: installing over itself, damaged files, no network, a bad update feed, secrets in what is
# given away, and uninstalling. A few minutes, on GitHub's throwaway machine only: it changes firewall rules and deletes data.
# Windows PowerShell 5.1, as an administrator. Keep this file ASCII.
param(
    [Parameter(Mandatory)] [string] $Setup,
    [Parameter(Mandatory)] [string] $Out,
    [string] $Tone = "$PSScriptRoot\tone.webm"
)
if ($env:GITHUB_ACTIONS -ne 'true') { Write-Host 'This script runs on GitHub''s machine only: it deletes data and changes the firewall.'; exit 2 }
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Namespace Win -Name Desk -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wide, IntPtr about);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
'@

$Out = (New-Item -ItemType Directory -Force $Out).FullName
$Setup = (Resolve-Path $Setup).Path
$Tone = (Resolve-Path $Tone).Path
$folder = "$env:LOCALAPPDATA\Programs\BoomBoom"
$exe = "$folder\BoomBoom.exe"
$data = "$env:LOCALAPPDATA\BoomBoom"
$work = (New-Item -ItemType Directory -Force "$env:TEMP\boomboom-strength").FullName
$uninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{6B1C7F0E-52D7-4C0B-9B2E-6E0B4F3B7A11}_is1'
$rule = 'BoomBoom strength check'
$script:failed = 0

function Say([bool] $isRight, [string] $what) {
    $line = if ($isRight) { "ok      $what" } else { "not ok  $what" }
    Add-Content "$Out\result.txt" $line
    if ($isRight) { Write-Host $line } else { $script:failed++; Write-Host "::error::$line" }
}
# One line from several findings: all must hold, and every one is told.
function Told([string] $step, $findings) {
    $wrong = @($findings | Where-Object { -not $_[0] } | ForEach-Object { "WRONG: $($_[1])" })
    $right = @($findings | Where-Object { $_[0] } | ForEach-Object { $_[1] })
    Say (-not $wrong.Count) "${step}: $(($wrong + $right) -join '; ')"
}
function Stop-Apps {
    Get-Process BoomBoom -ErrorAction SilentlyContinue | Stop-Process -Force
    for ($i = 0; $i -lt 50 -and (Get-Process BoomBoom -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 100 }
}
function Step([string] $what, [scriptblock] $step) {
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
function Position([string] $trace) {
    if ((Lines $trace '* play: *' | Select-Object -Last 1) -match 'phase=Playing position=([0-9.]+)') {
        return [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
    }
    return -1
}

function Start-App([string] $words) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $start = @{ FilePath = $exe; PassThru = $true }
    if ($words) { $start.ArgumentList = $words }
    $process = Start-Process @start
    # Keeps the exit code readable after the app ended.
    [void]$process.Handle
    if (-not (Until { $process.Refresh(); $process.MainWindowHandle -ne [IntPtr]::Zero } 30)) { throw 'no window after 30 seconds' }
    return @{ Process = $process; Window = $process.MainWindowHandle; Ms = $clock.ElapsedMilliseconds }
}
function Tone-Words([string] $folderOfData, [string] $trace) {
    return "--play-file `"$Tone`" --silent --data `"$folderOfData`" --trace `"$trace`""
}
# WM_COMMAND with the number of WindowsParts.QuitCommand.
function Quit-App($app) {
    [void][Win.Desk]::PostMessage($app.Window, 0x0111, [IntPtr]0xB04, [IntPtr]::Zero)
    if ($app.Process.WaitForExit(10000)) { return $true }
    $app.Process.Kill()
    $app.Process.WaitForExit()
    return $false
}

# The first element of the app's window for which the test holds, or nothing after that many seconds.
function Find($app, [scriptblock] $is, [double] $seconds = 10) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $window = [System.Windows.Automation.AutomationElement]::FromHandle($app.Window)
            foreach ($element in $window.FindAll([System.Windows.Automation.TreeScope]::Subtree, [System.Windows.Automation.Condition]::TrueCondition)) {
                if (& $is $element.Current) { return $element }
            }
        } catch [System.Windows.Automation.ElementNotAvailableException], [System.Runtime.InteropServices.COMException] { }
        Start-Sleep -Milliseconds 300
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $null
}
function Find-Id($app, [string] $id, [double] $seconds = 10) {
    $condition = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $found = [System.Windows.Automation.AutomationElement]::FromHandle($app.Window).FindFirst([System.Windows.Automation.TreeScope]::Subtree, $condition)
            if ($found) { return $found }
        } catch [System.Windows.Automation.ElementNotAvailableException], [System.Runtime.InteropServices.COMException] { }
        Start-Sleep -Milliseconds 200
    } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $null
}
function Press($element) {
    $pattern = $null
    if ($element.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref] $pattern)) { $pattern.Invoke() }
    elseif ($element.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref] $pattern)) { $pattern.Select() }
    else { throw 'an element cannot be pressed' }
}

# Every file of a data folder with its SHA-256; the browser's own folder changes whenever it likes.
function Hashes([string] $root) {
    $all = @{}
    # In one spelling with what is listed under it: TEMP can be given as a short 8.3 name.
    $root = (Get-Item $root -ErrorAction SilentlyContinue).FullName
    if (-not $root) { return $all }
    foreach ($file in Get-ChildItem $root -Recurse -File -ErrorAction SilentlyContinue) {
        $name = $file.FullName.Substring($root.Length + 1)
        if ($name -notlike 'Browser\*') { $all[$name] = (Get-FileHash $file.FullName -Algorithm SHA256).Hash }
    }
    return $all
}
function Changed($before, $after) { @($before.Keys | Where-Object { $before[$_] -ne $after[$_] }) }
function Read-Json([string] $path) { Get-Content $path -Raw -ErrorAction Stop | ConvertFrom-Json }

# Where an installer could write, one line for each thing there.
function Footprint {
    $places = @(
        $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, $env:LOCALAPPDATA, "$env:LOCALAPPDATA\Programs", $env:APPDATA
        [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('CommonPrograms')
        [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory')
        [Environment]::GetFolderPath('Startup')
        'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\Software', 'HKCU:\Software\Classes\AppUserModelId'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($place in $places) {
        foreach ($item in Get-ChildItem $place -Force -ErrorAction SilentlyContinue) { "$place\$($item.PSChildName)" }
    }
    foreach ($place in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run') {
        $key = Get-Item $place -ErrorAction SilentlyContinue
        if ($key) { foreach ($name in $key.GetValueNames()) { "$place\$name" } }
    }
}
function Is-Ours([string] $line) { $line -match 'BoomBoom|6B1C7F0E' }

function Install([string] $log) {
    $run = Start-Process $Setup "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=`"$log`"" -PassThru
    [void]$run.Handle
    # Not -Wait: that also waits for updaters which the WebView2 installer leaves running.
    if (-not $run.WaitForExit(300000)) { $run.Kill(); throw 'the installer was not done after five minutes' }
    return $run.ExitCode
}

# A. The installer. The uninstaller's part is at the end.
$script:before = @(Footprint)

Step 'A install' {
    $code = Install "$Out\install.log"
    $new = @(Footprint | Where-Object { $script:before -notcontains $_ })
    $machine = @($new | Where-Object { (Is-Ours $_) -and ($_ -like 'HKLM:*' -or $_.StartsWith($env:ProgramFiles) -or $_.StartsWith(${env:ProgramFiles(x86)}) -or
        $_.StartsWith($env:ProgramData)) })
    $key = Get-ItemProperty "HKCU:\$uninstallKey" -ErrorAction SilentlyContinue
    Told 'A install' @(
        , @(($code -eq 0 -and (Test-Path $exe)), "installer ended with $code, app in the user's own Programs folder: $(Test-Path $exe)")
        , @((-not $machine.Count), "of BoomBoom in Program Files, ProgramData or HKLM: $(if ($machine) { $machine -join ', ' } else { 'nothing' })")
        , @(([bool]$key -and $key.InstallLocation -like "$env:LOCALAPPDATA\*"), "uninstall entry in HKCU: $([bool]$key)")
    )
    $new | Set-Content "$Out\installed.txt"
}

Step 'A start' {
    New-Item -ItemType Directory -Force "$data\Downloads" | Out-Null
    # A key of our own in the settings and two files in the place of downloaded songs.
    [IO.File]::WriteAllText("$data\settings.json", '{"strength.marker":"kept"}')
    $random = New-Object Random 7
    foreach ($i in 1, 2) {
        $bytes = New-Object byte[] 300000
        $random.NextBytes($bytes)
        [IO.File]::WriteAllBytes("$data\Downloads\stand-in-$i.bin", $bytes)
    }
    $app = Start-App ''
    $seen = [bool](Find-Id $app 'Nav.home' 30)
    $ended = Quit-App $app
    Told 'A start' @(
        , @($seen, "the installed app shows its window after $($app.Ms) ms and its pages: $seen")
        , @($ended, "ends when told to: $ended")
    )
}

foreach ($how in 'hidden', 'open') {
    Step "A over itself, window $how" {
        $trace = "$Out\over-$how.txt"
        $app = Start-App (Tone-Words $data $trace)
        if (-not (Until { (Position $trace) -gt 0 } 30)) { throw 'the tone does not play' }
        if ($how -eq 'hidden') {
            [void]$app.Process.CloseMainWindow()
            if (-not (Until { -not [Win.Desk]::IsWindowVisible($app.Window) })) { throw 'closing did not hide the window' }
        }
        $keys = @((Read-Json "$data\settings.json").PSObject.Properties.Name)
        $songs = Hashes "$data\Downloads"
        $playing = (Position $trace) -ge 0
        $log = "$Out\install-over-$how.log"
        $code = Install $log
        $ended = $app.Process.WaitForExit(15000)
        $left = @(Get-Process BoomBoom -ErrorAction SilentlyContinue).Count
        $restart = [bool](Select-String -Path $log -SimpleMatch 'Need to restart Windows? Yes')
        $settings = Read-Json "$data\settings.json"
        $lost = @($keys | Where-Object { $settings.PSObject.Properties.Name -notcontains $_ })
        $changed = @(Changed $songs (Hashes "$data\Downloads") | Where-Object { $_ -like 'stand-in-*' })
        $exit = if ($ended) { $app.Process.ExitCode } else { '-' }
        $said = [bool](Lines $trace '* ended')
        Stop-Apps
        $new = Start-App ''
        $newSeen = [bool](Find-Id $new 'Nav.home' 30)
        [void](Quit-App $new)
        Told "A over itself, window $how" @(
            , @($playing, "playing when the installer started: $playing")
            , @(($code -eq 0 -and -not $restart), "installer ended with $code, asks for a restart: $restart")
            , @(($ended -and $left -eq 0), "the old app ended by itself: $ended (code $exit, wrote 'ended': $said), processes left: $left")
            , @((-not $lost.Count -and $settings.'strength.marker' -eq 'kept'), "settings keys lost: $($lost.Count)")
            , @((-not $changed.Count), "stand-in songs changed or gone: $($changed.Count) of 2")
            , @($newSeen, "the app starts again: $newSeen")
        )
    }
}

Step 'A over itself, app closed' {
    $were = Hashes $data
    $code = Install "$Out\install-over-closed.log"
    $changed = @(Changed $were (Hashes $data))
    Say ($code -eq 0 -and $were.Count -gt 2 -and -not $changed.Count) "A over itself, app closed: installer ended with $code; $($were.Count) data files, changed or gone: $(if ($changed) { $changed -join ', ' } else { 'none, byte for byte' })"
}

# E. What is given away. Before the other steps: it needs the app installed and nothing else.
Step 'E given away' {
    $file = Get-Item $Setup
    Say $true "E BoomBoom-Setup.exe: $($file.Length) bytes, SHA-256 $((Get-FileHash $Setup -Algorithm SHA256).Hash.ToLower())"
    $latin = [Text.Encoding]::GetEncoding(28591)
    $needles = '/Users/', 'C:\Users\', '@gmail', 'SAPISID=', 'AIza', 'BEGIN PRIVATE KEY'
    $found = New-Object System.Collections.Generic.List[string]
    $harmless = New-Object System.Collections.Generic.List[string]
    # unins000.dat is written on the listener's own machine, with its paths. What Microsoft signed holds Microsoft's build paths.
    $files = @(Get-ChildItem $folder -Recurse -File | Where-Object { $_.Name -ne 'unins000.dat' })
    $all = $files.Count
    $files = @($files | Where-Object {
        $signed = Get-AuthenticodeSignature -LiteralPath $_.FullName
        -not ($signed.Status -eq 'Valid' -and $signed.SignerCertificate.Subject -like '*O=Microsoft Corporation*') })
    foreach ($each in $files) {
        $text = $latin.GetString([IO.File]::ReadAllBytes($each.FullName))
        $name = $each.FullName.Substring($folder.Length + 1)
        foreach ($needle in $needles) {
            foreach ($wide in $false, $true) {
                $look = if ($wide) { -join ($needle.ToCharArray() | ForEach-Object { "$_$([char]0)" }) } else { $needle }
                $compare = if ($needle -like '*Users*' -or $needle -eq '@gmail') { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
                $at = 0
                $count = 0
                while ($count -lt 3 -and ($at = $text.IndexOf($look, $at, $compare)) -ge 0) {
                    $from = $at + $look.Length
                    $next = $text.Substring($from, [Math]::Min(160, $text.Length - $from))
                    if ($wide) { $next = $next.Replace([string][char]0, '') }
                    $at = $from
                    $where = "$name$(if ($wide) { ' (UTF-16)' }) at $from, $needle"
                    # Nothing that could be a secret or a person's name is printed: this log is public.
                    if ($needle -like '*Users*') {
                        if ($next -notmatch '^([A-Za-z0-9._ -]+)') { continue }
                        $who = $Matches[1]
                        $after = $next.Substring($who.Length)
                        $after = ($after.Substring(0, [Math]::Min(20, $after.Length))) -replace '[^ -~]', '.'
                        if ($who -in 'runneradmin', 'Public', 'Default') { $harmless.Add("$where$who$after") }
                        else { $found.Add("$where<name of $($who.Length) characters>$after") }
                    } elseif ($needle -eq 'AIza') {
                        if ($next -notmatch '^[0-9A-Za-z_-]{30}') { continue }
                        $found.Add("$where (a key's shape, not shown)")
                    } else { $found.Add($where) }
                    $count++
                }
            }
        }
    }
    $found | Select-Object -First 30 | ForEach-Object { Write-Host "  found  $_" }
    Write-Host "  build machine's own paths: $($harmless.Count)"
    $harmless | Select-Object -First 10 | ForEach-Object { Write-Host "  build  $_" }
    @($found) + @($harmless) | Set-Content "$Out\searched.txt"
    Say (-not $found.Count) "E searched $($files.Count) of $all files (the others are signed by Microsoft) for $($needles -join ', ') (also UTF-16): $($found.Count) finds$(if ($found.Count) { ', first: ' + $found[0] }); the build account's paths (runneradmin and the like): $($harmless.Count)"
}

# B. Damaged data. First a good copy, made by the app: the tone is heard long enough to count, and is then kept as a download.
$seed = "$work\seed"
$names = 'settings.json', 'Downloads\index.json', 'Listening.json'

# What the undamaged files must still hold.
function Held([string] $root, [string] $name) {
    $json = Read-Json "$root\$name"
    if ($name -eq 'settings.json') { return "$($json.'strength.marker') $($json.'listening.keepsTopDownloaded')" }
    if ($name -eq 'Listening.json') { return ($json.part.listens | ForEach-Object { "$($_.song.videoId)x$($_.plays)" }) -join ',' }
    return ($json.items | ForEach-Object { $_.song.videoId }) -join ','
}
function Audio([string] $root) {
    $all = Hashes "$root\Downloads"
    foreach ($name in @($all.Keys)) { if ($name -like 'index.json*') { $all.Remove($name) } }
    return $all
}

Step 'B a good copy' {
    New-Item -ItemType Directory -Force $seed | Out-Null
    [IO.File]::WriteAllText("$seed\settings.json", '{"strength.marker":"kept","listening.keepsTopDownloaded":true}')
    $trace = "$Out\seed.txt"
    $app = Start-App (Tone-Words $seed $trace)
    [void](Until { (Position $trace) -ge 13 } 40)
    $kept = Until { (Get-Content "$seed\Downloads\index.json" -Raw -ErrorAction SilentlyContinue) -like '*"downloaded"*' } 20
    [void](Quit-App $app)
    $listens = Held $seed 'Listening.json'
    $audio = Audio $seed
    Say ($kept -and $listens -and $audio.Count) "B a good copy made with the app: listened '$listens', listed as downloaded: $kept, files of downloads: $($audio.Count)"
}

foreach ($kind in 'empty', 'cut in half', 'random bytes') {
    Step "B $kind" {
        $cases = @()
        foreach ($damaged in @(@($names[0]), @($names[1]), @($names[2]), $names)) {
            $case = @{ Damaged = $damaged; Label = if ($damaged.Count -gt 1) { 'all three' } else { $damaged[0] }; Bytes = @{} }
            $tag = "$kind $($case.Label)" -replace '[\\ ]', '-'
            $case.Root = "$work\$tag"
            $case.Trace = "$Out\$tag.txt"
            Copy-Item $seed $case.Root -Recurse
            foreach ($name in $damaged) {
                $path = "$($case.Root)\$name"
                $bytes = [IO.File]::ReadAllBytes($path)
                if ($kind -eq 'empty') { $bytes = New-Object byte[] 0 }
                elseif ($kind -eq 'cut in half') { $bytes = [byte[]]$bytes[0..([int]($bytes.Length / 2) - 1)] }
                else {
                    $bytes = New-Object byte[] 200
                    (New-Object Random 11).NextBytes($bytes)
                    $bytes[0] = 0xFF
                }
                [IO.File]::WriteAllBytes($path, $bytes)
                $case.Bytes[$name] = [Convert]::ToBase64String($bytes)
            }
            $cases += $case
        }
        # Four at once, each with its own folder and so its own instance.
        foreach ($case in $cases) {
            try { $case.App = Start-App "--silent --data `"$($case.Root)`" --trace `"$($case.Trace)`"" } catch { $case.App = $null }
        }
        foreach ($case in $cases) {
            $case.Answers = $case.App -and [bool](Find-Id $case.App 'Nav.home' 30)
        }
        Start-Sleep -Seconds 3
        foreach ($case in $cases) { $case.Ended = $case.App -and (Quit-App $case.App) }
        foreach ($case in $cases) {
            $told = @()
            $told += , @($case.Answers, "window there and answering: $($case.Answers)")
            $told += , @($case.Ended, "ends when told to: $($case.Ended)")
            $silent = @($case.Damaged | Where-Object { -not (Lines $case.Trace "*$(Split-Path $_ -Leaf).damaged*") })
            $told += , @((-not $silent.Count), "the trace says nothing about: $(if ($silent) { $silent -join ', ' } else { '-' })")
            $uncopied = @($case.Damaged | Where-Object {
                $copy = "$($case.Root)\$_.damaged"
                -not (Test-Path $copy) -or [Convert]::ToBase64String([IO.File]::ReadAllBytes($copy)) -ne $case.Bytes[$_] })
            $told += , @((-not $uncopied.Count), "no true .damaged copy of: $(if ($uncopied) { $uncopied -join ', ' } else { '-' })")
            $hurt = @()
            foreach ($name in $names | Where-Object { $case.Damaged -notcontains $_ }) {
                try { $now = Held $case.Root $name } catch { $now = 'unreadable' }
                if ($now -cne (Held $seed $name) -or (Test-Path "$($case.Root)\$name.damaged")) { $hurt += "$name (now '$now')" }
            }
            $gone = @(Changed (Audio $seed) (Audio $case.Root))
            if ($gone) { $hurt += "downloaded files deleted or changed: $($gone -join ', ')" }
            $told += , @((-not $hurt.Count), "other data lost: $(if ($hurt) { $hurt -join ', ' } else { 'none' })")
            $faults = (Lines $case.Trace '*fault in*').Count
            $told += , @((-not $faults), "faults in the trace: $faults")
            Told "B $($case.Label) $kind" $told
        }
    }
}

# C. No network, by a firewall rule for the app and for its browser.
Step 'C no network' {
    $browsers = @(Get-ChildItem "${env:ProgramFiles(x86)}\Microsoft\EdgeWebView\Application", "$env:LOCALAPPDATA\Microsoft\EdgeWebView\Application" `
        -Recurse -Filter msedgewebview2.exe -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    if (-not $browsers) { throw 'no msedgewebview2.exe was found' }
    $profiles = @(Get-NetFirewallProfile | Select-Object Name, Enabled)
    function Block { foreach ($program in @($exe) + $browsers) { [void](New-NetFirewallRule -DisplayName $rule -Direction Outbound -Action Block -Program $program) } }
    function Unblock { Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue }
    try {
        Set-NetFirewallProfile -All -Enabled True
        Block
        $trace = "$Out\offline.txt"
        $app = Start-App "--silent --data `"$work\offline`" --trace `"$trace`""
        Say ($app.Ms -lt 15000) "C without network the window is there after $($app.Ms) ms"
        $failedText = Find-Id $app 'home.Failed' 90
        $said = if ($failedText) { $failedText.Current.Name } else { '' }
        $retry = Find-Id $app 'home.Retry' 5
        Say ($said -like '*connect*' -and $retry) "C Home without network says '$said' and offers Retry: $([bool]$retry)"

        $toneTrace = "$Out\offline-tone.txt"
        $tone = Start-App (Tone-Words "$work\offline-tone" $toneTrace)
        $plays = Until { (Position $toneTrace) -ge 5 } 30
        Say $plays "C without network the tone file plays: $plays, position $(Position $toneTrace)"
        [void](Quit-App $tone)

        Unblock
        $content = { param($it) $it.AutomationId -like 'Shelf.*' -or $it.AutomationId -like 'card.*' -or $it.AutomationId -like 'row.*' }
        $retry = Find-Id $app 'home.Retry' 2
        if ($retry) { Press $retry }
        $page = Find $app $content 60
        $still = Find-Id $app 'home.Failed' 1
        $words = if ($still) { $still.Current.Name } else { '-' }
        Say ([bool]$page) "C the network is back, Retry $(if ($retry) { 'pressed' } else { 'was gone already' }): Home shows the service's page: $([bool]$page), says '$words'"

        Block
        $explore = Find-Id $app 'Nav.explore' 5
        if (-not $explore) { throw 'no Explore in the sidebar' }
        Press $explore
        # Not by "explore.*": the page's own rows are there whether it loaded or not.
        $shown = Find $app { param($it) $it.AutomationId -in 'explore.Failed', 'explore.Empty' -or $it.AutomationId -like 'Shelf.*' } 90
        $what = if ($shown) { "$($shown.Current.AutomationId) '$($shown.Current.Name)'" } else { 'nothing but loading after 90 s' }
        Press (Find-Id $app 'Nav.home' 5)
        $home_ = [bool](Find-Id $app 'home.Title' 15)
        $app.Process.Refresh()
        $answers = -not $app.Process.HasExited -and $app.Process.Responding
        Say ($shown -and $home_ -and $answers) "C the network goes while a page is open: Explore shows $what; Home is there again: $home_; the app answers: $answers"
        [void](Quit-App $app)
        $faults = @(Lines $trace '*fault in*') + @(Lines $toneTrace '*fault in*')
        Say (-not $faults.Count) "C no network is written as a fault: $($faults.Count)$(if ($faults) { ', first: ' + $faults[0] })"
    } finally {
        Unblock
        foreach ($one in $profiles) { Set-NetFirewallProfile -Name $one.Name -Enabled $one.Enabled }
    }
}

# D. The look for a newer version, against a feed on this machine.
Step 'D updates' {
    $feed = (New-Item -ItemType Directory -Force "$work\feed").FullName
    $build = [Diagnostics.FileVersionInfo]::GetVersionInfo($exe).FilePrivatePart
    function Release([long] $number) {
        return @{ version = '9.9'; build = $number; date = '2026-12-23'; url = 'https://github.com/tohin003/BoomBoom/releases'; sha256 = '0' * 64; size = 1
            page = 'https://github.com/tohin003/BoomBoom/releases'; notes = @('A test.') }
    }
    $answers = [ordered]@{
        newer     = @{ windows = (Release 999999) } | ConvertTo-Json -Depth 5
        same      = @{ windows = (Release $build) } | ConvertTo-Json -Depth 5
        nowindows = @{ mac = (Release 999999) } | ConvertTo-Json -Depth 5
        broken    = '{"windows": {"version": '
        large     = @{ windows = (Release 999999); padding = 'x' * 70000 } | ConvertTo-Json -Depth 5
        missing   = @{ windows = (Release 999999) } | ConvertTo-Json -Depth 5
    }
    foreach ($name in $answers.Keys) { [IO.File]::WriteAllText("$feed\$name", $answers[$name]) }
    $port = 8765
    $listener = Start-Job -ArgumentList $port, $feed -ScriptBlock {
        param($port, $feed)
        $http = New-Object System.Net.HttpListener
        $http.Prefixes.Add("http://localhost:$port/")
        $http.Start()
        Set-Content "$feed\ready" ''
        while ($true) {
            $asked = $http.GetContext()
            $name = $asked.Request.Url.AbsolutePath.Trim('/')
            if ($name -eq 'quit') { $asked.Response.Close(); break }
            Add-Content "$feed\requests.txt" $name
            try {
                if ($name -eq 'missing') { $asked.Response.StatusCode = 404 }
                $bytes = [IO.File]::ReadAllBytes("$feed\$name")
                $asked.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                $asked.Response.Close()
            } catch { }
        }
        $http.Stop()
    }
    try {
        if (-not (Until { Test-Path "$feed\ready" } 20)) { throw 'the listener did not start' }
        $script:takesFeed = $false
        foreach ($batch in @(@('newer', 'same', 'nowindows', 'broken'), @('large', 'missing', 'no listener'))) {
            $apps = @{}
            foreach ($name in $batch) {
                $address = if ($name -eq 'no listener') { "http://localhost:$($port + 1)/none" } else { "http://localhost:$port/$name" }
                $apps[$name] = Start-App "--silent --data `"$work\feed-$($name -replace ' ', '-')`" --trace `"$Out\feed-$($name -replace ' ', '-').txt`" --feed $address"
            }
            # The app looks ten seconds after its start.
            Start-Sleep -Seconds 18
            foreach ($name in $batch) {
                $app = $apps[$name]
                $asked = @(Get-Content "$feed\requests.txt" -ErrorAction SilentlyContinue) -contains $name
                if ($name -eq 'newer') { $script:takesFeed = $asked }
                $dialog = Find-Id $app 'Dialog' $(if ($name -eq 'newer') { 10 } else { 1 })
                $title = [bool](Find $app { param($it) $it.Name -like 'BoomBoom 9.9 is here*' } 1)
                $app.Process.Refresh()
                $alive = -not $app.Process.HasExited
                $faults = (Lines "$Out\feed-$($name -replace ' ', '-').txt" '*fault in*').Count
                if ($name -eq 'newer') {
                    Say ($asked -and $dialog -and $title) "D a newer build: the feed was asked: $asked, the question shows: $([bool]$dialog), with 'BoomBoom 9.9 is here': $title"
                } else {
                    $looked = if ($name -eq 'no listener') { $script:takesFeed } else { $asked }
                    Say ($alive -and $looked -and -not $dialog -and -not $faults) "D ${name}: says nothing: $(-not $dialog), the app runs: $alive, the app looked at the test feed: $looked, faults: $faults"
                }
                [void](Quit-App $app)
            }
        }
    } finally {
        try { Invoke-WebRequest "http://localhost:$port/quit" -UseBasicParsing -TimeoutSec 5 | Out-Null } catch { }
        [void](Wait-Job $listener -Timeout 5)
        Remove-Job $listener -Force
    }
}

# A, the end: the uninstaller. walk.ps1 sees that the app's folder, the shortcut and the entry go; here the whole footprint is
# compared with the one before the first install, and the data byte for byte.
Step 'A uninstall' {
    $were = Hashes $data
    Start-Process "$folder\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
    # The uninstaller goes on in a copy of itself, so its own end says nothing.
    [void](Until { -not (Test-Path $folder) -and -not (Test-Path "HKCU:\$uninstallKey") } 60)
    Start-Sleep -Seconds 2
    $new = @(Footprint | Where-Object { $script:before -notcontains $_ })
    $new | Set-Content "$Out\left.txt"
    $left = @($new | Where-Object { (Is-Ours $_) -and $_ -ne "$env:LOCALAPPDATA\BoomBoom" })
    $changed = @(Changed $were (Hashes $data))
    Told 'A uninstall' @(
        , @((-not $left.Count), "of BoomBoom left besides its data folder, which the question names: $(if ($left) { $left -join ', ' } else { 'nothing' })")
        , @(($were.Count -gt 2 -and -not $changed.Count), "$($were.Count) data files, changed or gone: $($changed.Count)")
    )
}

if ($script:failed) { exit 1 }
exit 0
