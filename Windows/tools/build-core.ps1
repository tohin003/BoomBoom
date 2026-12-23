# Builds the sound engine (Android/core) for Windows and puts it where BoomBoom.csproj looks for it.
# Wants Rust, CMake and clang-cl (LLVM) on the PATH, as GitHub's Windows machines have them. Keep this file ASCII.
$ErrorActionPreference = 'Stop'
$target = 'x86_64-pc-windows-msvc'
$windows = Split-Path $PSScriptRoot
$core = Join-Path (Split-Path $windows) 'Android/core'
$native = Join-Path $windows 'native'

# The C runtime goes into the library: a PC without Microsoft's redistributable package runs the app too.
$env:RUSTFLAGS = '-C target-feature=+crt-static'
Push-Location $core
try {
    rustup target add $target
    if ($LASTEXITCODE) { throw "rustup answered $LASTEXITCODE" }
    cargo build --release --locked --lib --target $target
    if ($LASTEXITCODE) { throw "cargo answered $LASTEXITCODE" }
} finally {
    Pop-Location
}
New-Item -ItemType Directory -Force $native | Out-Null
$dll = Join-Path $native 'boomengine.dll'
Copy-Item (Join-Path $core "target/$target/release/boomcore.dll") $dll -Force

# Every function the app asks for has to be in the library.
$asked = Select-String -Path (Join-Path $windows 'BoomBoom/Engine/NativeMethods.cs') -Pattern 'EntryPoint = "(\w+)"' |
    ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique
Add-Type -Namespace BoomBuild -Name Loader -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr LoadLibraryW(string path);
[DllImport("kernel32.dll", CharSet = CharSet.Ansi)] public static extern IntPtr GetProcAddress(IntPtr module, string name);
'@
$module = [BoomBuild.Loader]::LoadLibraryW((Resolve-Path $dll).Path)
if ($module -eq [IntPtr]::Zero) { throw "Windows cannot load $dll" }
$missing = @($asked | Where-Object { [BoomBuild.Loader]::GetProcAddress($module, $_) -eq [IntPtr]::Zero })
$asked | ForEach-Object { "export $_" }
if (-not $asked -or $missing) { throw "Missing exports: $($missing -join ', ')" }
"$dll, $((Get-Item $dll).Length) bytes, $(@($asked).Count) exports"
