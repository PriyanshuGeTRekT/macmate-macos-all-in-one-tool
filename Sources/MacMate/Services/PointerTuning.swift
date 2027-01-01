import Foundation
import IOKit.hid
import IOKit.hidsystem

/// Pointer acceleration and speed of a single mouse. Values are set on the mouse's own HID service,
/// so the trackpad and the settings in System Settings are never changed.
enum PointerTuning {
    static let linearKey = "HIDUseLinearScalingMouseAcceleration"
    static let speedKey = "HIDMouseAcceleration"
    /// Negative acceleration switches the curve off entirely; used when a mouse refuses linear scaling.
    static let noCurve = -65536

    struct Values: Equatable {
        /// True: the pointer moves the same distance per count at every speed.
        var linear: Bool
        /// Tracking speed, 16.16 fixed point.
        var speed: Int
    }

    static func fixed(_ speed: Double) -> Int { Int((speed * 65536).rounded()) }

    /// What System Settings › Mouse asks for. Mice go back to this when MacMate lets go of them.
    static func system(_ read: (String) -> Any? = { UserDefaults.standard.object(forKey: $0) }) -> Values {
        let speed = (read("com.apple.mouse.scaling") as? NSNumber)?.doubleValue ?? 0.6875
        let linear = (read("com.apple.mouse.linear") as? NSNumber)?.boolValue ?? false
        return Values(linear: linear, speed: fixed(speed))
    }

    /// The values a mouse should have, or nil when MacMate has nothing to change.
    static func wanted(enabled: Bool, accelerationOff: Bool, speedOverride: Bool, speed: Double, system: Values) -> Values? {
        guard enabled, accelerationOff || speedOverride else { return nil }
        return Values(linear: accelerationOff || system.linear,
                      speed: speedOverride ? fixed(max(0, min(3, speed))) : system.speed)
    }

    /// The public "simple" client may not set linear scaling, and the write fails without an error.
    /// The full client may. Falls back to the simple one if Apple ever removes it.
    static func makeClient() -> IOHIDEventSystemClient? {
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<IOHIDEventSystemClient>?
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOHIDEventSystemClientCreate"),
           let client = unsafeBitCast(sym, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue(),
           let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient], !services.isEmpty {
            return client
        }
        return IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    }

    static func read(_ s: IOHIDServiceClient) -> Values {
        func number(_ key: String) -> NSNumber? { IOHIDServiceClientCopyProperty(s, key as CFString) as? NSNumber }
        return Values(linear: number(linearKey)?.boolValue ?? false, speed: number(speedKey)?.intValue ?? 0)
    }

    static func hasSpeed(_ s: IOHIDServiceClient) -> Bool { IOHIDServiceClientCopyProperty(s, speedKey as CFString) != nil }

    /// Runs `restore` on every service and returns the mice where any of them failed.
    static func failures<S>(in handles: [String: [S]], _ restore: (S) -> Bool) -> [String] {
        handles.filter { $0.value.map(restore).contains(false) }.map(\.key).sorted()
    }

    /// Brings one mouse to `values` and reads them back. Writes nothing when they are already set.
    /// Returns false when the mouse did not take them.
    @discardableResult
    static func apply(_ values: Values, to s: IOHIDServiceClient) -> Bool {
        let now = read(s)
        if now == values { return true }
        if now.linear != values.linear {
            IOHIDServiceClientSetProperty(s, linearKey as CFString, NSNumber(value: values.linear ? 1 : 0))
        }
        var speed = values.speed
        if values.linear, !read(s).linear { speed = noCurve }
        if now.speed != speed {
            IOHIDServiceClientSetProperty(s, speedKey as CFString, NSNumber(value: speed))
        }
        let after = read(s)
        return after.speed == speed && (after.linear == values.linear || speed == noCurve)
    }
}
