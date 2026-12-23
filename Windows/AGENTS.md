# BoomBoom for Windows: brief for everyone working in `Windows/`

Read the repository's `AGENTS.md` first (rule 10: state is one explicit value, changed in one place). The Kotlin of
`Android/` is what is ported; where the newest Swift in `Packages/` is ahead of it, follow the Swift. Look and layout
follow the Mac app (`Packages/BoomFeatures`), drawn with Windows' own controls.

## The parts

| Path | What | Target |
|---|---|---|
| `BoomCore/` | Models and the YouTube Music data client (port of `Android/innertube`). Namespace `BoomBoom.Core` | `net10.0` |
| `BoomLogic/` | The stores, the capture broker, caches, the update check (port of `Android/logic` and `Android/app/.../capture`, `runtime/LiveEngine`). Namespace `BoomBoom.Logic` | `net10.0` |
| `BoomBoom.UI/` | The screens, in C# without markup. Namespace `BoomBoom.UI` | `net10.0-windows10.0.19041.0` |
| `BoomBoom/` | The exe: `App.xaml`, start-up, the hidden tab (WebView2), the native engine's face, tray, media keys, taskbar | same |
| `Tests/BoomCore.Tests`, `Tests/BoomLogic.Tests` | xunit, run on the Mac too | `net10.0` |
| `../Android/core/src/wasapi.rs`, `c_api.rs` | The engine's Windows output and its C interface: `boomengine.dll` | Rust |
| `installer/` | Inno Setup | |

`BoomCore` and `BoomLogic` know nothing of Windows: no `Microsoft.UI`, no P/Invoke.

## Rules

- `~/.dotnet/dotnet` is the SDK (10.0.405). Build only your own project: `dotnet build Windows/BoomCore`, never the solution.
- No package beyond those already in the project files without the lead's say-so (the connection is metered).
- House style: explicit states (sealed record hierarchies), comments that say why in plain words, British spelling in
  what the listener reads, no names, logos or artwork of YouTube or Google. No secrets, cookies, tokens, names, paths
  or e-mail addresses in files or logs: this branch is public.
- Nothing from the network or from a file on disk may throw past the class that read it, and damaged files are
  survived (kept aside as `<name>.damaged`, never silently overwritten when they held the listener's data).
- No git commands. The lead commits.

## How Kotlin becomes C#

- `StateFlow<T>` is `Observable<T>` (`BoomLogic/Contract.cs`, spec in `CONTRACT.md`): `Value` and `Changed`. State types are `record`s and
  their lists `IReadOnlyList<T>`; a store has `Observable<XState> State` and the same shortcuts as the Kotlin one.
- `suspend fun x()` is `Task<T> XAsync(…, CancellationToken cancel = default)`. `CoroutineScope` is gone.
- **One thread.** A store lives on the thread that made it (the UI thread) and its `SynchronizationContext`. Inside a
  store never use `ConfigureAwait(false)`, `Task.Run` for logic, or locks. Fire-and-forget work catches everything
  but cancellation. A late answer names what it was for and is dropped when that is no longer current.
- **Time** is a `TimeProvider` given to the constructor (last, default `TimeProvider.System`): `time.Now()` in
  milliseconds since 1970, `Task.Delay(span, time, cancel)`. Tests use `TestLoop` (`Tests/BoomLogic.Tests/TestLoop.cs`):
  a `TimeProvider` and `SynchronizationContext` in one, whose `Advance` runs all that became due in order.
- Sealed classes are `abstract record` with nested `sealed record`s; Kotlin's `data object` is a parameterless one.
- JSON is `System.Text.Json`, source-generated (`JsonSerializerContext`), never by reflection: the app may be compiled
  ahead of time.
