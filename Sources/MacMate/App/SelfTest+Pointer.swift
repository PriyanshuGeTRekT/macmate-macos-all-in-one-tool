import Foundation
import IOKit.hid
import IOKit.hidsystem

extension SelfTest {
    static func runPointerTests() {
        print("== Pointer")
        typealias P = PointerTuning
        let normal = P.system { _ in nil }
        check("system default speed", normal == P.Values(linear: false, speed: 45056), "\(normal)")
        let custom = P.system { ["com.apple.mouse.scaling": NSNumber(value: 2), "com.apple.mouse.linear": NSNumber(value: true)][$0] }
        check("system settings read", custom == P.Values(linear: true, speed: 131072), "\(custom)")

        func wanted(_ on: Bool = true, off: Bool = false, own: Bool = false, speed: Double = 1, system: P.Values) -> P.Values? {
            P.wanted(enabled: on, accelerationOff: off, speedOverride: own, speed: speed, system: system)
        }
        check("nothing to change by default", wanted(system: normal) == nil)
        check("nothing to change when mouse features are off", wanted(false, off: true, own: true, system: normal) == nil)
        check("acceleration off keeps the system speed", wanted(off: true, system: normal) == P.Values(linear: true, speed: 45056))
        check("own speed keeps the system acceleration", wanted(own: true, speed: 2, system: normal) == P.Values(linear: false, speed: 131072))
        check("own speed keeps acceleration off in System Settings", wanted(own: true, system: custom)?.linear == true)
        check("own speed is limited", wanted(own: true, speed: 9, system: normal)?.speed == 3 * 65536)

        guard !ci else { return }
        // On the real mouse: set, read back, and make sure no other pointing device changed.
        guard let client = P.makeClient(), let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else {
            check("HID services readable", false)
            return
        }
        func vendor(_ s: IOHIDServiceClient) -> Int { (IOHIDServiceClientCopyProperty(s, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0 }
        let mice = Set(MouseManager.shared.thirdPartyMice.map(\.vendorID))
        let pointers = services.filter { IOHIDServiceClientConformsTo($0, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0 }
        guard let mouse = pointers.first(where: { mice.contains(vendor($0)) }) else { print("  no mouse connected, live check skipped"); return }
        let others = pointers.filter { !mice.contains(vendor($0)) }
        func state(_ s: IOHIDServiceClient) -> String {
            [P.linearKey, P.speedKey, "HIDTrackpadAcceleration", "HIDPointerAccelerationType"]
                .map { k in IOHIDServiceClientCopyProperty(s, k as CFString).map { "\($0)" } ?? "nil" }.joined(separator: ",")
        }
        let before = P.read(mouse), othersBefore = others.map(state)
        let target = P.Values(linear: !before.linear, speed: 98304)
        check("mouse takes acceleration and speed", P.apply(target, to: mouse) && P.read(mouse) == target, "\(P.read(mouse))")
        check("trackpad and other devices unchanged", others.map(state) == othersBefore, "\(others.count) checked")
        check("mouse gets its old values back", P.apply(before, to: mouse) && P.read(mouse) == before, "\(P.read(mouse))")
    }
}
