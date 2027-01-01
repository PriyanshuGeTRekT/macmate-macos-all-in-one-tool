import AppKit
import Carbon.HIToolbox
import Combine
import IOKit
import IOKit.hid
import IOKit.hidsystem

enum MouseAction: String, CaseIterable, Identifiable {
    case passThrough, back, forward, missionControl, appWindows, showDesktop
    case spaceLeft, spaceRight, copy, paste, closeTab, playPause

    var id: String { rawValue }

    var title: String {
        switch self {
        case .passThrough: return "Default (do nothing special)"
        case .back: return "Back"
        case .forward: return "Forward"
        case .missionControl: return "Mission Control"
        case .appWindows: return "App windows"
        case .showDesktop: return "Show desktop"
        case .spaceLeft: return "Space to the left"
        case .spaceRight: return "Space to the right"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .closeTab: return "Close tab / window"
        case .playPause: return "Play / pause"
        }
    }

    func perform() {
        switch self {
        case .passThrough: break
        case .back: postKey(kVK_ANSI_LeftBracket, flags: .maskCommand)
        case .forward: postKey(kVK_ANSI_RightBracket, flags: .maskCommand)
        case .missionControl: MouseAction.missionControl(arg: nil)
        case .appWindows: MouseAction.missionControl(arg: "2")
        case .showDesktop: MouseAction.missionControl(arg: "1")
        case .spaceLeft: postKey(kVK_LeftArrow, flags: .maskControl)
        case .spaceRight: postKey(kVK_RightArrow, flags: .maskControl)
        case .copy: postKey(kVK_ANSI_C, flags: .maskCommand)
        case .paste: postKey(kVK_ANSI_V, flags: .maskCommand)
        case .closeTab: postKey(kVK_ANSI_W, flags: .maskCommand)
        case .playPause: MediaKey.post(16) // NX_KEYTYPE_PLAY
        }
    }

    private static func missionControl(arg: String?) {
        let binary = "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control"
        guard FileManager.default.isExecutableFile(atPath: binary) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = arg.map { [$0] } ?? []
        try? p.run()
    }
}

