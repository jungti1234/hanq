import AppKit
import Sparkle

// Sparkle exposes completion through an optional Objective-C delegate method.
// The observer is linked into this fixture only.
extension AppUpdater {
    @objc(updater:didFinishUpdateCycleForUpdateCheck:error:)
    func trialFinished(_ updater: SPUUpdater, check: SPUUpdateCheck, error: NSError?) {
        NotificationCenter.default.post(name: .init("HanQTrialFinished"), object: error)
    }
}

final class ReminderTrial: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let updates = AppUpdater()
    let icon = StatusItemController()
    let mode = CommandLine.arguments.dropFirst().first ?? "scheduled"
    var cycleEnded = false
    let menu = NSMenu()
    var returnedVersion: String?
    var noticed = false
    var broughtForward = false
    var finished = false
    var original: NSRunningApplication?
    var timer: Timer?
    var start: TimeInterval = 0
    var observations: [String: Any] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        original = NSWorkspace.shared.frontmostApplication
        guard let original, original.processIdentifier != getpid() else {
            exit(75)
        }
        start = ProcessInfo.processInfo.systemUptime
        menu.delegate = self
        menu.autoenablesItems = false
        menu.addItem(updates.checkItem)
        icon.trace = { _ in }
        icon.start(menu: menu)
        updates.onAvailableVersionChange = { [weak self] version in
            guard let self else { return }
            self.returnedVersion = version
            self.icon.setAvailableVersion(version)
            if version != nil {
                self.noticed = true
                self.observations["foregroundPreserved"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == original.processIdentifier
                self.observations["updateWindowVisibleBeforeClick"] = NSApp.windows.contains { $0.isVisible && $0.canBecomeKey }
                self.observations["title"] = self.updates.checkItem.title
                self.observations["menuDot"] = self.updates.checkItem.image != nil
                self.observations["buttonLabel"] = self.icon.item?.button?.accessibilityLabel()
                self.observations["buttonHasDot"] = self.icon.item?.button?.subviews.contains { String(describing: type(of: $0)).contains("UpdateBadge") } == true
            } else if self.broughtForward { self.finished = true }
        }
        let config = Bundle(url: Bundle.main.resourceURL!.appendingPathComponent("Config.bundle"))!
        updates.start(bundle: config, policyFetch: { _, _, complete in DispatchQueue.main.async { complete(nil) }; return nil })
        NotificationCenter.default.addObserver(self, selector: #selector(cycleCompleted(_:)),
                                               name: .init("HanQTrialFinished"), object: nil)
        observations["mode"] = mode
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if self.mode == "manual" {
                guard self.readyForTestWindow(original) else { self.end(75); return }
                self.broughtForward = true
                self.menu.performActionForItem(at: 0)
            } else {
                self.updates.checkInBackgroundForTest()
            }
        }
        timer = .scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.advance() }
    }

    private func readyForTestWindow(_ app: NSRunningApplication) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return false }
        // All actions below are directed at this fixture's own AppKit controls.
        // Defer if someone is actively using the permission panel.
        if app.bundleIdentifier == "com.apple.systempreferences" {
            return [CGEventType.keyDown, .leftMouseDown, .rightMouseDown].allSatisfy {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) >= 5
            }
        }
        return true
    }

    @objc func cycleCompleted(_ notice: Notification) {
        cycleEnded = true
        if let error = notice.object as? NSError { observations["cycleError"] = error.code }
    }

    private func checkStatusImage() -> Bool {
        guard let button = icon.item?.button, button.image?.isTemplate == true,
              let badge = button.subviews.first(where: { String(describing: type(of: $0)).contains("UpdateBadge") }) else { return false }
        button.layoutSubtreeIfNeeded()
        let bounds = button.bounds
        let frame = badge.frame
        let right = bounds.maxX - frame.maxX
        let top = button.isFlipped ? frame.minY - bounds.minY : bounds.maxY - frame.maxY
        observations["badgeGeometry"] = [frame.width, frame.height, right, top]
        return abs(frame.width - 5) < 0.1 && abs(frame.height - 5) < 0.1 && abs(right - 2) < 0.1 && abs(top - 1) < 0.1
    }

    func menuWillOpen(_ opened: NSMenu) {
        guard mode == "scheduled-menu", opened === menu else { return }
        let item = updates.checkItem
        let visible = menu.item(at: 0) === item && item.image != nil && item.title == "0.8.7 업데이트 가능…"
        observations["actualMenuItemOnOpen"] = visible
        // This trial ends at menu presentation. The scheduled trial exercises
        // the same item's action and Sparkle's dismissal in a separate launch.
        end(visible ? 0 : 7)
    }

    func end(_ status: Int32) {
        timer?.invalidate()
        let output = try! JSONSerialization.data(withJSONObject: observations, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: output, as: UTF8.self))
        fflush(stdout)
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
            _ = original?.activate(options: [])
        }
        updates.stop()
        icon.stop()
        exit(status)
    }
    func advance() {
        if ProcessInfo.processInfo.systemUptime - start > 20 {
            observations["timeout"] = true
            end(1)
        }
        if mode == "scheduled-empty", cycleEnded {
            let clean = !noticed && updates.checkItem.title == "업데이트 확인…" && updates.checkItem.image == nil &&
                !NSApp.windows.contains { $0.isVisible && $0.canBecomeKey } &&
                observations["cycleError"] as? Int == Int(SUError.noUpdateError.rawValue)
            observations["emptyResultClean"] = clean
            end(clean ? 0 : 4)
            return
        }
        if mode == "manual", cycleEnded {
            let clean = !noticed && observations["sparkleWindow"] != nil &&
                updates.checkItem.title == "업데이트 확인…" && updates.checkItem.image == nil
            observations["manualResultClean"] = clean
            end(clean ? 0 : 5)
            return
        }
        if noticed, !broughtForward {
            let title = "0.8.7 업데이트 가능…"
            guard returnedVersion == "0.8.7", updates.checkItem.title == title, updates.checkItem.isEnabled,
                  updates.checkItem.image != nil, observations["buttonHasDot"] as? Bool == true,
                  observations["updateWindowVisibleBeforeClick"] as? Bool == false,
                  observations["foregroundPreserved"] as? Bool == true else { end(2); return }
            guard let original, readyForTestWindow(original) else { end(75); return }
            guard checkStatusImage() else { end(6); return }
            if mode == "scheduled-menu", let button = icon.item?.button {
                timer?.invalidate()
                _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
                end(7)
                return
            }
            broughtForward = true
            menu.performActionForItem(at: 0)
        } else if finished {
            observations["labelAfterFinish"] = updates.checkItem.title
            let clear = updates.checkItem.title == "업데이트 확인…" && updates.checkItem.image == nil &&
                icon.item?.button?.accessibilityLabel() == "한Q"
            observations["cleared"] = clear
            end(clear ? 0 : 3)
        } else if broughtForward, observations["sparkleWindow"] == nil,
                  let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey && $0.styleMask.contains(.titled) }) {
            func buttons(_ view: NSView) -> [NSButton] {
                (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
            }
            let available = buttons(window.contentView!)
            if mode == "manual", !available.contains(where: {
                $0.title.localizedCaseInsensitiveContains("later") || $0.title.contains("나중에")
            }) { return }
            observations["sparkleWindow"] = String(describing: type(of: window))
            observations["buttonTitles"] = available.map(\.title)
            // Dismiss through Sparkle's later button. The trial has no update payload.
            guard let later = available.first(where: { $0.title.localizedCaseInsensitiveContains("later") || $0.title.contains("나중에") }) else {
                window.performClose(nil)
                return
            }
            later.performClick(nil)
        }
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let trial = ReminderTrial()
app.delegate = trial
app.run()
