import CoreGraphics
import PassthroughCore
import ScreenClient
import XCTest
@testable import RemoteDesktop

final class WindowsDisplayTests: XCTestCase {
    /// View areas in pixels, portrait: (name, phone or iPad, width, height).
    private let devices: [(String, WindowsDisplay.Device, CGFloat, CGFloat)] = [
        ("iPhone SE", .phone, 750, 1334),
        ("iPhone 16 Pro", .phone, 1206, 2622),
        ("iPhone 16 Pro Max", .phone, 1320, 2868),
        ("iPad mini", .pad, 1488, 2266),
        ("iPad Pro 11", .pad, 1668, 2420),
        ("iPad Pro 13", .pad, 2064, 2752),
    ]

    func testFitHasTheViewsShapeAndTurnsWithIt() {
        for (name, device, width, height) in devices {
            for space in WindowsDisplay.spaces {
                let portrait = WindowsDisplay.shape(.fit, device: device, viewPixels: CGSize(width: width, height: height), space: space)
                let landscape = WindowsDisplay.shape(.fit, device: device, viewPixels: CGSize(width: height, height: width), space: space)
                XCTAssertEqual(landscape.width, portrait.height, name)
                XCTAssertEqual(landscape.height, portrait.width, name)
                // The view's own proportions, within a rounding to even pixels.
                XCTAssertEqual(Double(portrait.width) / Double(portrait.height), Double(width) / Double(height), accuracy: 0.01, name)
                XCTAssertEqual(portrait.width % 2, 0, name)
                XCTAssertEqual(portrait.height % 2, 0, name)
                XCTAssertLessThanOrEqual(portrait.width, Int(width), name)
            }
        }
    }

    /// Windows' scale is never changed: the session keeps the PC's own, whatever the device and the text size.
    func testTheSessionKeepsThePCsOwnScale() {
        for (name, device, width, height) in devices {
            for space in WindowsDisplay.spaces {
                for shape in WindowsDisplay.Shape.allCases {
                    let view = CGSize(width: width, height: height)
                    XCTAssertEqual(WindowsDisplay.shape(shape, device: device, viewPixels: view, space: space).desktopScale, 100, name)
                    for scale in [100, 125, 150, 200] {
                        let host = HostDisplay(width: 2560, height: 1440, scale: scale)
                        XCTAssertEqual(WindowsDisplay.shape(shape, device: device, viewPixels: view, space: space, host: host).desktopScale,
                                       scale, name)
                    }
                }
            }
        }
        // A scale Windows doesn't have is not passed on.
        let odd = HostDisplay(width: 2560, height: 1440, scale: 137)
        XCTAssertEqual(WindowsDisplay.shape(.fit, device: .phone, viewPixels: CGSize(width: 1206, height: 2622), space: 100, host: odd).desktopScale, 100)
    }

    /// Text size is how many pixels are asked for: the short side has its target in points at the PC's scale.
    func testTextSizeIsPixelsAskedFor() {
        let view = CGSize(width: 1206, height: 2622)
        // 1206 across at 600 points is a zoom of 200 %: 603 pixels at the PC's 100 %.
        XCTAssertEqual(WindowsDisplay.shape(.fit, device: .phone, viewPixels: view, space: 100).width, 602)
        XCTAssertEqual(WindowsDisplay.shape(.fit, device: .phone, viewPixels: view, space: 80).width, 482)    // 250 %
        XCTAssertEqual(WindowsDisplay.shape(.fit, device: .phone, viewPixels: view, space: 125).width, 804)   // 150 %
        // A PC at 150 % draws the same points in half as many pixels again.
        let host = HostDisplay(width: 3840, height: 2160, scale: 150)
        XCTAssertEqual(WindowsDisplay.shape(.fit, device: .phone, viewPixels: view, space: 100, host: host).width, 904)
        // Larger text never asks for more pixels than more space.
        for (name, device, width, height) in devices {
            let sizes = [80, 100, 125].map { WindowsDisplay.shape(.fit, device: device, viewPixels: CGSize(width: width, height: height), space: $0).width }
            XCTAssertLessThanOrEqual(sizes[0], sizes[1], name)
            XCTAssertLessThanOrEqual(sizes[1], sizes[2], name)
        }
    }

    func testThePCsOwnSizeIsItsMonitorAsItIs() {
        let host = HostDisplay(width: 5120, height: 1440, scale: 100)
        for space in WindowsDisplay.spaces {
            for view in [CGSize(width: 1206, height: 2622), CGSize(width: 2622, height: 1206)] {
                XCTAssertEqual(WindowsDisplay.shape(.own, device: .phone, viewPixels: view, space: space, host: host),
                               ScreenShape(width: 5120, height: 1440, desktopScale: 100, deviceScale: 100))
            }
        }
        // A PC that said nothing, or something Remote Desktop can't be asked for: the standard shape.
        let standard = WindowsDisplay.shape(.standard, device: .phone, viewPixels: CGSize(width: 1206, height: 2622), space: 100)
        XCTAssertEqual(WindowsDisplay.shape(.own, device: .phone, viewPixels: CGSize(width: 1206, height: 2622), space: 100), standard)
        let tiny = HostDisplay(width: 100, height: 100, scale: 100)
        XCTAssertEqual(WindowsDisplay.shape(.own, device: .phone, viewPixels: CGSize(width: 1206, height: 2622), space: 100, host: tiny), standard)
    }

