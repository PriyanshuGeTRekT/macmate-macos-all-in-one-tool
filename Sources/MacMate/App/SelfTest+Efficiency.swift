import AppKit

/// MacMate should cost next to nothing in the background. These checks keep it from slipping back.
extension SelfTest {
    /// Memory MacMate itself is charged for, in MB (the figure Activity Monitor shows).
    static func footprint() -> Double {
        var ri = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &ri) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Double(ri.ri_phys_footprint) / 1_048_576 : 0
    }

    static func efficiencyTests() {
        print("== Efficiency")
        let suite = "com.macmate.selftest.efficiency"
        guard let d = UserDefaults(suiteName: suite) else { return check("settings for the test", false) }
        defer { d.removePersistentDomain(forName: suite) }
        func input(wheel: Bool, _ values: [String: Any]) -> Set<EventTapHub.Input> {
            d.removePersistentDomain(forName: suite)
            let plain = MouseAction.passThrough.rawValue
            let off: [String: Any] = [Keys.mouseEnabled: true, Keys.mouseReverse: false, Keys.mouseReverseH: false, Keys.mouseSmooth: false,
                                      Keys.mouseScrollSpeed: 1.0, Keys.mouseButton2: plain, Keys.mouseButton3: plain, Keys.mouseButton4: plain]
            for (k, v) in off.merging(values, uniquingKeysWith: { $1 }) { d.set(v, forKey: k) }
            return MouseManager.neededInput(wheelConnected: wheel, d)
        }
        check("nothing switched on: no input is watched", input(wheel: true, [:]).isEmpty)
        check("trackpad only: scrolling is not watched", input(wheel: false, [Keys.mouseReverse: true, Keys.mouseSmooth: true]).isEmpty)
        check("wheel mouse: scrolling is watched", input(wheel: true, [Keys.mouseReverse: true]) == [.scroll])
        check("scroll speed needs scrolling", input(wheel: true, [Keys.mouseScrollSpeed: 2.0]) == [.scroll])
        check("side button needs buttons only", input(wheel: false, [Keys.mouseButton3: MouseAction.back.rawValue]) == [.buttons])
        check("mouse section off: nothing is watched",
              input(wheel: true, [Keys.mouseEnabled: false, Keys.mouseReverse: true, Keys.mouseButton3: MouseAction.back.rawValue]).isEmpty)

        let hub = EventTapHub()
        var on = false
        hub.add(needs: { on ? [.keys] : [] }) { _, _ in false }
        hub.add(needs: { [.buttons] }) { _, _ in false }
        check("keys are watched only while a feature needs them", hub.needed == [.buttons])
        on = true
        check("needs of all features are combined", hub.needed == [.keys, .buttons])

        // Like the real tap: a plain thread that never ends its autorelease pool.
        let busy = EventTapHub()
        busy.add(needs: { [] }) { type, event in
            MouseManager.shared.handle(type, event) || DisplayControl.brightnessKey(in: event) != nil
        }
        func growth(_ work: @escaping (CGEvent) -> Void) -> Double {
            let done = DispatchSemaphore(value: 0)
            var grown = 0.0
            Thread {
                guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 12, wheel2: 0, wheel3: 0) else { done.signal(); return }
                work(e)
                let before = footprint()
                for _ in 0..<20_000 { work(e) }
                grown = footprint() - before
                done.signal()
            }.start()
            done.wait()
            return grown
        }
        let pooled = growth { _ = busy.process(.scrollWheel, $0) }
        let bare = growth { _ = busy.dispatch(.scrollWheel, $0) }
        check("input thread keeps no memory", pooled < 1, String(format: "%.1f MB after 20,000 events, %.1f MB without the pool", pooled, bare))

        check("clipboard: not read while off or with the screens asleep",
              ClipboardHistory.interval(enabled: false, screensAsleep: false, idle: 0) == nil
                  && ClipboardHistory.interval(enabled: true, screensAsleep: true, idle: 0) == nil)
        check("clipboard: slower while nobody is there",
              ClipboardHistory.interval(enabled: true, screensAsleep: false, idle: 300) ?? 0
                  > ClipboardHistory.interval(enabled: true, screensAsleep: false, idle: 1) ?? 9)
        check("power smoothing follows time, not the number of samples",
              abs(EnergyMonitor.weight(seconds: 2) - 0.45) < 0.001 && EnergyMonitor.weight(seconds: 30) > 0.99)
        check("battery: fast only while it is on screen",
              BatteryService.interval(panelOpen: true, wattsInMenuBar: false) == 5 && BatteryService.interval(panelOpen: false, wattsInMenuBar: false) >= 60)
        check("system monitor: fast only while it is on screen",
              SystemMonitor.interval(panelOpen: true, inMenuBar: false) < 2 && SystemMonitor.interval(panelOpen: false, inMenuBar: true) == 5
                  && SystemMonitor.interval(panelOpen: false, inMenuBar: false) >= 30)
    }
}
