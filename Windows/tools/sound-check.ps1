# Plays tone.webm in the installed app through a real Windows output: the machine needs a sound card (GitHub's gets a virtual one,
# whose other end can be recorded). Takes the card away while it plays and gives it back. About four minutes. Windows
# PowerShell 5.1, as an administrator, on GitHub's throwaway machine only. Keep this file ASCII.
param(
    [Parameter(Mandatory)] [string] $Out,
    [string] $Exe = "$env:LOCALAPPDATA\Programs\BoomBoom\BoomBoom.exe",
    [string] $Tone = "$PSScriptRoot\tone.webm"
)
if ($env:GITHUB_ACTIONS -ne 'true') { Write-Host 'This script runs on GitHub''s machine only: it switches the sound card off.'; exit 2 }
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
Add-Type @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
public static class Ear {
    [StructLayout(LayoutKind.Sequential, Pack = 2)] struct Format { public ushort Tag, Channels; public uint Rate, BytesPerSecond; public ushort Align, Bits, Extra; }
    [StructLayout(LayoutKind.Sequential)] struct Header { public IntPtr Data; public uint Length, Recorded; public IntPtr User; public uint Flags, Loops; public IntPtr Next, Reserved; }
    [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr input, uint device, ref Format format, IntPtr callback, IntPtr about, uint flags);
    [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr input, IntPtr header, int size);
    [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr input, IntPtr header, int size);
    [DllImport("winmm.dll")] static extern int waveInStart(IntPtr input);
    [DllImport("winmm.dll")] static extern int waveInReset(IntPtr input);
    [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr input, IntPtr header, int size);
    [DllImport("winmm.dll")] static extern int waveInClose(IntPtr input);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr wide, IntPtr about);

    // Both sides, 16 bits at 48 kHz, from the default recording device; also written to a WAV file.
    public static short[] Listen(int seconds, string file) {
        var format = new Format { Tag = 1, Channels = 2, Rate = 48000, BytesPerSecond = 192000, Align = 4, Bits = 16 };
        IntPtr input;
        int error = waveInOpen(out input, 0xFFFFFFFF, ref format, IntPtr.Zero, IntPtr.Zero, 0);
        if (error != 0) throw new Exception("waveInOpen says " + error);
        int bytes = seconds * 192000, size = Marshal.SizeOf(typeof(Header));
        IntPtr data = Marshal.AllocHGlobal(bytes), header = Marshal.AllocHGlobal(size);
        try {
            Marshal.StructureToPtr(new Header { Data = data, Length = (uint)bytes }, header, false);
            error = waveInPrepareHeader(input, header, size);
            if (error == 0) error = waveInAddBuffer(input, header, size);
            if (error == 0) error = waveInStart(input);
            if (error != 0) throw new Exception("recording says " + error);
            Thread.Sleep(seconds * 1000 + 500);
            waveInReset(input);
            int recorded = (int)((Header)Marshal.PtrToStructure(header, typeof(Header))).Recorded;
            waveInUnprepareHeader(input, header, size);
            var samples = new short[recorded / 2];
            Marshal.Copy(data, samples, 0, samples.Length);
            using (var wav = new BinaryWriter(File.Create(file))) {
                wav.Write(0x46464952); wav.Write(36 + recorded); wav.Write(0x45564157); wav.Write(0x20746D66); wav.Write(16);
                wav.Write((short)1); wav.Write((short)2); wav.Write(48000); wav.Write(192000); wav.Write((short)4); wav.Write((short)16);
                wav.Write(0x61746164); wav.Write(recorded);
                foreach (short sample in samples) wav.Write(sample);
            }
            return samples;
        } finally {
            waveInClose(input);
            Marshal.FreeHGlobal(data);
            Marshal.FreeHGlobal(header);
        }
    }

    // Level in dBFS of every 10 ms.
    public static double[] Levels(short[] samples) {
        var levels = new double[samples.Length / 960];
        for (int block = 0; block < levels.Length; block++) {
            double sum = 0;
            for (int at = 0; at < 960; at++) { double sample = samples[block * 960 + at] / 32768.0; sum += sample * sample; }
            levels[block] = 10 * Math.Log10(sum / 960 + 1e-12);
        }
        return levels;
    }

    // The strongest semitone between 110 and 988 Hz in every quarter of a second, as a MIDI number.
    public static int[] Notes(short[] samples) {
        const int window = 12000;
        var notes = new int[samples.Length / 2 / window];
        for (int part = 0; part < notes.Length; part++) {
            double best = -1;
            for (int note = 45; note <= 83; note++) {
                double turn = 2 * Math.PI * 440 * Math.Pow(2, (note - 69) / 12.0) / 48000, re = 0, im = 0;
                for (int at = 0; at < window; at++) {
                    int place = (part * window + at) * 2;
                    double sample = (samples[place] + samples[place + 1]) * (0.5 - 0.5 * Math.Cos(2 * Math.PI * at / window));
                    re += sample * Math.Cos(turn * at);
                    im += sample * Math.Sin(turn * at);
                }
                double power = re * re + im * im;
                if (power > best) { best = power; notes[part] = note; }
            }
        }
        return notes;
    }
}
'@
$Out = (New-Item -ItemType Directory -Force $Out).FullName
$Tone = (Resolve-Path $Tone).Path
$script:trace = ''
$script:failed = 0