    func testDeviceScaleFollowsTheDesktopScale() {
        XCTAssertEqual(WindowsDisplay.deviceScale(for: 100), 100)
        XCTAssertEqual(WindowsDisplay.deviceScale(for: 125), 100)
        XCTAssertEqual(WindowsDisplay.deviceScale(for: 150), 140)
        XCTAssertEqual(WindowsDisplay.deviceScale(for: 225), 140)
        XCTAssertEqual(WindowsDisplay.deviceScale(for: 250), 180)
        XCTAssertEqual(WindowsDisplay.deviceScale(for: 500), 180)
    }

    func testSidesAreEvenAndWithinDisplayControlsLimits() {
        let tiny = WindowsDisplay.shape(.fit, device: .phone, viewPixels: CGSize(width: 120, height: 90), space: 100)
        XCTAssertEqual(tiny.width, 200)
        XCTAssertEqual(tiny.height, 200)
        let nothing = WindowsDisplay.shape(.fit, device: .phone, viewPixels: .zero, space: 100)
        XCTAssertEqual(nothing.width, 200)
        XCTAssertEqual(nothing.height, 200)
        for (name, device, width, height) in devices {
            for shape in WindowsDisplay.Shape.allCases {
                let made = WindowsDisplay.shape(shape, device: device, viewPixels: CGSize(width: width + 1, height: height + 1), space: 100)
                XCTAssertEqual(made.width % 2, 0, name)
                XCTAssertEqual(made.height % 2, 0, name)
                XCTAssertTrue((200...8192).contains(made.width) && (200...8192).contains(made.height), name)
            }
        }
    }

    func testAViewPastTheCapsIsAskedForProportionallySmaller() {
        let long = WindowsDisplay.shape(.fit, device: .pad, viewPixels: CGSize(width: 6000, height: 1000), space: 125)
        XCTAssertLessThanOrEqual(long.width, 4096)
        XCTAssertEqual(Double(long.width) / Double(long.height), 6, accuracy: 0.1)
        let large = WindowsDisplay.shape(.fit, device: .pad, viewPixels: CGSize(width: 4000, height: 3000), space: 125)
        XCTAssertLessThanOrEqual(large.width * large.height, 8_300_000)
        XCTAssertEqual(Double(large.width) / Double(large.height), 4.0 / 3.0, accuracy: 0.01)
    }

    func testStandardIsSixteenByTenHoweverTheDeviceIsHeld() {
        for space in WindowsDisplay.spaces {
            let portrait = WindowsDisplay.shape(.standard, device: .phone, viewPixels: CGSize(width: 1206, height: 2622), space: space)
            let landscape = WindowsDisplay.shape(.standard, device: .phone, viewPixels: CGSize(width: 2622, height: 1206), space: space)
            XCTAssertEqual(portrait, landscape)
            XCTAssertEqual(Double(portrait.width) / Double(portrait.height), 1.6, accuracy: 0.01)
        }
        // 1920 x 1200 drawn at 150 % is 1280 x 800 at the PC's 100 %; an iPad's 2560 x 1600 at 200 % likewise.
        XCTAssertEqual(WindowsDisplay.shape(.standard, device: .phone, viewPixels: .zero, space: 100), ScreenShape(width: 1280, height: 800))
        XCTAssertEqual(WindowsDisplay.shape(.standard, device: .pad, viewPixels: .zero, space: 100), ScreenShape(width: 1280, height: 800))
        XCTAssertEqual(WindowsDisplay.shape(.standard, device: .pad, viewPixels: .zero, space: 125).width, 1706)
    }

    func testOnlyAChangeWorthItIsAsked() {
        let current = ScreenShape(width: 1000, height: 2000)
        XCTAssertTrue(WindowsDisplay.worthAsking(current, current: nil))
        XCTAssertFalse(WindowsDisplay.worthAsking(current, current: current))
        XCTAssertFalse(WindowsDisplay.worthAsking(ScreenShape(width: 1020, height: 1960), current: current))   // 2 % each way
        XCTAssertTrue(WindowsDisplay.worthAsking(ScreenShape(width: 1000, height: 1900), current: current))    // 5 % shorter
        XCTAssertTrue(WindowsDisplay.worthAsking(ScreenShape(width: 2000, height: 1000), current: current))    // turned
        XCTAssertTrue(WindowsDisplay.worthAsking(ScreenShape(width: 1000, height: 2000, desktopScale: 150), current: current))
    }

