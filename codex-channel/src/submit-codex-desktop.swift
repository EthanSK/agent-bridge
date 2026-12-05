// Dispatches one verified draft through the native Codex Send control.
// Agent Bridge supplies a scoped request on stdin and verifies the persisted turn separately.
import AppKit
import ApplicationServices
import Darwin

struct Submission: Decodable {
    let appPath: String
    let link: String
    let threadTitle: String?
    let prompt: String
    let model: String
    let effort: String
    let effortOrder: [String]
    let increaseReasoning: Key?
    let decreaseReasoning: Key?
    let expiresAt: TimeInterval
    let lockPath: String
    let resumeDraft: Bool?
}

struct Key: Decodable {
    let code: CGKeyCode
    let modifiers: UInt64
}

enum Stop: String, Error {
    case expired, input, foreground, busy, locked, permission, window, draft, voice, trust
    case modelPicker, modelChoice, effortChoice, modelReadback, send, launch, unsupported
}

var foregroundPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
}

func element(_ parent: AXUIElement, _ key: String) -> AXUIElement? {
    guard let value = attribute(parent, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

func text(_ item: AXUIElement, _ key: String) -> String {
    attribute(item, key) as? String ?? ""
}

func label(_ item: AXUIElement, _ name: String) -> Bool {
    text(item, "AXTitle") == name || text(item, "AXDescription") == name
}

func tree(_ root: AXUIElement) throws -> [AXUIElement] {
    var items = [root]
    var index = 0
    while index < items.count {
        items.append(contentsOf: attribute(items[index], "AXChildren") as? [AXUIElement] ?? [])
        if items.count > 12_000 { throw Stop.window }
        index += 1
    }
    return items
}

func codexApps() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
}

func inputIsIdle() -> Bool {
    CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: UInt32.max)!) >= 2
}

func fresh(_ job: Submission, openingCodex: Bool = false) throws {
    if Date().timeIntervalSince1970 >= job.expiresAt { throw Stop.expired }
    if !inputIsIdle() { throw Stop.input }
    let current = NSWorkspace.shared.frontmostApplication
    if current?.processIdentifier != foregroundPID {
        // Launch Services can activate the exact URL handler even with open -g. — GPT-6.2 Sol
        guard openingCodex, current?.bundleIdentifier == "com.openai.codex",
              current?.bundleURL?.path == job.appPath else { throw Stop.foreground }
        foregroundPID = current?.processIdentifier
    }
}

func focus(_ app: NSRunningApplication, title: String? = nil) throws -> (AXUIElement, AXUIElement) {
    guard !app.isTerminated,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == foregroundPID else { throw Stop.foreground }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.5)
    guard let window = element(root, "AXFocusedWindow"),
          title == nil || text(window, "AXTitle") == title else { throw Stop.window }
    return (root, window)
}

func waitFor<T>(_ job: Submission, seconds: TimeInterval = 3, openingCodex: Bool = false, _ check: () throws -> T?) throws -> T? {
    let until = Date().addingTimeInterval(seconds)
    repeat {
        try fresh(job, openingCodex: openingCodex)
        if let value = try check() { return value }
        Thread.sleep(forTimeInterval: 0.12)
    } while Date() < until
    return nil
}

func editors(_ window: AXUIElement) throws -> [AXUIElement] {
    try tree(window).filter { item in
        guard text(item, "AXRole") == "AXTextArea" else { return false }
        var editable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(item, "AXValue" as CFString, &editable) == .success && editable.boolValue
    }
}

func composer(_ window: AXUIElement, job: Submission) throws -> AXUIElement {
    let all = try editors(window)
    let candidates = job.threadTitle == nil ? all.filter { matches(draft($0), prompt: job.prompt) } : all
    guard candidates.count == 1 else { throw Stop.window }
    return candidates[0]
}