function Say([string] $line) { Write-Host $line; Add-Content "$Out\result.txt" $line -Encoding ascii }
function Check([string] $what, [bool] $isRight) {
    if ($isRight) { Say "ok      $what" } else { $script:failed++; Say "not ok  $what"; Write-Host "::error::not ok  $what" }
}
function Until([scriptblock] $true_, [double] $seconds = 10) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while (-not (& $true_)) {
        if ($clock.Elapsed.TotalSeconds -gt $seconds) { return $false }
        Start-Sleep -Milliseconds 200
    }
    return $true
}
function Lines([string] $like) { @(Get-Content $script:trace -ErrorAction SilentlyContinue | Where-Object { $_ -like $like }) }
# The app's own word, once a second.
function Now {
    $last = [string](Lines '* play: *' | Select-Object -Last 1)
    $now = @{ line = $last; phase = ''; position = -1.0; output = ''; sounding = [long]-1; underruns = -1 }
    if ($last -match 'phase=(\w+).* position=([0-9.]+)/') {
        $now.phase = $Matches[1]
        $now.position = [double]::Parse($Matches[2], [Globalization.CultureInfo]::InvariantCulture)
    }
    if ($last -match 'output="([^"]*)" sounding=(\d+) underruns=(\d+)') {
        $now.output = $Matches[1]; $now.sounding = [long]$Matches[2]; $now.underruns = [int]$Matches[3]
    }
    return $now
}
function Wait-For($work, [Type] $type) {
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' }
    $task = $asTask.MakeGenericMethod($type).Invoke($null, @($work))
    [void]$task.Wait(5000)
    return $task.Result
}
function Start-App([string] $name) {
    $script:trace = "$Out\$name.txt"
    $app = Start-Process $Exe "--play-file `"$Tone`" --page downloads --data `"$env:TEMP\boomboom-$name`" --trace `"$($script:trace)`"" -PassThru
    [void]$app.Handle
    if (-not (Until { $app.Refresh(); $app.MainWindowHandle -ne [IntPtr]::Zero } 30)) { throw 'No window after 30 seconds' }
    return $app
}
function Quit-App($app) {
    # WM_COMMAND with the number of WindowsParts.QuitCommand.
    [void][Ear]::PostMessage($app.MainWindowHandle, 0x0111, [IntPtr]0xB04, [IntPtr]::Zero)
    if ($app.WaitForExit(10000)) { Check "the app ends with exit code $($app.ExitCode)" ($app.ExitCode -eq 0) } else { Check 'the app ends when it is told to' $false; $app.Kill() }
}
# What the other end of the cable hears. The tone never falls silent before its last second.
function Hear([string] $name, [int] $seconds) {
    try { $samples = [Ear]::Listen($seconds, "$Out\$name.wav") } catch { Check "${name}: recorded ($($_.Exception.Message))" $false; return }
    if ($samples.Length -lt $seconds * 90000) { Check "${name}: recorded ($($samples.Length) samples only)" $false; return }
    $levels = [Ear]::Levels($samples)
    $quiet = @($levels | Where-Object { $_ -lt -60 }).Count
    $sorted = @($levels | Sort-Object)
    $median = [math]::Round($sorted[[int]($sorted.Count / 2)], 1)
    $lowest = [math]::Round($sorted[0], 1)
    # The notes of make-tone's four chords.
    $chords = 48, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69
    $notes = [Ear]::Notes($samples)
    $right = @($notes | Where-Object { $chords -contains $_ }).Count
    Check "${name}: $seconds s recorded at the cable's other end: median $median dBFS, quietest 10 ms $lowest dBFS, $quiet of $($levels.Count) blocks below -60 dBFS" ($quiet -eq 0)
    Check "${name}: $right of $($notes.Count) quarter seconds have a note of the tone as their strongest" ($right -ge 0.9 * $notes.Count)
}

