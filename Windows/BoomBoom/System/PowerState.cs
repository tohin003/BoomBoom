using System.Runtime.InteropServices;

namespace BoomBoom;

/// <summary>Keeps the PC from going to sleep by itself while music plays. The screen may go off. UI thread only: Windows
/// remembers the wish with the thread that made it.</summary>
internal sealed partial class PowerState : IDisposable
{
    private const uint Continuous = 0x80000000, SystemRequired = 1;

    public bool IsKeptAwake
    {
        get;
        set
        {
            if (value == field) return;
            field = value;
            SetThreadExecutionState(value ? Continuous | SystemRequired : Continuous);
        }
    }

    public void Dispose() => IsKeptAwake = false;

    [LibraryImport("kernel32.dll")]
    private static partial uint SetThreadExecutionState(uint wishes);
}