func verifyPreparedNewChat(_ window: AXUIElement, job: Submission) throws {
    guard try editors(window).count == 1 else { throw Stop.window }
    var ancestor = try composer(window, job: job)
    // A matching draft alone does not prove this is a new chat. The
    // projectless new-chat form exposes Location and Choose project in its
    // own container; the existing-chat composer does not.
    for _ in 0..<8 {
        guard let parent = element(ancestor, "AXParent"),
              !CFEqual(parent, window), text(parent, "AXRole") != "AXWindow" else { break }
        ancestor = parent
        let controls = try tree(parent).filter { text($0, "AXRole") == "AXPopUpButton" }
        if controls.contains(where: { label($0, "Location") }),
           controls.contains(where: { label($0, "Choose project") }) { return }
    }
    throw Stop.draft
}

func draft(_ input: AXUIElement) -> String? {
    guard let raw = attribute(input, "AXValue") as? String else { return nil }
    // Chromium exposes an empty contenteditable as a newline or zero-width placeholder.
    if raw.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) || [0x200B, 0xFEFF].contains(Int($0.value)) }) {
        return ""
    }
    return raw
}

func matches(_ value: String?, prompt: String) -> Bool {
    value == prompt || value == prompt + "\n"
}

func verifyIdleComposer(_ window: AXUIElement, composerArea: AXUIElement? = nil) throws {
    let items = try tree(window)
    if items.contains(where: { label($0, "End voice chat") || label($0, "End call") }) { throw Stop.voice }
    let controls = try composerArea.map(tree) ?? []
    if controls.contains(where: { item in text(item, "AXRole") == "AXButton" &&
        ["Stop", "Stop response", "Stop generating", "Stop current turn"].contains { label(item, $0) }
    }) { throw Stop.busy }
    if items.contains(where: { item in text(item, "AXRole") == "AXButton" &&
        ["AXTitle", "AXDescription"].contains { key in text(item, key).hasPrefix("Remove attachment") }
    }) { throw Stop.draft }
}

func checkWorkspaceTrust(_ window: AXUIElement) throws {
    if try tree(window).contains(where: {
        label($0, "Trust this folder") || text($0, "AXValue") == "Trust this folder"
    }) { throw Stop.trust }
}

func modelControls(_ window: AXUIElement, job: Submission) throws -> (area: AXUIElement, picker: AXUIElement, title: String) {
    // Find the picker in the composer's own footer, not a chat or sidebar label.
    var ancestor = try composer(window, job: job)
    for _ in 0..<5 {
        guard let parent = element(ancestor, "AXParent") else { break }
        ancestor = parent
        let choices = try tree(parent).filter {
            let title = text($0, "AXTitle")
            return text($0, "AXRole") == "AXPopUpButton" &&
                [" Minimal", " Low", " Medium", " High", " Extra High", " Max", " Ultra"].contains { title.hasSuffix($0) }
        }
        if choices.count == 1 { return (parent, choices[0], text(choices[0], "AXTitle")) }
        if choices.count > 1 { throw Stop.modelPicker }
    }
    throw Stop.modelPicker
}

func verifyActionTarget(_ job: Submission, app: NSRunningApplication, window: AXUIElement, allowEmpty: Bool) throws {
    try fresh(job)
    let current = try focus(app, title: job.threadTitle).1
    guard CFEqual(current, window) else { throw Stop.window }
    let value = draft(try composer(current, job: job))
    guard matches(value, prompt: job.prompt) || (job.threadTitle != nil && allowEmpty && value == "") else { throw Stop.draft }
}

func press(_ item: AXUIElement, job: Submission, app: NSRunningApplication, window: AXUIElement, error: Stop) throws {
    try verifyActionTarget(job, app: app, window: window, allowEmpty: error != .send)
    guard AXUIElementPerformAction(item, "AXPress" as CFString) == .success else { throw error }
}