Say "sound services: $((Get-Service Audiosrv, AudioEndpointBuilder | ForEach-Object { "$($_.Name) $($_.Status)" }) -join ', ')"
$card = @(Get-PnpDevice -Class MEDIA -ErrorAction SilentlyContinue | Where-Object { $_.HardwareID -contains 'VBAudioVACWDM' })[0]
Check "a sound card is there: $($card.FriendlyName), $($card.Status)" ($card -and $card.Status -eq 'OK')
if ($script:failed) { exit 1 }
Get-PnpDevice -Class AudioEndpoint -ErrorAction SilentlyContinue | ForEach-Object { Say "endpoint: $($_.FriendlyName), $($_.Status)" }

# 1. As installed: play, pause, seek, next, the end of a song.
$app = Start-App 'plays'
Check 'the tone plays through a device' (Until { $n = Now; $n.phase -eq 'Playing' -and $n.position -ge 1 -and $n.output -like 'device *' } 30)
Say "the app's output: $((Now).output)"
Lines '*audio output*' | Select-Object -First 4 | ForEach-Object { Say $_ }
$a = Now
Hear 'as-installed' 8
$b = Now
Check "the position moves: $($a.position) to $($b.position) s, $($b.sounding - $a.sounding) frames given to the device" ($b.position -ge $a.position + 7 -and $b.sounding -gt $a.sounding + 300000)
$manager = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$session = @((Wait-For ($manager::RequestAsync()) $manager).GetSessions())[0]
if ($session) {
    [void](Wait-For ($session.TryPauseAsync()) ([bool]))
    Check 'pause pauses' (Until { (Now).phase -eq 'Paused' })
    Start-Sleep -Milliseconds 1500
    $a = Now; Start-Sleep -Seconds 3; $b = Now
    Check "and it stands still: $($a.position), $($b.position) s" ($a.position -eq $b.position)
    [void](Wait-For ($session.TryChangePlaybackPositionAsync([long]40000000)) ([bool]))
    [void](Wait-For ($session.TryPlayAsync()) ([bool]))
    Check 'it plays from the place asked for (4 s)' (Until { $n = Now; $n.phase -eq 'Playing' -and $n.position -ge 4 -and $n.position -lt 8 })
    [void](Wait-For ($session.TryChangePlaybackPositionAsync([long]170000000)) ([bool]))
    Check 'and from 17 s' (Until { (Now).position -ge 17 })
    Check 'the end of the song starts the next one' (Until { $n = Now; $n.phase -eq 'Playing' -and $n.position -ge 1 -and $n.position -lt 6 })
} else { Check 'Windows shows the app among its media controls' $false }
Check "underruns up to here: $((Now).underruns)" ((Now).underruns -eq 0)
Quit-App $app

