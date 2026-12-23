import Foundation
#if os(macOS)
import CoreGraphics
#elseif os(iOS)
import UIKit
#endif

/// Where the loudspeakers built into this device stand, as "Speaker separation" needs it: how many degrees each is to the side
/// of straight ahead, from half the distance between them and how far away one usually sits. All distances are estimates.
enum OwnSpeakers {
    @MainActor static var degrees: Double {
        #if os(macOS)
        return degrees(screenWidth: builtInScreenWidth)
        #elseif os(iOS)
        // A phone held sideways: 14 cm between the loudspeakers (6.1 to 6.3 inch), 36 cm away.
        return UIDevice.current.userInterfaceIdiom == .phone ? 11 : unknown
        #else
        return unknown
        #endif
    }

    /// Other loudspeakers in one case (an iPad). A Mac mini's or a Mac Studio's is a single one, for which the angle means nothing.
    static let unknown = 18.0
    /// A laptop whose screen is not known: its lid is closed.
    static let unknownLaptop = 14.0

    /// From the width of the Mac's own screen in millimetres, so that a model that comes later is right, too.
    static func degrees(screenWidth: Double?) -> Double {
        guard let screenWidth, screenWidth > 0 else { return unknownLaptop }
        // iMac (24 inch, 520 mm): about 40 cm between the loudspeakers, 58 cm away.
        guard screenWidth < 400 else { return 19 }
        // A laptop: its loudspeakers lie beside the keyboard, about 12 mm in from the edges of the screen, 56 cm away. 13 inch
        // (290 mm) 13 degrees, 14 inch (302 mm) 14, 16 inch (345 mm) 16.
        return atan((screenWidth / 2 - 12) / 560) * 180 / .pi
    }

    #if os(macOS)
    private static var builtInScreenWidth: Double? {
        var screens = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &screens, &count) == .success else { return nil }
        return screens.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }.map { CGDisplayScreenSize($0).width }
    }
    #endif
}
