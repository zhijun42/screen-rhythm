import Cocoa
import Carbon.HIToolbox

struct DailyReminder: Codable {
    static let window = (16 * 3600)..<(16 * 3600 + 30 * 60)

    let day: Int
    let scheduledSecond: Int
    var confirmed = false

    func isDue(at second: Int) -> Bool {
        !confirmed && Self.window.contains(second) && second >= scheduledSecond
    }
}

final class ProgressEditor: NSTextView {
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }
}

final class ConfirmationButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
}

final class ReminderWindow: NSWindow {
    let progressField = NSTextField()
    let progressEditor = ProgressEditor()
    let confirmationButton = ConfirmationButton(title: "确认", target: nil, action: nil)

    override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate {
    private let preview = CommandLine.arguments.contains("--preview")
    private let preferences = UserDefaults(suiteName: "com.zhijun.todo_check_in") ?? .standard
    private let reminderKey = "dailyReminder"
    private var reminder: DailyReminder?
    private var windows: [ReminderWindow] = []
    private var previousApp: NSRunningApplication?
    private var screensAsleep = false
    private var scheduledPrompt = false
    private var hotKeyRef: EventHotKeyRef?
    private var progress = ""

    private var canConfirm: Bool { !progress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard self?.windows.isEmpty == false, event.modifierFlags.contains(.command),
                  let key = event.charactersIgnoringModifiers?.lowercased(), ["h", "m", "q", "w"].contains(key)
            else { return event }
            return nil
        }

        if preview {
            showPrompt()
            return
        }

        registerHotKey()
        if let data = preferences.data(forKey: reminderKey) {
            reminder = try? JSONDecoder().decode(DailyReminder.self, from: data)
        }

        let notifications = NSWorkspace.shared.notificationCenter
        notifications.addObserver(self, selector: #selector(screensDidSleep),
                                  name: NSWorkspace.screensDidSleepNotification, object: nil)
        notifications.addObserver(self, selector: #selector(screensDidWake),
                                  name: NSWorkspace.screensDidWakeNotification, object: nil)

        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkSchedule() }
        RunLoop.main.add(timer, forMode: .common)
        checkSchedule()
    }

    private func registerHotKey() {
        let target = GetEventDispatcherTarget()
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handlerResult = InstallEventHandler(target, { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { delegate.showPrompt() }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), nil)
        let hotKeyID = EventHotKeyID(signature: OSType(0x544F444F), id: 1)
        let result = handlerResult == noErr
            ? RegisterEventHotKey(UInt32(kVK_ANSI_Backslash), UInt32(cmdKey), hotKeyID, target, 0, &hotKeyRef)
            : handlerResult
        if result != noErr { fputs("Todo Check-in: 无法注册 ⌘\\（\(result)）\n", stderr) }
    }

    private func checkSchedule(at now: Date = .now) {
        guard !screensAsleep, windows.isEmpty else { return }
        let parts = Calendar.autoupdatingCurrent.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: now
        )
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute, let second = parts.second else { return }
        let dayID = year * 10_000 + month * 100 + day
        if reminder?.day != dayID {
            reminder = DailyReminder(day: dayID, scheduledSecond: .random(in: DailyReminder.window))
            saveReminder()
        }

        if reminder?.isDue(at: hour * 3600 + minute * 60 + second) == true {
            showPrompt(scheduled: true)
        }
    }

    @objc private func screensDidSleep() { screensAsleep = true }

    @objc private func screensDidWake() {
        screensAsleep = false
        checkSchedule()
    }

    private func saveReminder() {
        if let reminder, let data = try? JSONEncoder().encode(reminder) {
            preferences.set(data, forKey: reminderKey)
        }
    }

    private func showPrompt(scheduled: Bool = false) {
        guard windows.isEmpty else { return }
        scheduledPrompt = scheduled
        previousApp = NSWorkspace.shared.frontmostApplication
        showOnCurrentScreens()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if !windows.isEmpty { showOnCurrentScreens() }
    }

    private func showOnCurrentScreens() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        windows.forEach { $0.close() }
        windows = screens.map(makeWindow)
        windows.forEach { $0.orderFrontRegardless() }
        windows.first?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(for screen: NSScreen) -> ReminderWindow {
        let window = ReminderWindow(contentRect: screen.frame, styleMask: .borderless,
                                    backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrame(screen.frame, display: false)
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.backgroundColor = NSColor(calibratedRed: 0.11, green: 0.08, blue: 0.06, alpha: 1)
        window.hasShadow = false
        window.delegate = self

        let title = NSTextField(wrappingLabelWithString: "今天的 Todo 进度怎么样了？")
        title.font = .systemFont(ofSize: 40, weight: .medium)
        title.textColor = NSColor(calibratedRed: 0.98, green: 0.94, blue: 0.86, alpha: 1)
        title.alignment = .center

        let field = window.progressField
        field.stringValue = progress
        field.placeholderString = "我今天完成了健身的任务"
        field.setAccessibilityLabel("今天的 Todo 进度")
        field.bezelStyle = .roundedBezel
        field.cell?.usesSingleLineMode = false
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 2
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 320).isActive = true
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let button = window.confirmationButton
        button.target = self
        button.action = #selector(confirm)
        button.isEnabled = canConfirm
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let stack = NSStackView(views: [title, field, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -64),
        ])
        window.contentView = content
        window.initialFirstResponder = field
        return window
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        guard let window = sender as? ReminderWindow, client as? NSTextField === window.progressField else { return nil }
        window.progressEditor.isFieldEditor = true
        return window.progressEditor
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        progress = field.stringValue
        for window in windows {
            if window.progressField !== field { window.progressField.stringValue = progress }
            window.confirmationButton.isEnabled = canConfirm
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if command == #selector(NSResponder.insertNewline(_:)) {
            textView.insertText("\n", replacementRange: textView.selectedRange())
            return true
        }
        return command == #selector(NSResponder.cancelOperation(_:))
    }

    @objc private func confirm() {
        guard canConfirm else { return }
        if scheduledPrompt {
            reminder?.confirmed = true
            saveReminder()
        }
        windows.forEach { $0.close() }
        windows.removeAll()
        progress = ""
        NSApp.deactivate()
        previousApp?.activate()
        previousApp = nil
        if preview { NSApp.terminate(nil) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
