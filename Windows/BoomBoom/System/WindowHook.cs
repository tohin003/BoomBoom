using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using BoomBoom.UI;

namespace BoomBoom;

/// <summary>
/// Hears every message Windows sends to the app's window, before the window itself does. Windows calls a static function, and
/// a handle keeps this object alive until the window or <see cref="Dispose"/> lets go: nothing here can be collected too early.
/// </summary>
internal sealed unsafe partial class WindowHook : IDisposable
{
    private const uint Destroyed = 0x0082;
    private const nuint Id = 0xB00B;

    private readonly nint window;
    private readonly Func<uint, nuint, nint, bool> handle;
    private GCHandle self;

    /// <param name="handle">Answers true for a message that is dealt with and must not reach the window.</param>
    public WindowHook(nint window, Func<uint, nuint, nint, bool> handle)
    {
        this.window = window;
        this.handle = handle;
        self = GCHandle.Alloc(this);
        if (SetWindowSubclass(window, &Receive, Id, (nuint)GCHandle.ToIntPtr(self))) return;
        self.Free();
        throw new InvalidOperationException("The window's messages cannot be heard.");
    }

    public void Dispose()
    {
        if (!self.IsAllocated) return;
        RemoveWindowSubclass(window, &Receive, Id);
        self.Free();
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static nint Receive(nint window, uint message, nuint wide, nint about, nuint id, nuint data)
    {
        try
        {
            var hook = (WindowHook)GCHandle.FromIntPtr((nint)data).Target!;
            if (message == Destroyed) hook.Dispose();
            else if (hook.handle(message, wide, about)) return 0;
        }
        catch (Exception error)
        {
            // An exception that reaches Windows ends the app.
            Trace.Fault("a window message", error);
        }
        return DefSubclassProc(window, message, wide, about);
    }

    [LibraryImport("comctl32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowSubclass(nint window,
        delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nuint, nuint, nint> receive, nuint id, nuint data);

    [LibraryImport("comctl32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool RemoveWindowSubclass(nint window,
        delegate* unmanaged[Stdcall]<nint, uint, nuint, nint, nuint, nuint, nint> receive, nuint id);

    [LibraryImport("comctl32.dll")]
    private static partial nint DefSubclassProc(nint window, uint message, nuint wide, nint about);
}