func modelLabel(_ value: String) -> String {
    value.replacingOccurrences(of: "-", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

func menuItem(_ name: String, job: Submission, window: AXUIElement, error: Stop, model: Bool = false) throws -> AXUIElement {
    guard let found = try waitFor(job, {
        let items = try tree(window).filter { item in
            guard text(item, "AXRole") == "AXMenuItem" else { return false }
            return model ? ["AXTitle", "AXDescription"].contains { modelLabel(text(item, $0)) == modelLabel(name) } : label(item, name)
        }
        if items.count > 1 { throw error }
        return items.first
    }) else { throw error }
    return found
}

func selectEffortWithKeys(_ job: Submission, app: NSRunningApplication, window: AXUIElement, model: String) throws -> Bool {
    guard foregroundPID == app.processIdentifier,
          let increase = job.increaseReasoning, let decrease = job.decreaseReasoning,
          let target = job.effortOrder.firstIndex(of: job.effort) else { return false }
    for _ in job.effortOrder {
        let current = modelLabel(try modelControls(window, job: job).title)
        guard let index = job.effortOrder.firstIndex(where: { current == "\(model) \($0)" }) else { throw Stop.modelReadback }
        if index == target { return true }
        let step = index < target ? 1 : -1
        let key = step == 1 ? increase : decrease
        let expected = "\(model) \(job.effortOrder[index + step])"
        try verifyActionTarget(job, app: app, window: window, allowEmpty: true)
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: false) else { throw Stop.effortChoice }
        down.flags = CGEventFlags(rawValue: key.modifiers)
        up.flags = down.flags
        down.postToPid(app.processIdentifier)
        up.postToPid(app.processIdentifier)
        guard try waitFor(job, { (try? modelLabel(modelControls(window, job: job).title)) == expected ? true : nil }) == true else { throw Stop.effortChoice }
    }
    return false
}

func setModel(_ job: Submission, app: NSRunningApplication, window: AXUIElement) throws {
    let model = modelLabel(job.model)
    let desired = "\(model) \(job.effort)"
    var picker = try modelControls(window, job: job)
    if modelLabel(picker.title) == desired { return }
    if !modelLabel(picker.title).hasPrefix(model + " ") {
        try press(picker.picker, job: job, app: app, window: window, error: .modelPicker)
        try press(menuItem("Select model", job: job, window: window, error: .modelChoice), job: job, app: app, window: window, error: .modelChoice)
        try press(menuItem(job.model, job: job, window: window, error: .modelChoice, model: true), job: job, app: app, window: window, error: .modelChoice)
        guard let changed = try waitFor(job, {
            let current = try? modelControls(window, job: job)
            return current.map { modelLabel($0.title).hasPrefix(model + " ") } == true ? current : nil
        }) else { throw Stop.modelReadback }
        picker = changed
    }
    if modelLabel(picker.title) != desired {
        if try selectEffortWithKeys(job, app: app, window: window, model: model) { return }
        try press(picker.picker, job: job, app: app, window: window, error: .modelPicker)
        try press(menuItem("Power", job: job, window: window, error: .effortChoice), job: job, app: app, window: window, error: .effortChoice)
        try press(menuItem(job.effort, job: job, window: window, error: .effortChoice), job: job, app: app, window: window, error: .effortChoice)
    }
    guard try waitFor(job, { (try? modelLabel(modelControls(window, job: job).title)) == desired ? true : nil }) == true else { throw Stop.modelReadback }
}

func submit(_ job: Submission) throws {
    let lock = open(job.lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
    guard lock >= 0 else { throw Stop.locked }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Stop.locked }
    guard AXIsProcessTrusted() else { throw Stop.permission }
    // Wait for existing input to finish. Once we start touching the draft, new user input stops the action.
    let waitUntil = min(Date().timeIntervalSince1970 + 12, job.expiresAt)
    while !inputIsIdle() && Date().timeIntervalSince1970 < waitUntil {
        Thread.sleep(forTimeInterval: 0.15)
    }
    try fresh(job)
    let running = codexApps()
    let resumeDraft = job.resumeDraft == true
    guard running.count <= 1, !resumeDraft || (running.count == 1 && job.threadTitle == nil) else { throw Stop.window }
    if let existing = running.first {
        guard existing.bundleURL?.path == job.appPath else { throw Stop.window }
        let (_, window) = try focus(existing)
        try verifyIdleComposer(window)
        if resumeDraft {
            try checkWorkspaceTrust(window)
            try verifyPreparedNewChat(window, job: job)
        } else {
            guard try editors(window).allSatisfy({ draft($0) == "" }) else { throw Stop.draft }
        }
    }
    if !resumeDraft {
        try fresh(job)
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        opener.arguments = ["-g", "-a", job.appPath, job.link]
        opener.standardOutput = FileHandle.nullDevice
        opener.standardError = FileHandle.nullDevice
        try opener.run()
        opener.waitUntilExit()
        guard opener.terminationStatus == 0 else { throw Stop.launch }
    }

    guard let app = try waitFor(job, seconds: 14, openingCodex: true, {
        let apps = codexApps()
        return apps.count == 1 && apps[0].bundleURL?.path == job.appPath ? apps[0] : nil
    }) else { throw Stop.window }
    guard let window = try waitFor(job, seconds: 14, openingCodex: true, { () -> AXUIElement? in
        guard let (_, candidate) = try? focus(app) else { return nil }
        try checkWorkspaceTrust(candidate)
        guard job.threadTitle == nil || text(candidate, "AXTitle") == job.threadTitle,
              let input = try? composer(candidate, job: job) else { return nil }
        if job.threadTitle == nil && !matches(draft(input), prompt: job.prompt) { return nil }
        return candidate
    }) else { throw Stop.window }
    try verifyIdleComposer(window, composerArea: modelControls(window, job: job).area)
    let input = try composer(window, job: job)
    guard job.threadTitle == nil ? matches(draft(input), prompt: job.prompt) : draft(input) == "" else { throw Stop.draft }
    try setModel(job, app: app, window: window)

    let (root, currentWindow) = try focus(app, title: job.threadTitle)
    guard CFEqual(window, currentWindow) else { throw Stop.window }
    let currentInput = try composer(window, job: job)
    try fresh(job)
    if let focused = element(root, "AXFocusedUIElement"), !CFEqual(focused, currentInput) {
        guard foregroundPID == app.processIdentifier else { throw Stop.window }
        guard AXUIElementSetAttributeValue(currentInput, "AXFocused" as CFString, kCFBooleanTrue) == .success else { throw Stop.window }
    }
    if job.threadTitle != nil {
        guard draft(currentInput) == "" else { throw Stop.draft }
        try fresh(job)
        guard AXUIElementSetAttributeValue(currentInput, "AXValue" as CFString, job.prompt as CFString) == .success else {
            throw Stop.draft
        }
    }
    guard let send = try waitFor(job, {
        guard let focused = element(root, "AXFocusedUIElement"), CFEqual(focused, currentInput),
              matches(draft(currentInput), prompt: job.prompt) else { return nil as AXUIElement? }
        let candidates = try tree(modelControls(window, job: job).area).filter {
            text($0, "AXRole") == "AXButton" && (label($0, "Send") || label($0, "Send message")) &&
                (attribute($0, "AXEnabled") as? Bool) == true
        }
        if candidates.count > 1 { throw Stop.send }
        return candidates.first
    }) else { throw Stop.send }
    try verifyIdleComposer(window, composerArea: modelControls(window, job: job).area)
    guard matches(draft(currentInput), prompt: job.prompt),
          try modelLabel(modelControls(window, job: job).title) == "\(modelLabel(job.model)) \(job.effort)" else { throw Stop.draft }
    if resumeDraft { try verifyPreparedNewChat(window, job: job) }
    try press(send, job: job, app: app, window: window, error: .send)
}

do {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard input.count <= 65_536 else { throw Stop.unsupported }
    let job = try JSONDecoder().decode(Submission.self, from: input)
    try submit(job)
    print("sent")
} catch let error as Stop {
    print(error.rawValue)
} catch {
    print("unsupported")
}
