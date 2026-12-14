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

struct CheckInHistory {
    struct Entry: Codable {
        let timestamp: Date
        let text: String
    }

    let directory = URL.applicationSupportDirectory
        .appendingPathComponent("Screen Rhythm", isDirectory: true)
        .appendingPathComponent("Todo Check-in", isDirectory: true)
        .appendingPathComponent("History", isDirectory: true)

    func save(_ text: String, at timestamp: Date = .now) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let entry = Entry(timestamp: timestamp, text: text)
        let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
        try encoder.encode(entry).write(to: file, options: .atomic)
    }

    func entries() throws -> [Entry] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try files.filter { $0.pathExtension == "json" }
            .map { try decoder.decode(Entry.self, from: Data(contentsOf: $0)) }
            .sorted { $0.timestamp > $1.timestamp }
    }
}

final class ProgressEditor: NSTextView {
    private let inputFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }

    func makeScrollView() -> NSScrollView {
        let inset = NSSize(width: 5, height: 10)
        let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: inputFont))
        let size = NSSize(width: 320, height: 2 * lineHeight + 2 * inset.height)
        let maximumHeight = CGFloat.greatestFiniteMagnitude

        isRichText = false
        font = inputFont
        textContainerInset = inset
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        frame.size = size
        minSize = NSSize(width: 0, height: size.height)
        maxSize = NSSize(width: size.width, height: maximumHeight)
        textContainer?.size = NSSize(width: size.width - 2 * inset.width, height: maximumHeight)
        textContainer?.widthTracksTextView = true
        textContainer?.heightTracksTextView = false
        setAccessibilityLabel("今天的 Todo 进度")

        let scrollView = NSScrollView(frame: NSRect(origin: .zero, size: size))
        scrollView.documentView = self
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 6
        scrollView.layer?.masksToBounds = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scrollView.widthAnchor.constraint(equalToConstant: size.width),
            scrollView.heightAnchor.constraint(equalToConstant: size.height),
        ])
        return scrollView
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let textContainer else { return }
        let origin = NSPoint(x: textContainerOrigin.x + textContainer.lineFragmentPadding,
                             y: textContainerOrigin.y)
        ("我今天完成了健身的任务" as NSString).draw(at: origin, withAttributes: [
            .font: inputFont,
            .foregroundColor: NSColor.placeholderTextColor,
        ])
    }
}

final class ConfirmationButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
}

final class ReminderWindow: NSWindow {
    let progressEditor = ProgressEditor()
    let confirmationButton = ConfirmationButton(title: "确认", target: nil, action: nil)

    override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private let preview = CommandLine.arguments.contains("--preview")
    private let history = CheckInHistory()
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

        let title = NSTextField(wrappingLabelWithString: "今天的 Todo 进度怎么样了？")
        title.font = .systemFont(ofSize: 40, weight: .medium)
        title.textColor = NSColor(calibratedRed: 0.98, green: 0.94, blue: 0.86, alpha: 1)
        title.alignment = .center

        let editor = window.progressEditor
        let input = editor.makeScrollView()
        editor.string = progress
        editor.delegate = self

        let button = window.confirmationButton
        button.target = self
        button.action = #selector(confirm(_:))
        button.isEnabled = canConfirm
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let historyButton = NSButton(title: "历史记录", target: self, action: #selector(showHistory(_:)))
        historyButton.bezelStyle = .rounded
        historyButton.controlSize = .large
        let actions = NSStackView(views: [button, historyButton])
        actions.spacing = 12

        let stack = NSStackView(views: [title, input, actions])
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
        window.initialFirstResponder = editor
        return window
    }

    func textDidChange(_ notification: Notification) {
        guard let editor = notification.object as? ProgressEditor else { return }
        progress = editor.string
        for window in windows {
            let otherEditor = window.progressEditor
            if otherEditor !== editor { otherEditor.string = progress }
            otherEditor.needsDisplay = true
            window.confirmationButton.isEnabled = canConfirm
        }
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
        !textView.hasMarkedText() && command == #selector(NSResponder.cancelOperation(_:))
    }

    @objc private func showHistory(_ sender: NSButton) {
        guard let window = sender.window else { return }
        let alert = NSAlert()
        alert.messageText = "Check-in 历史记录"
        alert.addButton(withTitle: "返回")
        do {
            let entries = try history.entries()
            if entries.isEmpty {
                alert.informativeText = "还没有记录。确认后，日期、时间和进度会显示在这里。"
            } else {
                let formatter = DateFormatter()
                formatter.dateStyle = .medium
                formatter.timeStyle = .medium
                let scrollView = NSTextView.scrollableTextView()
                scrollView.frame.size = NSSize(width: 460, height: 300)
                if let textView = scrollView.documentView as? NSTextView {
                    textView.isEditable = false
                    textView.font = .systemFont(ofSize: NSFont.systemFontSize)
                    textView.textContainerInset = NSSize(width: 10, height: 10)
                    textView.string = entries.map {
                        "\(formatter.string(from: $0.timestamp))\n\($0.text)"
                    }.joined(separator: "\n\n")
                }
                alert.accessoryView = scrollView
            }
        } catch {
            alert.alertStyle = .warning
            alert.informativeText = "读取本地记录失败。\(error.localizedDescription)"
        }
        alert.beginSheetModal(for: window)
    }

    @objc private func confirm(_ sender: NSButton) {
        guard canConfirm, let window = sender.window else { return }
        if !preview {
            do {
                try history.save(progress)
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "保存记录失败"
                alert.informativeText = "输入内容已保留，可以重试。\(error.localizedDescription)"
                alert.addButton(withTitle: "返回")
                alert.beginSheetModal(for: window)
                return
            }
        }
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
