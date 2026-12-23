# Plays tone.webm in the installed app through a real Windows output: the machine needs a sound card (GitHub's gets a virtual one,
# whose other end can be recorded). Takes the card away while it plays and gives it back. About seven minutes. Windows
# PowerShell 5.1, as an administrator, on GitHub's throwaway machine only. Keep this file ASCII.
# A hole is 1 ms or more of near silence after the sound began; another player is heard too, to tell the app's from the machine's.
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
using System.Collections.Generic;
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

    // Both sides, 16 bits at 48 kHz, from the default recording device.
    public static short[] Listen(int seconds) {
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
            return samples;
        } finally {
            waveInClose(input);
            Marshal.FreeHGlobal(data);
            Marshal.FreeHGlobal(header);
        }
    }

    public static void Save(string file, short[] samples) {
        int length = samples.Length * 2;
        using (var wav = new BinaryWriter(File.Create(file))) {
            wav.Write(0x46464952); wav.Write(36 + length); wav.Write(0x45564157); wav.Write(0x20746D66); wav.Write(16);
            wav.Write((short)1); wav.Write((short)2); wav.Write(48000); wav.Write(192000); wav.Write((short)4); wav.Write((short)16);
            wav.Write(0x61746164); wav.Write(length);
            foreach (short sample in samples) wav.Write(sample);
        }
    }

    // Another player's song: two tones a side, no fades.
    public static short[] Tones(int seconds) {
        var samples = new short[seconds * 96000];
        for (int at = 0; at < seconds * 48000; at++) {
            double turn = 2 * Math.PI * at / 48000;
            samples[at * 2] = (short)Math.Round(0.15 * 32767 * (Math.Sin(turn * 220) + 0.5 * Math.Sin(turn * 329.63)));
            samples[at * 2 + 1] = (short)Math.Round(0.15 * 32767 * (Math.Sin(turn * 261.63) + 0.5 * Math.Sin(turn * 392)));
        }
        return samples;
    }

    // A run of 48 frames or more within 3 steps of zero on both sides, after the first sound. "in the music" when 5 ms before and
    // after it are louder than -50 dBFS: the end of a song fades to nothing by itself. "goes on" when the wave steps no further
    // across it than it does beside it: then silence was put in and nothing was lost.
    public static string[] Holes(short[] samples) {
        var found = new List<string>();
        int frames = samples.Length / 2, at = 0;
        while (at < frames && IsQuiet(samples, at)) at++;
        int first = at;
        while (at < frames) {
            if (!IsQuiet(samples, at)) { at++; continue; }
            int from = at;
            while (at < frames && IsQuiet(samples, at)) at++;
            if (at - from < 48 || at == frames) continue;
            bool isInMusic = from - 240 >= first && at + 240 <= frames && Loudness(samples, from - 240) > 104 && Loudness(samples, at) > 104;
            int across = 0, beside = 0;
            for (int side = 0; side < 2; side++) {
                across = Math.Max(across, Math.Abs(samples[at * 2 + side] - samples[(from - 1) * 2 + side]));
                for (int i = Math.Max(first, from - 240) + 1; i < from; i++) beside = Math.Max(beside, Math.Abs(samples[i * 2 + side] - samples[i * 2 - 2 + side]));
                for (int i = at + 1; i < Math.Min(frames, at + 240); i++) beside = Math.Max(beside, Math.Abs(samples[i * 2 + side] - samples[i * 2 - 2 + side]));
            }
            found.Add(String.Format(System.Globalization.CultureInfo.InvariantCulture, "{0} at {1:F1} ms, {2} frames, the wave {3} (step {4}, beside it {5})",
                isInMusic ? "in the music" : "in a quiet place", from / 48.0, at - from, across <= 2 * beside + 6 ? "goes on" : "jumps", across, beside));
        }
        return found.ToArray();
    }
    static bool IsQuiet(short[] samples, int frame) { return Math.Abs((int)samples[frame * 2]) <= 3 && Math.Abs((int)samples[frame * 2 + 1]) <= 3; }
    static double Loudness(short[] samples, int frame) {
        double sum = 0;
        for (int i = frame * 2; i < frame * 2 + 480; i++) sum += (double)samples[i] * samples[i];
        return Math.Sqrt(sum / 480);
    }
    public static double Level(short[] samples) {
        double sum = 0;
        foreach (short sample in samples) sum += (double)sample * sample;
        return 20 * Math.Log10(Math.Sqrt(sum / Math.Max(1, samples.Length)) / 32768 + 1e-6);
    }

    // Windows' own loopback of the default output, by WASAPI.
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class DeviceEnumerator { }
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int flow, int mask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid id, int context, IntPtr about, [MarshalAs(UnmanagedType.IUnknown)] out object made);
    }
    [ComImport, Guid("1CB9AD4C-DBFA-4C32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioClient {
        [PreserveSig] int Initialize(int mode, uint flags, long duration, long period, ref Format format, IntPtr session);
        [PreserveSig] int GetBufferSize(out uint frames);
        [PreserveSig] int GetStreamLatency(out long latency);
        [PreserveSig] int GetCurrentPadding(out uint frames);
        [PreserveSig] int IsFormatSupported(int mode, ref Format format, out IntPtr closest);
        [PreserveSig] int GetMixFormat(out IntPtr format);
        [PreserveSig] int GetDevicePeriod(out long usual, out long least);
        [PreserveSig] int Start();
        [PreserveSig] int Stop();
        [PreserveSig] int Reset();
        [PreserveSig] int SetEventHandle(IntPtr handle);
        [PreserveSig] int GetService(ref Guid id, [MarshalAs(UnmanagedType.IUnknown)] out object service);
    }
    [ComImport, Guid("C8ADBD64-E71E-48A0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioCaptureClient {
        [PreserveSig] int GetBuffer(out IntPtr data, out uint frames, out uint flags, out ulong position, out ulong clock);
        [PreserveSig] int ReleaseBuffer(uint frames);
        [PreserveSig] int GetNextPacketSize(out uint frames);
    }

    static Thread loopback;
    static volatile bool isStopping;
    static List<short> looped;
    static int loopedBreaks;
    static string loopedError;

    public static void StartLoopback() {
        isStopping = false; looped = new List<short>(); loopedBreaks = 0; loopedError = "";
        loopback = new Thread(Loop) { IsBackground = true };
        loopback.Start();
    }
    public static short[] StopLoopback(out int breaks, out string error) {
        isStopping = true;
        bool isDone = loopback.Join(5000);
        breaks = loopedBreaks;
        error = isDone ? loopedError : "the loopback did not stop";
        return isDone ? looped.ToArray() : new short[0];
    }
    static void Must(int result) { if (result < 0) Marshal.ThrowExceptionForHR(result); }
    static void Loop() {
        string step = "MMDeviceEnumerator";
        IAudioClient client = null;
        try {
            var devices = (IMMDeviceEnumerator)new DeviceEnumerator();
            IMMDevice device; object made;
            step = "GetDefaultAudioEndpoint"; Must(devices.GetDefaultAudioEndpoint(0, 0, out device));
            var id = typeof(IAudioClient).GUID;
            step = "Activate"; Must(device.Activate(ref id, 23, IntPtr.Zero, out made));
            client = (IAudioClient)made;
            var format = new Format { Tag = 1, Channels = 2, Rate = 48000, BytesPerSecond = 192000, Align = 4, Bits = 16 };
            step = "Initialize"; Must(client.Initialize(0, 0x00020000u | 0x80000000u | 0x08000000u, 2000000, 0, ref format, IntPtr.Zero));
            id = typeof(IAudioCaptureClient).GUID;
            step = "GetService"; Must(client.GetService(ref id, out made));
            var capture = (IAudioCaptureClient)made;
            step = "Start"; Must(client.Start());
            bool isFirst = true;
            while (!isStopping) {
                uint next;
                step = "GetNextPacketSize"; Must(capture.GetNextPacketSize(out next));
                while (next > 0) {
                    IntPtr data; uint frames, flags; ulong position, clock;
                    step = "GetBuffer"; Must(capture.GetBuffer(out data, out frames, out flags, out position, out clock));
                    var packet = new short[frames * 2];
                    if ((flags & 2) == 0) Marshal.Copy(data, packet, 0, packet.Length);
                    looped.AddRange(packet);
                    if ((flags & 1) != 0 && !isFirst) loopedBreaks++;
                    isFirst = false;
                    step = "ReleaseBuffer"; Must(capture.ReleaseBuffer(frames));
                    step = "GetNextPacketSize"; Must(capture.GetNextPacketSize(out next));
                }
                Thread.Sleep(5);
            }
            step = "Stop"; Must(client.Stop());
        } catch (Exception e) {
            loopedError = step + " says 0x" + e.HResult.ToString("X8");
        } finally {
            if (client != null) Marshal.ReleaseComObject(client);
        }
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
# What the other end of the cable hears, and Windows' own loopback beside it.
function Hear([string] $name, [int] $seconds, [switch] $isOther) {
    [Ear]::StartLoopback()
    $samples = $null
    $trouble = ''
    try { $samples = [Ear]::Listen($seconds) } catch { $trouble = $_.Exception.Message }
    $breaks = 0
    $fault = ''
    $loop = [Ear]::StopLoopback([ref]$breaks, [ref]$fault)
    if (-not $trouble -and $samples.Length -lt $seconds * 90000) { $trouble = "$($samples.Length) samples only" }
    if ($trouble) {
        if ($isOther) { Say "--      ${name}, cable: not recorded ($trouble)" } else { Check "${name}: recorded ($trouble)" $false }
    } else { [Ear]::Save("$Out\$name.wav", $samples) }
    if ($fault) { Say "--      ${name}, loopback: $fault" } else { [Ear]::Save("$Out\$name-loopback.wav", $loop) }
    $ends = [ordered]@{}
    if (-not $trouble) { $ends['cable'] = $samples }
    if (-not $fault) { $ends['loopback'] = $loop }
    foreach ($end in $ends.Keys) {
        $heard = $ends[$end]
        $holes = @([Ear]::Holes($heard))
        $holes | Select-Object -First 40 | ForEach-Object { Say "hole    ${name}, ${end}: $_" }
        $inMusic = @($holes | Where-Object { $_ -like 'in the music*' }).Count
        $long = $heard.Length / 96000
        $rate = ($inMusic * 60 / [math]::Max(1, $long)).ToString('F1', [Globalization.CultureInfo]::InvariantCulture)
        $line = "${name}, ${end}: $inMusic holes in the music ($rate a minute), $($holes.Count - $inMusic) in quiet places, $([math]::Round($long, 1)) s, level $([math]::Round([Ear]::Level($heard), 1)) dBFS"
        if ($end -eq 'loopback') { $line += ", $breaks breaks told by Windows" }
        if ($end -eq 'cable' -and -not $isOther) { Check $line ($inMusic -eq 0) } else { Say "--      $line" }
    }
    if ($isOther -or $trouble) { return }
    # The notes of make-tone's four chords.
    $chords = 48, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69
    $notes = [Ear]::Notes($samples)
    $right = @($notes | Where-Object { $chords -contains $_ }).Count
    Check "${name}: $right of $($notes.Count) quarter seconds have a note of the tone as their strongest" ($right -ge 0.9 * $notes.Count)
}
# The same minute from a player that is not ours.
function Other([string] $name) {
    $file = "$env:TEMP\tones.wav"
    if (-not (Test-Path $file)) { [Ear]::Save($file, [Ear]::Tones(80)) }
    $player = New-Object System.Media.SoundPlayer $file
    $player.Load()
    $player.Play()
    Start-Sleep -Seconds 2
    Hear $name 60 -isOther
    $player.Stop()
    $player.Dispose()
}

Say "sound services: $((Get-Service Audiosrv, AudioEndpointBuilder | ForEach-Object { "$($_.Name) $($_.Status)" }) -join ', ')"
$card = @(Get-PnpDevice -Class MEDIA -ErrorAction SilentlyContinue | Where-Object { $_.HardwareID -contains 'VBAudioVACWDM' })[0]
Check "a sound card is there: $($card.FriendlyName), $($card.Status)" ($card -and $card.Status -eq 'OK')
if ($script:failed) { exit 1 }
Get-PnpDevice -Class AudioEndpoint -ErrorAction SilentlyContinue | ForEach-Object { Say "endpoint: $($_.FriendlyName), $($_.Status)" }

Other 'other-before'

# 1. As installed: play, pause, seek, next, the end of a song.
# The tone is 20 s long and is heard for 60.
$data = (New-Item -ItemType Directory -Force "$env:TEMP\boomboom-plays").FullName
[IO.File]::WriteAllText("$data\settings.json", (@{ 'player.repeatMode' = 'all' } | ConvertTo-Json -Compress))
$app = Start-App 'plays'
Check 'the tone plays through a device' (Until { $n = Now; $n.phase -eq 'Playing' -and $n.position -ge 1 -and $n.output -like 'device *' } 30)
Say "the app's output: $((Now).output)"
Lines '*audio output*' | Select-Object -First 4 | ForEach-Object { Say $_ }
$a = Now
Hear 'as-installed' 60
$b = Now
Check "it goes on: at $($b.position) s, $($b.sounding - $a.sounding) frames given to the device" ($b.position -ge 0 -and $b.sounding -gt $a.sounding + 2700000)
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
Hear 'everything-on' 60
Start-Sleep -Milliseconds ([math]::Max(0, 123000 - $clock.ElapsedMilliseconds))
$b = Now
$seconds = [math]::Round($clock.Elapsed.TotalSeconds)
$sounded = [math]::Round(($b.sounding - $a.sounding) / 48000, 1)
Check "everything on: $seconds s, $sounded s of music given to the device, underruns $($b.underruns), $($b.output)" ($b.phase -eq 'Playing' -and $b.underruns -eq 0 -and $sounded -ge 115 -and $b.output -like 'device *')
Quit-App $app
Other 'other-after'

# 3. The card is taken away while it plays, and comes back, by way of Windows' sound service.
# The card alone cannot be taken from a playing app here: Windows wants a restart first (Disable-PnpDevice and pnputil).
$ways = [ordered]@{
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