enum MediaKey {
    /// Posts a system-defined media key (play/pause, next, …).
    static func post(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (key << 16) | ((down ? 0xA : 0xB) << 8)
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            e?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

struct PointingDevice: Identifiable, Equatable {
    let id: String
    var name: String
    var vendorID: Int
    var productID: Int
    var transport: String
    var isThirdPartyMouse: Bool
    /// Trackpads and the Magic Mouse scroll in pixels and are never changed; anything else may have a real wheel.
    var mayHaveWheel = false
    var battery: Int?
}

/// Fixes for ordinary (non-Apple) mice: natural scrolling only for the trackpad, smooth wheel
/// scrolling, side-button actions and pointer speed. Trackpads and the Magic Mouse are left alone.
final class MouseManager: ObservableObject {
    static let shared = MouseManager()

    @Published private(set) var devices: [PointingDevice] = []

    private let scroller = SmoothScroller()
    /// Kept because the services in `pointerServices` need it.
    private var hidClient: IOHIDEventSystemClient?
    private var pollTimer: Timer?
    private var notifyPort: IONotificationPortRef?
    private var deviceIterators: [io_iterator_t] = [0, 0]
    private var pendingRefresh: [DispatchWorkItem] = []
    private var observers: [NSObjectProtocol] = []
    private var panelSub: AnyCancellable?
    private var panelIsOpen = false
    private var settingsInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == MouseManager.settingsID
    private let wheelConnected = Atomic(false)
    private var pointerServices: [String: [IOHIDServiceClient]] = [:]
    /// Names of connected mice that did not accept the pointer settings, or did not go back to the system ones.
    @Published private(set) var pointerRefused: [String] = []

    var thirdPartyMice: [PointingDevice] { devices.filter(\.isThirdPartyMouse) }

    func start() {
        EventTapHub.shared.add(needs: { [weak self] in
            guard let self else { return [] }
            return MouseManager.neededInput(wheelConnected: self.wheelConnected.get())
        }) { [weak self] type, event in self?.handle(type, event) ?? false }
        watchDevices()
        panelSub = AppState.shared.$panelOpen.removeDuplicates().dropFirst().sink { [weak self] open in
            DispatchQueue.main.async {
                self?.panelIsOpen = open
                self?.refreshDevices()
            }
        }
        refreshDevices()
    }

    static func neededInput(wheelConnected: Bool, _ d: UserDefaults = .standard) -> Set<EventTapHub.Input> {
        guard d.bool(forKey: Keys.mouseEnabled) else { return [] }
        var needed: Set<EventTapHub.Input> = []
        if wheelConnected, d.bool(forKey: Keys.mouseReverse) || d.bool(forKey: Keys.mouseReverseH) || d.bool(forKey: Keys.mouseSmooth)
            || abs(d.double(forKey: Keys.mouseScrollSpeed) - 1) > 0.01 { needed.insert(.scroll) }
        let actions = [Keys.mouseButton2, Keys.mouseButton3, Keys.mouseButton4].compactMap { MouseAction(rawValue: d.string(forKey: $0) ?? "") }
        if actions.contains(where: { $0 != .passThrough }) { needed.insert(.buttons) }
        return needed
    }

    /// Devices are read again when one comes or goes, after waking, and when System Settings is left,
    /// because those are the moments a mouse loses the values it was given.
    private func watchDevices() {
        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            notifyPort = port
            CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
            let changed: IOServiceMatchingCallback = { _, iterator in
                if KeyRemapper.drain(iterator) > 0 { MouseManager.shared.refreshSoon() }
            }
            for (i, kind) in [kIOFirstMatchNotification, kIOTerminatedNotification].enumerated() {
                if IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOHIDEventService"), changed, nil,
                                                    &deviceIterators[i]) == KERN_SUCCESS { KeyRemapper.drain(deviceIterators[i]) }
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshSoon() })
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == MouseManager.settingsID else { return }
                self?.settingsInFront = name == NSWorkspace.didActivateApplicationNotification
                self?.refreshSoon()
            })
        }
    }

    private static let settingsID = "com.apple.systempreferences"

    /// The HID event system catches up a moment after the registry does, and a mouse can need longer after waking.
    private func refreshSoon() {
        pendingRefresh.forEach { $0.cancel() }
        pendingRefresh = [0.7, 2.5].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.refreshDevices() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    /// Every few seconds only while someone can change or watch the settings. Otherwise a rare check,
    /// and only while mice carry values from MacMate.
    private func schedulePoll() {
        let interval: TimeInterval? = panelIsOpen || settingsInFront ? 4 : UserDefaults.standard.bool(forKey: Keys.mousePointerOwned) ? 120 : nil
        guard interval != pollTimer?.timeInterval else { return }
        pollTimer?.invalidate()
        pollTimer = interval.map { seconds in
            let t = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in self?.refreshDevices() }
            t.tolerance = seconds / 4
            RunLoop.main.add(t, forMode: .common)
            return t
        }
    }

    /// Shows fixed sample devices (used only when rendering documentation screenshots).
    func loadDemo(_ sample: [PointingDevice]) {
        pollTimer?.invalidate()
        pollTimer = nil
        devices = sample
    }

    // MARK: Event handling (tap thread)

    func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        let d = UserDefaults.standard
        guard d.bool(forKey: Keys.mouseEnabled) else { return false }
        switch type {
        case .scrollWheel:
            return handleScroll(e, d)
        case .otherMouseDown, .otherMouseUp:
            let button = e.getIntegerValueField(.mouseEventButtonNumber)
            let key: String
            switch button {
            case 2: key = Keys.mouseButton2
            case 3: key = Keys.mouseButton3
            case 4: key = Keys.mouseButton4
            default: return false
            }
            guard let action = MouseAction(rawValue: d.string(forKey: key) ?? ""), action != .passThrough else { return false }
            if type == .otherMouseDown { DispatchQueue.main.async { action.perform() } }
            return true
        default:
            return false
        }
    }

    private func handleScroll(_ e: CGEvent, _ d: UserDefaults) -> Bool {
        // Continuous events come from trackpads and the Magic Mouse; a wheel mouse sends line steps.
        guard e.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return false }
        let reverseV = d.bool(forKey: Keys.mouseReverse), reverseH = d.bool(forKey: Keys.mouseReverseH)
        let smooth = d.bool(forKey: Keys.mouseSmooth)
        let speed = max(0.2, min(5, d.double(forKey: Keys.mouseScrollSpeed)))
        guard reverseV || reverseH || smooth || abs(speed - 1) > 0.01 else { return false }

        let lineY = e.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let lineX = e.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let fixedY = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let fixedX = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let pointY = e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let pointX = e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let sy: Double = reverseV ? -1 : 1, sx: Double = reverseH ? -1 : 1

        if smooth {
            // One wheel notch = one step; the system's own acceleration makes fast spins report more lines.
            let step = 56.0 * speed
            let notchY: Double = lineY != 0 ? Double(lineY) : (fixedY > 0 ? 1 : fixedY < 0 ? -1 : 0)
            let notchX: Double = lineX != 0 ? Double(lineX) : (fixedX > 0 ? 1 : fixedX < 0 ? -1 : 0)
            var dy = sy * notchY * step
            var dx = sx * notchX * step
            var flags = e.flags
            if flags.contains(.maskShift), dx == 0 {
                // Shift + wheel scrolls sideways; do it ourselves because we replace the event.
                dx = dy
                dy = 0
                flags.remove(.maskShift)
            }
            scroller.add(dx: dx, dy: dy, flags: flags)
            return true
        }

        func scaled(_ v: Int64, _ sign: Double) -> Int64 {
            guard v != 0 else { return 0 }
            let r = (Double(v) * sign * speed).rounded()
            return r == 0 ? Int64(sign * (v > 0 ? 1 : -1)) : Int64(r)
        }
        // Order matters: writing the line delta resets the derived fields.
        e.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: scaled(lineY, sy))
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixedY * sy * speed)
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: scaled(pointY, sy))
        e.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: scaled(lineX, sx))
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixedX * sx * speed)
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: scaled(pointX, sx))
        return false
    }

    // MARK: Devices

    func refreshDevices() {
        // A client keeps the device list it started with, so a mouse that was reconnected needs a new one.
        guard let client = PointerTuning.makeClient(), let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return }
        defer { hidClient = client }
        var found: [String: PointingDevice] = [:]
        var handles: [String: [IOHIDServiceClient]] = [:]
        for s in services {
            let isMouse = IOHIDServiceClientConformsTo(s, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0
            let isPointer = IOHIDServiceClientConformsTo(s, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Pointer)) != 0
            guard isMouse || isPointer else { continue }
            func prop(_ k: String) -> Any? { IOHIDServiceClientCopyProperty(s, k as CFString) }
            let name = (prop(kIOHIDProductKey) as? String) ?? "Pointing device"
            let vendor = (prop(kIOHIDVendorIDKey) as? NSNumber)?.intValue ?? 0
            let product = (prop(kIOHIDProductIDKey) as? NSNumber)?.intValue ?? 0
            let transport = (prop(kIOHIDTransportKey) as? String) ?? ""
            let builtIn = (prop(kIOHIDBuiltInKey) as? NSNumber)?.boolValue ?? false
            let lower = name.lowercased()
            let apple = vendor == 0x05AC || vendor == 0x004C || lower.contains("apple internal")
            let trackpadLike = lower.contains("trackpad") || lower.contains("touchpad") || lower.contains("magic mouse")
            // Virtual pointers from screen-sharing and tablet drivers have no vendor at all.
            let third = !builtIn && !apple && !trackpadLike && vendor != 0
            let id = "\(vendor):\(product):\(name)"
            let battery = (prop("BatteryPercent") as? NSNumber)?.intValue
            if var existing = found[id] {
                existing.battery = existing.battery ?? battery
                found[id] = existing
            } else {
                found[id] = PointingDevice(id: id, name: name, vendorID: vendor, productID: product, transport: transport,
                                           isThirdPartyMouse: third, mayHaveWheel: !builtIn && !trackpadLike && !lower.contains("apple internal"),
                                           battery: battery)
            }
            if third { handles[id, default: []].append(s) }
        }
        let list = found.values.sorted { ($0.isThirdPartyMouse ? 0 : 1, $0.name) < ($1.isThirdPartyMouse ? 0 : 1, $1.name) }
        if list != devices { devices = list }
        let wheel = list.contains(where: \.mayHaveWheel)
        if wheel != wheelConnected.get() {
            wheelConnected.set(wheel)
            EventTapHub.shared.update()
        }
        applyPointerSettings(to: handles)
        if notifyPort != nil { schedulePoll() }
    }

    /// Applies the pointer settings right away, e.g. after a switch or slider changes.
    func pointerSettingsChanged() { refreshDevices() }

    /// Gives every mouse its System Settings values back. Call from applicationWillTerminate.
    func restoreOnQuit() {
        let system = PointerTuning.system()
        restorePointerSettings { PointerTuning.apply(system, to: $0) }
    }

    /// Returns the names of the mice that refused. MacMate keeps owning the values then, so the next refresh,
    /// or the next launch, tries again.
    @discardableResult
    func restorePointerSettings(_ restore: (IOHIDServiceClient) -> Bool) -> [String] {
        let d = UserDefaults.standard
        guard d.bool(forKey: Keys.mousePointerOwned) else { return [] }
        // A service without a speed has nothing to restore.
        let failed = PointerTuning.failures(in: pointerServices.mapValues { $0.filter(PointerTuning.hasSpeed) }, restore)
        if failed.isEmpty { d.set(false, forKey: Keys.mousePointerOwned) }
        return names(failed)
    }

    private func names(_ ids: [String]) -> [String] {
        ids.map { id in devices.first { $0.id == id }?.name ?? "Mouse" }.sorted()
    }

    /// Runs on every device refresh. It compares before it writes, so a mouse that was reconnected, or reset
    /// by sleep or System Settings, gets its values again, and a mouse that has them is left alone.
    private func applyPointerSettings(to handles: [String: [IOHIDServiceClient]]) {
        pointerServices = handles
        let d = UserDefaults.standard
        let system = PointerTuning.system()
        guard let wanted = PointerTuning.wanted(enabled: d.bool(forKey: Keys.mouseEnabled), accelerationOff: d.bool(forKey: Keys.mouseLinear),
                                                speedOverride: d.bool(forKey: Keys.mouseSpeedOverride), speed: d.double(forKey: Keys.mouseSpeed),
                                                system: system) else {
            // The flag survives a crash, so values left behind by one are still undone.
            let refused = restorePointerSettings { PointerTuning.apply(system, to: $0) }
            if refused != pointerRefused { pointerRefused = refused }
            return
        }
        if !d.bool(forKey: Keys.mousePointerOwned) { d.set(true, forKey: Keys.mousePointerOwned) }
        // A receiver can expose several pointer services; one that works is enough.
        let refused = names(handles.filter { !$0.value.map { PointerTuning.apply(wanted, to: $0) }.contains(true) }.map(\.key))
        if refused != pointerRefused { pointerRefused = refused }
    }
}

