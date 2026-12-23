using System.Buffers.Binary;

namespace BoomBoom;

internal enum ButtonShape { Previous, Play, Pause, Next }

/// <summary>The pictures on the taskbar's buttons, drawn here so that they are sharp at every scale.</summary>
internal static class ButtonPicture
{
    private const int HeaderSize = 40;

    /// <summary>One icon as Windows' icon files hold it: a header, the picture from its last line up, and an empty mask.</summary>
    /// <param name="shade">255 for white, 0 for black.</param>
    public static byte[] Icon(ButtonShape shape, int side, byte shade)
    {
        var icon = new byte[HeaderSize + side * side * 4 + side * ((side + 31) / 32 * 4)];
        BinaryPrimitives.WriteInt32LittleEndian(icon, HeaderSize);
        BinaryPrimitives.WriteInt32LittleEndian(icon.AsSpan(4), side);
        // The picture and its mask count together.
        BinaryPrimitives.WriteInt32LittleEndian(icon.AsSpan(8), side * 2);
        BinaryPrimitives.WriteInt16LittleEndian(icon.AsSpan(12), 1);
        BinaryPrimitives.WriteInt16LittleEndian(icon.AsSpan(14), 32);
        for (var y = 0; y < side; y++)
        {
            for (var x = 0; x < side; x++)
            {
                var at = HeaderSize + ((side - 1 - y) * side + x) * 4;
                icon[at] = icon[at + 1] = icon[at + 2] = shade;
                icon[at + 3] = Cover(shape, x, y, side);
            }
        }
        return icon;
    }

    /// <summary>How much of a pixel the shape covers, from 8 by 8 points in it.</summary>
    private static byte Cover(ButtonShape shape, int x, int y, int side)
    {
        var inside = 0;
        for (var i = 0; i < 64; i++)
        {
            if (Has(shape, (x + (i % 8 + 0.5) / 8) / side, (y + (i / 8 + 0.5) / 8) / side)) inside++;
        }
        return (byte)(inside * 255 / 64);
    }

    private static bool Has(ButtonShape shape, double x, double y)
    {
        var up = Math.Abs(y - 0.5);
        return shape switch
        {
            ButtonShape.Play => x >= 0.25 && up <= 0.36 * (0.87 - x) / 0.62,
            ButtonShape.Pause => up <= 0.34 && Math.Abs(x - 0.5) is >= 0.09 and <= 0.27,
            ButtonShape.Next => (x >= 0.16 && up <= 0.33 * (0.7 - x) / 0.54) || (up <= 0.33 && x is >= 0.7 and <= 0.82),
            _ => Has(ButtonShape.Next, 1 - x, y),
        };
    }
}
