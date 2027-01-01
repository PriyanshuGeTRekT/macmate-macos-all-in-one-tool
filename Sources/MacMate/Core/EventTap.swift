import AppKit
import CoreGraphics

/// One shared, session-level event tap for every feature that needs to see or change input
/// (mouse fixes, window switcher, ⌘Q guard, Finder cut/paste, keyboard lock).
/// It runs on its own thread so a busy UI can never make typing or scrolling lag.
///
/// Every kind of input has its own tap, and macOS only wakes MacMate for the kinds a feature needs right now.
/// With the default settings no key press reaches MacMate at all.
final class EventTapHub {
    static let shared = EventTapHub()
    /// Stamped on events MacMate posts itself so the tap lets them straight through.
    static let magic: Int64 = 0x4D41_434D
    /// Raw CGEventType of NX_SYSDEFINED events (media keys, brightness keys). Subtype 8 carries the key in data1.
    static let systemDefinedType: UInt32 = 14

    enum Input: CaseIterable {
        case keys, scroll, buttons, mediaKeys

        fileprivate var types: [UInt32] {
            switch self {
            case .keys: return [CGEventType.keyDown, .keyUp, .flagsChanged].map(\.rawValue)
            case .scroll: return [CGEventType.scrollWheel.rawValue]
            case .buttons: return [CGEventType.otherMouseDown, .otherMouseUp].map(\.rawValue)
            case .mediaKeys: return [EventTapHub.systemDefinedType]
            }
        }
    }

    /// A handler returns true to swallow the event. Handlers run on the tap thread.
    typealias Handler = (CGEventType, CGEvent) -> Bool

    private var handlers: [(needs: () -> Set<Input>, handle: Handler)] = []
    private var taps: [Input: CFMachPort] = [:]
    private var thread: Thread?
    private var settingsObserver: NSObjectProtocol?
    private let wanted = Atomic<Set<Input>>([])
    private(set) var isRunning = false

    /// `needs` tells which input the feature has to see with its current settings. It is asked again whenever
    /// a setting changes; call `update()` when the answer depends on something else.
    func add(needs: @escaping () -> Set<Input>, _ handler: @escaping Handler) { handlers.append((needs, handler)) }

    /// What the features need right now, all together.
    var needed: Set<Input> { handlers.reduce(into: []) { $0.formUnion($1.needs()) } }

    /// Starts the tap if Accessibility access has been granted. Safe to call repeatedly.
    @discardableResult
    func startIfPossible() -> Bool {
        if isRunning { return true }
        guard Permissions.accessibility else { return false }
        var ports: [Input: CFMachPort] = [:]
        for input in Input.allCases {
            let mask = input.types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
            guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                               eventsOfInterest: mask, callback: eventTapCallback, userInfo: nil) else {
                ports.values.forEach { CFMachPortInvalidate($0) }
                return false
            }
            CGEvent.tapEnable(tap: port, enable: false)
            ports[input] = port
        }
        taps = ports
        isRunning = true
        let t = Thread {
            for port in ports.values {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0), .commonModes)
            }
            CFRunLoopRun()
        }
        t.name = "MacMate event tap"
        t.qualityOfService = .userInteractive
        t.start()
        thread = t
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.update()
        }
        update()
        return true
    }

    /// Switches the taps on or off to match what the features need. Main thread only.
    func update() {
        guard isRunning else { return }
        let now = needed
        wanted.set(now)
        for (input, port) in taps where CGEvent.tapIsEnabled(tap: port) != now.contains(input) {
            CGEvent.tapEnable(tap: port, enable: now.contains(input))
        }
    }

    /// macOS switches a tap off when it was slow to answer. Only those still in use come back.
    fileprivate func reenable() {
        let now = wanted.get()
        for (input, port) in taps where now.contains(input) { CGEvent.tapEnable(tap: port, enable: true) }
    }

    /// The tap thread has no autorelease pool of its own, so without this one temporary objects would pile up
    /// for as long as the app runs.
    func process(_ type: CGEventType, _ event: CGEvent) -> Bool { autoreleasepool { dispatch(type, event) } }

    /// Exposed so the self-test can push synthetic events through the same path.
    func dispatch(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == EventTapHub.magic { return false }
        for h in handlers where h.handle(type, event) { return true }
        return false
    }
}

private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        EventTapHub.shared.reenable()
        return Unmanaged.passUnretained(event)
    }
    return EventTapHub.shared.process(type, event) ? nil : Unmanaged.passUnretained(event)
}