/// Turns chunky wheel notches into a short eased glide of pixel-precise scroll events.
final class SmoothScroller {
    private let queue = DispatchQueue(label: "macmate.scroll", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private var timer: DispatchSourceTimer?
    private var remainX = 0.0, remainY = 0.0
    private var carryX = 0.0, carryY = 0.0
    private var flags: CGEventFlags = []

    func add(dx: Double, dy: Double, flags: CGEventFlags) {
        queue.async {
            // Reversing direction mid-glide should stop the old motion immediately.
            if dy != 0, (dy > 0) != (self.remainY > 0) { self.remainY = 0; self.carryY = 0 }
            if dx != 0, (dx > 0) != (self.remainX > 0) { self.remainX = 0; self.carryX = 0 }
            self.remainX += dx
            self.remainY += dy
            self.flags = flags
            if self.timer == nil { self.startTimer() }
        }
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        let factor = 0.14
        let stepX = remainX * factor, stepY = remainY * factor
        remainX -= stepX
        remainY -= stepY
        carryX += stepX
        carryY += stepY
        if abs(remainX) < 0.4 { carryX += remainX; remainX = 0 }
        if abs(remainY) < 0.4 { carryY += remainY; remainY = 0 }
        let outX = Int32(carryX.rounded(.towardZero)), outY = Int32(carryY.rounded(.towardZero))
        carryX -= Double(outX)
        carryY -= Double(outY)
        if outX != 0 || outY != 0 { post(dx: outX, dy: outY) }
        if remainX == 0 && remainY == 0 {
            carryX = 0
            carryY = 0
            timer?.cancel()
            timer = nil
        }
    }

    private func post(dx: Int32, dy: Int32) {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: EventTapHub.magic)
        e.post(tap: .cgSessionEventTap)
    }
}