    /// A Mac's window, plain: its points at the PC's own scale, as before the sharp choice.
    func testAMacWindowPlainIsItsPointsAtThePCsScale() {
        let retina = CGSize(width: 2880, height: 1800)
        XCTAssertEqual(WindowsDisplay.macWindow(pixels: retina, scale: 2), ScreenShape(width: 1440, height: 900))
        XCTAssertEqual(WindowsDisplay.macWindow(pixels: retina, scale: 2, hostScale: 150),
                       ScreenShape(width: 2160, height: 1350, desktopScale: 150, deviceScale: 140))
        // Never under 800 x 600.
        XCTAssertEqual(WindowsDisplay.macWindow(pixels: CGSize(width: 960, height: 600), scale: 2), ScreenShape(width: 800, height: 600))
    }

    /// Sharp: the display's own pixels, Windows' scale raised by as much, so things stay the size they were.
    func testAMacWindowSharpUsesTheDisplaysPixels() {
        let retina = CGSize(width: 2880, height: 1800)
        XCTAssertEqual(WindowsDisplay.macWindow(pixels: retina, scale: 2, sharp: true),
                       ScreenShape(width: 2880, height: 1800, desktopScale: 200, deviceScale: 140))
        // A display at 1x has no more pixels to give: the plain shape.
        let plain = CGSize(width: 1440, height: 900)
        XCTAssertEqual(WindowsDisplay.macWindow(pixels: plain, scale: 1, sharp: true), WindowsDisplay.macWindow(pixels: plain, scale: 1))
    }

    /// Past the caps, the largest scale step that fits, and the same size of things at it.
    func testAMacWindowSharpPastTheCapsTakesASmallerStep() {
        // 1512 x 945 points at the PC's 150 %: 2268 x 1418, twice that is past the caps; 225 % (1.5x) fits.
        let shape = WindowsDisplay.macWindow(pixels: CGSize(width: 3024, height: 1890), scale: 2, hostScale: 150, sharp: true)
        XCTAssertEqual(shape.desktopScale, 225)
        XCTAssertEqual(shape.deviceScale, 140)
        XCTAssertLessThanOrEqual(max(shape.width, shape.height), 4096)
        XCTAssertLessThanOrEqual(shape.width * shape.height, 8_300_000)
        XCTAssertEqual(Double(shape.width) / Double(shape.height), 1.6, accuracy: 0.01)
        // A 5K display full screen: never past 4096 or the pixel cap, never under the PC's own scale.
        let huge = WindowsDisplay.macWindow(pixels: CGSize(width: 5120, height: 2880), scale: 2, hostScale: 100, sharp: true)
        XCTAssertLessThanOrEqual(huge.width * huge.height, 8_300_000)
        XCTAssertGreaterThanOrEqual(huge.desktopScale, 100)
        XCTAssertEqual(huge.width % 2, 0)
        XCTAssertEqual(huge.height % 2, 0)
    }

    /// Just short of room for 200 %: the step below, never one past the pixel cap.
    func testAMacWindowSharpNeverRoundsPastThePixelCap() {
        let shape = WindowsDisplay.macWindow(pixels: CGSize(width: 3652, height: 2284), scale: 2, sharp: true)
        XCTAssertEqual(shape.desktopScale, 175)
        XCTAssertLessThanOrEqual(shape.width * shape.height, 8_300_000)
    }

    /// Plain too: a large display at a high PC scale is held to the pixel cap, in the window's proportions.
    func testAMacWindowPlainIsHeldToThePixelCap() {
        let shape = WindowsDisplay.macWindow(pixels: CGSize(width: 5120, height: 2880), scale: 2, hostScale: 200)
        XCTAssertEqual(shape.desktopScale, 200)
        XCTAssertLessThanOrEqual(shape.width * shape.height, 8_300_000)
        XCTAssertEqual(Double(shape.width) / Double(shape.height), 16.0 / 9.0, accuracy: 0.01)
    }

    func testAChangeSettlesAndWindowsIsAskedAtMostOnceEveryTwoSeconds() {
        // Never asked: only the settle.
        XCTAssertEqual(WindowsDisplay.wait(now: 100, lastAsked: nil), 1)
        // Asked long ago: only the settle.
        XCTAssertEqual(WindowsDisplay.wait(now: 100, lastAsked: 90), 1)
        // Asked 0.2 s ago: the rest of the two seconds.
        XCTAssertEqual(WindowsDisplay.wait(now: 100.2, lastAsked: 100), 1.8, accuracy: 0.0001)
        // Asked 1.5 s ago: the settle is the longer wait.
        XCTAssertEqual(WindowsDisplay.wait(now: 101.5, lastAsked: 100), 1, accuracy: 0.0001)
    }
}