# 2. Everything on at once, two minutes. The names of SoundJson.cs, EqualizerStore.cs and PlayerStore.cs.
$chosen = '{"isEnabled":true,"mode":"graphic","gains":[6,5,3,1,0,0,1,3,4,5],"bass":6,"isFullSoundEnabled":true}'
foreach ($name in 'everything-on', 'card-goes') {
    $data = (New-Item -ItemType Directory -Force "$env:TEMP\boomboom-$name").FullName
    [IO.File]::WriteAllText("$data\settings.json", ([ordered]@{ 'sound.settingsVersion' = 2; 'sound.separation' = $true; 'sound.settings' = $chosen; 'player.repeatMode' = 'all' } | ConvertTo-Json -Compress))
}
$app = Start-App 'everything-on'
Check 'everything on: plays through a device' (Until { $n = Now; $n.phase -eq 'Playing' -and $n.position -ge 1 -and $n.output -like 'device *' } 30)
$a = Now
$clock = [Diagnostics.Stopwatch]::StartNew()
Hear 'everything-on' 8
Start-Sleep -Milliseconds ([math]::Max(0, 123000 - $clock.ElapsedMilliseconds))
$b = Now
$seconds = [math]::Round($clock.Elapsed.TotalSeconds)
$sounded = [math]::Round(($b.sounding - $a.sounding) / 48000, 1)
Check "everything on: $seconds s, $sounded s of music given to the device, underruns $($b.underruns), $($b.output)" ($b.phase -eq 'Playing' -and $b.underruns -eq 0 -and $sounded -ge 115 -and $b.output -like 'device *')
Quit-App $app

# 3. The card is taken away while it plays, and comes back: first the card itself, then Windows' sound service.
# Disable-PnpDevice answers "Generic failure" for a card in use; pnputil can insist.
$ways = [ordered]@{
    'card' = @({ pnputil /disable-device $card.InstanceId /force }, { pnputil /enable-device $card.InstanceId })
    'sound service' = @({ Stop-Service Audiosrv -Force }, { Start-Service Audiosrv })
}
$app = Start-App 'card-goes'
Check 'before: plays through a device' (Until { $n = Now; $n.phase -eq 'Playing' -and $n.position -ge 2 -and $n.output -like 'device *' } 30)
foreach ($round in $ways.Keys) {
    try {
        Say "${round} off: $((& $ways[$round][0] | Out-String).Trim() -replace '\s+', ' ')"
        Check "${round}: the app sees that the device is gone" (Until { (Now).output -notlike 'device *' } 15)
        Start-Sleep -Seconds 4
        $n = Now
        Check "${round}: it lives and goes on or pauses: $($n.phase) at $($n.position) s, output '$($n.output)'" (-not $app.HasExited -and $n.phase -in 'Playing', 'Paused')
    } finally { Say "${round} on: $((& $ways[$round][1] | Out-String).Trim() -replace '\s+', ' ')" }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $isBack = Until { (Now).output -like 'device *' } 30
    Check "${round}: the device is back and in use after $([math]::Round($clock.Elapsed.TotalSeconds, 1)) s: $((Now).output)" $isBack
    # Not across the end of the song, whose last second fades.
    [void](Until { $n = Now; $n.position -ge 1 -and $n.position -le 11 } 25)
    $a = Now
    Hear "back-again-$($round -replace ' ', '-')" 5
    $b = Now
    Check "${round}: it sounds again: $($b.sounding - $a.sounding) frames, $($b.phase)" ($b.phase -eq 'Playing' -and $b.sounding -gt $a.sounding + 150000)
}
Quit-App $app
foreach ($name in 'plays', 'everything-on', 'card-goes') {
    $script:trace = "$Out\$name.txt"
    Check "${name}: nothing was written as a fault" (-not (Lines '*fault in*'))
}
if ($script:failed) { exit 1 }
exit 0
