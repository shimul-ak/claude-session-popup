// Session Popup: stacked cards for Claude Code sessions that are waiting for you.
//
//   session-popup <kind: done|approval> <session-id> <session-name> <message> [url] [extras-json]
//     extras-json: {"ask": "...", "options": [{"label": "...", "reply": true}]}
//   session-popup --preview [theme]   sample cards in a theme (does not touch real cards)
//   session-popup --reload            tell the running stack to re-read config.json now
//   session-popup --remove <id>       take a session's card off the stack (you replied to it)
//
// One window holds every card. The first call becomes the host; later calls hand
// their card to it (a distributed notification) and exit.
// - newest card on top, 3 shown, "+N more" shows the rest, "Clear all"
// - one card per session: a repeat replaces it (and drops its snooze)
// - one click on a card opens that session; ✕ closes it; ⌄ expands it;
//   the clock snoozes it (10 minutes, 1 hour, tomorrow morning)
// - expanded: the full reply, the session's question and its buttons
// - a reply button opens the session and pastes the answer into its message
//   box (needs Accessibility permission; without it the answer is copied)
// - right-click a card or use ⋯ for the menu: theme, pause, sound, snoozed
//   cards, reset position
// - pause hides the stack and its sounds; cards collect and appear together
//   with one sound when the pause ends
// - drag the stack anywhere; its place is remembered
// - settings live in ~/.claude/session-popup/config.json:
//   {"theme": "...", "base": "...", "colors": {...}, "sound": "Glass"|"off", "pausedUntil": epoch|-1}
import AppKit
import ApplicationServices

let fallbackURL = "claude://code/needs-input?source=desktop_action"
let claudeBundle = "com.anthropic.claudefordesktop"
// test aid: SESSION_POPUP_DATA_DIR runs a separate stack (own settings, own channel)
let testDir = ProcessInfo.processInfo.environment["SESSION_POPUP_DATA_DIR"]
let dataDir = testDir.map { $0.hasSuffix("/") ? $0 : $0 + "/" } ?? NSHomeDirectory() + "/.claude/session-popup/"
let channelSuffix = testDir.map { "." + $0.filter { $0.isLetter || $0.isNumber } } ?? ""
let channel = Notification.Name("io.github.shimul-ak.session-popup.add" + channelSuffix)
let reloadChannel = Notification.Name("io.github.shimul-ak.session-popup.reload" + channelSuffix)
let removeChannel = Notification.Name("io.github.shimul-ak.session-popup.remove" + channelSuffix)
let configPath = dataDir + "config.json"
let collapsedCount = 3, cardW: CGFloat = 360, gap: CGFloat = 8
let pad: CGFloat = 14, textX: CGFloat = 44, pillH: CGFloat = 26, margin: CGFloat = 16
let collapsedLines = 2, expandedMaxH: CGFloat = 260
let sounds = ["Glass", "Ping", "Pop", "Hero", "Funk", "Purr", "Submarine", "Tink"]
// test aid: SESSION_POPUP_TEST_FAST=1 turns snooze and pause minutes into seconds
let fast = ProcessInfo.processInfo.environment["SESSION_POPUP_TEST_FAST"] == "1"
func minutes(_ n: Double) -> TimeInterval { n * (fast ? 1 : 60) }

// ---- config ---------------------------------------------------------------------
func readConfig() -> [String: Any] {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: configPath)),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
    return o
}

func updateConfig(_ change: (inout [String: Any]) -> Void) {
    var c = readConfig()
    change(&c)
    if let d = try? JSONSerialization.data(withJSONObject: c, options: [.prettyPrinted, .sortedKeys]) {
        try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
        try? d.write(to: URL(fileURLWithPath: configPath))
    }
}

/// nil = not paused; .distantFuture = until resumed
func pausedUntil() -> Date? {
    guard let v = readConfig()["pausedUntil"] as? Double, v != 0 else { return nil }
    if v < 0 { return .distantFuture }
    let d = Date(timeIntervalSince1970: v)
    return d > Date() ? d : nil
}

func soundName(approval: Bool) -> String? {
    let s = readConfig()["sound"] as? String ?? "Glass"
    if s == "off" { return nil }
    return approval ? (s == "Ping" ? "Glass" : "Ping") : s
}

func tomorrowMorning() -> Date {
    let cal = Calendar.current
    let tomorrow = cal.date(byAdding: .day, value: 1, to: Date())!
    return cal.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)!
}

func shortTime(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = Calendar.current.isDateInToday(d) ? "h:mm a" : "EEE h:mm a"
    f.amSymbol = "am"; f.pmSymbol = "pm"
    return f.string(from: d)
}

// ---- themes -------------------------------------------------------------------
func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

func hexColor(_ s: String) -> NSColor? {
    var h = s.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("#") { h.removeFirst() }
    if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
    guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
    return rgb(v)
}

struct Theme {
    var card, border, title, body, meta: NSColor
    var doneDot, doneIcon, askDot, askIcon, askBody: NSColor
    var replyFill, replyText, appFill, appText, pillFill, pillText: NSColor
}

// Claude colours are the Claude desktop app's own tokens: clay #D97757
// (hover #C86848, emphasis #BA5B3C) and its gray ramp (#FFFFFF … #0B0B0B).
let themes: [String: Theme] = [
    "purple": Theme(
        card: rgb(0x3C3489), border: rgb(0x3C3489), title: rgb(0xEEEDFE), body: rgb(0xCECBF6),
        meta: rgb(0xAFA9EC), doneDot: rgb(0xAFA9EC), doneIcon: rgb(0x3C3489),
        askDot: rgb(0xFAC775), askIcon: rgb(0x26215C), askBody: rgb(0xFAC775),
        replyFill: rgb(0x534AB7), replyText: rgb(0xEEEDFE), appFill: rgb(0x26215C), appText: rgb(0xEEEDFE),
        pillFill: rgb(0x26215C), pillText: rgb(0xCECBF6)),
    "claude-light": Theme(
        card: rgb(0xF9F9F7), border: rgb(0xE1E0D9), title: rgb(0x191919), body: rgb(0x646463),
        meta: rgb(0x858584), doneDot: rgb(0xD97757), doneIcon: rgb(0xFFFFFF),
        askDot: rgb(0xBA5B3C), askIcon: rgb(0xFFFFFF), askBody: rgb(0xBA5B3C),
        replyFill: rgb(0xD97757), replyText: rgb(0xFFFFFF), appFill: rgb(0xF0EFEC), appText: rgb(0x191919),
        pillFill: rgb(0x191919), pillText: rgb(0xF9F9F7)),
    "claude-dark": Theme(
        card: rgb(0x1F1F1F), border: rgb(0x303030), title: rgb(0xF0EFEC), body: rgb(0x9F9F9F),
        meta: rgb(0x797979), doneDot: rgb(0xD97757), doneIcon: rgb(0xFFFFFF),
        askDot: rgb(0xC86848), askIcon: rgb(0xFFFFFF), askBody: rgb(0xD97757),
        replyFill: rgb(0xD97757), replyText: rgb(0xFFFFFF), appFill: rgb(0x303030), appText: rgb(0xF0EFEC),
        pillFill: rgb(0x151515), pillText: rgb(0xF0EFEC)),
    "claude-clay": Theme(
        card: rgb(0xD97757), border: rgb(0xD97757), title: rgb(0xFFFFFF), body: rgb(0xF9EBE6),
        meta: rgb(0xF0C8BC), doneDot: rgb(0xFFFFFF), doneIcon: rgb(0xD97757),
        askDot: rgb(0x191919), askIcon: rgb(0xFFFFFF), askBody: rgb(0xFFFFFF),
        replyFill: rgb(0xBA5B3C), replyText: rgb(0xFFFFFF), appFill: rgb(0xC86848), appText: rgb(0xFFFFFF),
        pillFill: rgb(0xBA5B3C), pillText: rgb(0xFFFFFF)),
]
let themeNames = ["purple", "claude-light", "claude-dark", "claude-clay", "claude-auto"]

func currentThemeName() -> String {
    if let t = ProcessInfo.processInfo.environment["SESSION_POPUP_THEME"] { return t }
    return readConfig()["theme"] as? String ?? "claude-auto"
}

func hasCustomColors() -> Bool { !((readConfig()["colors"] as? [String: String]) ?? [:]).isEmpty }

/// A built-in theme, or "custom": a base theme ("base", default claude-auto)
/// with the colours in "colors" laid over it. Colour names say what they paint:
/// card, border, title, text, meta, accent, accentText, approval, approvalText,
/// button, buttonText, pill, pillText.
func resolveTheme(_ name: String) -> Theme {
    func builtIn(_ n: String) -> Theme {
        if n == "claude-auto" {
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return themes[dark ? "claude-dark" : "claude-light"]!
        }
        return themes[n] ?? themes["claude-light"]!
    }
    guard name == "custom" else { return builtIn(name) }
    let config = readConfig()
    var t = builtIn(config["base"] as? String ?? "claude-auto")
    for (key, value) in config["colors"] as? [String: String] ?? [:] {
        guard let c = hexColor(value) else { continue }
        switch key {
        case "card": t.card = c; if config["colors"].flatMap({ ($0 as? [String: String])?["border"] }) == nil { t.border = c }
        case "border": t.border = c
        case "title": t.title = c
        case "text": t.body = c
        case "meta": t.meta = c
        case "accent": t.doneDot = c; t.replyFill = c
        case "accentText": t.doneIcon = c; t.replyText = c
        case "approval": t.askDot = c; t.askBody = c
        case "approvalText": t.askIcon = c
        case "button": t.appFill = c
        case "buttonText": t.appText = c
        case "pill": t.pillFill = c
        case "pillText": t.pillText = c
        default: break
        }
    }
    return t
}

// ---- arguments and hand-off to an existing host --------------------------------
let a = CommandLine.arguments
let previewMode = a.count > 1 && a[1] == "--preview"
var previewTheme: String? = previewMode && a.count > 2 ? a[2] : nil
if a.count > 2 && a[1] == "--remove" {
    DistributedNotificationCenter.default().postNotificationName(
        removeChannel, object: nil, userInfo: ["id": a[2]], deliverImmediately: true)
    usleep(150_000)
    exit(0)
}
if a.count > 1 && a[1] == "--reload" {
    DistributedNotificationCenter.default().postNotificationName(
        reloadChannel, object: nil, userInfo: nil, deliverImmediately: true)
    usleep(150_000)
    exit(0)
}

// --resume: a newer build taking over the cards an updated (older) stack handed it
let resumeMode = a.count > 1 && a[1] == "--resume"
let handoverPath = dataDir + "handover.json"

let payload: [String: String] = (previewMode || resumeMode) ? [:] : [
    "kind": a.count > 1 ? a[1] : "done",
    "id": a.count > 2 ? a[2] : UUID().uuidString,
    "title": a.count > 3 ? a[3] : "A Claude session finished",
    "body": a.count > 4 ? a[4] : "",
    "url": a.count > 5 ? a[5] : "",
    "extras": a.count > 6 ? a[6] : "",
]
try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
var hostLock: Int32 = -1
if !previewMode {
    hostLock = open(dataDir + ".host.lock", O_CREAT | O_RDWR, 0o644)
    _ = fcntl(hostLock, F_SETFD, FD_CLOEXEC)  // never pass the lock to processes we start
    var locked = flock(hostLock, LOCK_EX | LOCK_NB) == 0
    if resumeMode {
        // the old stack is exiting; wait up to 3 seconds for it to let go
        for _ in 0..<30 where !locked { usleep(100_000); locked = flock(hostLock, LOCK_EX | LOCK_NB) == 0 }
    }
    if !locked {
        // another stack is running: hand it our card (or the handed-over cards) and exit
        var outgoing: [[String: String]] = resumeMode ? [] : [payload]
        if resumeMode, let d = try? Data(contentsOf: URL(fileURLWithPath: handoverPath)),
           let list = try? JSONSerialization.jsonObject(with: d) as? [[String: String]] {
            outgoing = list
            try? FileManager.default.removeItem(atPath: handoverPath)
        }
        for p in outgoing {
            DistributedNotificationCenter.default().postNotificationName(
                channel, object: nil, userInfo: p, deliverImmediately: true)
            usleep(100_000)
        }
        usleep(150_000)
        exit(0)
    }
}

let startedAt = Date()

/// The newest built pop-up in ~/.claude/session-popup/bin that was built after
/// this stack started: an update. Older builds still on disk never count, so a
/// stack can't hand its cards to an older version.
func newerBuild() -> String? {
    let bin = dataDir + "bin/"
    let me = (CommandLine.arguments[0] as NSString).lastPathComponent
    let names = (try? FileManager.default.contentsOfDirectory(atPath: bin)) ?? []
    let builds = names.filter { $0.hasPrefix("session-popup-") && !$0.contains(".") && $0 != me }
    let dated = builds.compactMap { n -> (String, Date)? in
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: bin + n),
              let m = attrs[.modificationDate] as? Date else { return nil }
        return (bin + n, m)
    }
    return dated.filter { $0.1 > startedAt }.max { $0.1 < $1.1 }?.0
}

// ---- host ----------------------------------------------------------------------
struct Option { var label: String; var reply: Bool }
struct Card {
    var id, kind, title, body, url, ask, extras: String
    var options: [Option]
    var added: Date
    var expanded = false
    var snoozedUntil: Date? = nil
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Runs a closure from a menu item.
final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

func menuItem(_ title: String, checked: Bool = false, _ run: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(run)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: "")
    item.target = action
    item.representedObject = action  // keeps the action alive
    item.state = checked ? .on : .off
    return item
}

func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    let m = NSMenu(title: title)
    items.forEach { m.addItem($0) }
    item.submenu = m
    return item
}

/// A clickable, draggable surface. A press that moves less than 4 points is a
/// click; more than that drags the whole stack. Right-click shows the menu.
/// Takes the first click even when the pop-up isn't the active window.
final class Hit: NSView {
    var onClick: (() -> Void)?
    var menuFor: (() -> NSMenu)?
    private var downAt = NSPoint.zero
    private var dragged = false
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let v = super.hitTest(point) else { return nil }
        var probe: NSView? = v  // buttons keep their own clicks; text and icons click the card
        while let p = probe, p !== self {
            if p is NSButton { return v }
            probe = p.superview
        }
        return self
    }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); dragged = true; return }
        downAt = NSEvent.mouseLocation; dragged = false
    }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        if !dragged && hypot(p.x - downAt.x, p.y - downAt.y) > 4 {
            dragged = true
            window?.performDrag(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) { if !dragged { onClick?() } }
    override func rightMouseDown(with event: NSEvent) {
        if let m = menuFor?() { NSMenu.popUpContextMenu(m, with: event, for: self) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    // VoiceOver and other assistive tools: a card or pill is a button with a menu
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let m = menuFor?() else { return false }
        m.popUp(positioning: nil, at: NSPoint(x: 8, y: bounds.height), in: self)
        return true
    }
}

final class ActionButton: NSButton {
    var run: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc func fire() { run?() }
}

func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
    let f = NSTextField(wrappingLabelWithString: text)
    f.font = .systemFont(ofSize: size, weight: weight)
    f.textColor = color
    f.isSelectable = false
    f.cell?.wraps = true
    f.cell?.truncatesLastVisibleLine = true
    f.lineBreakMode = .byWordWrapping
    return f
}

func lineHeight(_ font: NSFont) -> CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: font)) }

func fitHeight(_ f: NSTextField, width: CGFloat, maxLines: Int? = nil,
               maxH: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
    let need = ceil(f.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width,
                                                       height: .greatestFiniteMagnitude)).height)
    var h = need
    if let n = maxLines { h = min(h, lineHeight(f.font!) * CGFloat(n)) }
    return min(h, maxH)
}

final class Stack: NSObject {
    var cards: [Card] = []
    var showAll = false
    var lastSound = Date.distantPast
    var emptySince: Date? = nil
    var timeLabels: [(NSTextField, Date)] = []
    var anchor: NSPoint? = nil  // top-right corner of the stack; nil = default corner
    var theme = resolveTheme(previewTheme ?? currentThemeName())
    var wasPaused = pausedUntil() != nil
    var heldWhilePaused = false
    var lastLook = ""  // what the cards were last drawn with; redraw only when it changes
    let panel: NSPanel
    let root = FlippedView()

    var visibleCards: [Card] { cards.filter { $0.snoozedUntil == nil } }
    var snoozedCards: [Card] { cards.filter { $0.snoozedUntil != nil } }
    var paused: Bool { !previewMode && pausedUntil() != nil }

    override init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        super.init()
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = true
        // NSPanel hides itself whenever its app isn't active; this app never is,
        // so without this the stack vanishes and the first click goes elsewhere
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        root.wantsLayer = true
        panel.contentView = root
        if let d = try? Data(contentsOf: URL(fileURLWithPath: dataDir + "position.json")),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Double],
           let r = o["right"], let t = o["top"] {
            anchor = NSPoint(x: r, y: t)
        }
        if !previewMode {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(received(_:)), name: channel, object: nil)
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(reload), name: reloadChannel, object: nil)
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(removeRequested(_:)), name: removeChannel, object: nil)
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            self?.savePosition()
        }
        lastLook = look()
        Timer.scheduledTimer(withTimeInterval: fast ? 1 : 15, repeats: true) { [weak self] _ in self?.tick() }
    }

    @objc func removeRequested(_ n: Notification) {
        guard let id = (n.userInfo as? [String: String])?["id"], cards.contains(where: { $0.id == id }) else { return }
        remove(id)
    }

    @objc func received(_ n: Notification) {
        if let info = n.userInfo as? [String: String] { add(info) }
    }

    func play(approval: Bool) {
        let now = Date()
        guard now.timeIntervalSince(lastSound) > 1.5, let name = soundName(approval: approval) else { return }
        lastSound = now
        NSSound(named: name)?.play()
    }

    func add(_ p: [String: String], silent: Bool = false) {
        var ask = "", options: [Option] = []
        if let data = (p["extras"] ?? "").data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            ask = obj["ask"] as? String ?? ""
            for o in obj["options"] as? [[String: Any]] ?? [] {
                if let l = o["label"] as? String, !l.isEmpty {
                    options.append(Option(label: l, reply: o["reply"] as? Bool ?? true))
                }
            }
        }
        var card = Card(id: p["id"] ?? "", kind: p["kind"] ?? "done", title: p["title"] ?? "",
                        body: p["body"] ?? "", url: p["url"] ?? "", ask: ask, extras: p["extras"] ?? "",
                        options: options, added: Date())
        // cards handed over from an older stack keep their time and snooze
        if let t = Double(p["added"] ?? "") { card.added = Date(timeIntervalSince1970: t) }
        if let t = Double(p["snoozedUntil"] ?? ""), t > 0 { card.snoozedUntil = Date(timeIntervalSince1970: t) }
        // a question shows its options straight away
        if card.kind == "approval" && !card.options.isEmpty { card.expanded = true }
        let handedOver = p["handover"] == "1"
        cards.removeAll { $0.id == card.id }  // a new card replaces the old one and its snooze
        if handedOver { cards.append(card) } else { cards.insert(card, at: 0) }
        if handedOver { render(); return }  // no sound for cards that were already showing
        emptySince = nil
        if paused { heldWhilePaused = true } else if !silent { play(approval: card.kind == "approval") }
        render()
    }

    func remove(_ id: String) {
        cards.removeAll { $0.id == id }
        if previewMode && cards.isEmpty { NSApp.terminate(nil) }
        render()
    }

    /// Clears the cards on show; snoozed cards still come back later.
    func clearAll() {
        cards.removeAll { $0.snoozedUntil == nil }
        showAll = false
        if previewMode { NSApp.terminate(nil) }
        render()
    }

    func toggle(_ id: String) {
        if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].expanded.toggle(); render() }
    }

    func snooze(_ id: String, until: Date?) {
        if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].snoozedUntil = until; render() }
    }

    func setPause(_ until: Date?) {
        updateConfig { c in
            if let u = until { c["pausedUntil"] = u == .distantFuture ? -1.0 : u.timeIntervalSince1970 }
            else { c.removeValue(forKey: "pausedUntil") }
        }
        reload()
    }

    func setTheme(_ name: String) {
        if previewMode { previewTheme = name } else { updateConfig { $0["theme"] = name } }
        theme = resolveTheme(name)
        render()
    }

    /// Theme, colours and light/dark mode the cards would be drawn with now.
    func look() -> String {
        let c = readConfig()
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return "\(previewTheme ?? currentThemeName())|\(c["base"] ?? "")|\(c["colors"] ?? "")|\(dark)"
    }

    /// Re-read config.json: theme, colours, sound and pause.
    @objc func reload() {
        lastLook = look()
        theme = resolveTheme(previewTheme ?? currentThemeName())
        let nowPaused = paused
        if wasPaused && !nowPaused && heldWhilePaused && !visibleCards.isEmpty {
            play(approval: false)  // one sound for everything that collected
        }
        if !nowPaused { heldWhilePaused = false }
        wasPaused = nowPaused
        render()
    }

    /// After an update the pop-up is rebuilt under a new name and the old file is
    /// removed. The running stack then passes its cards to the new build and exits,
    /// so updates take effect without losing cards.
    func handOverIfUpdated() -> Bool {
        guard !previewMode, !FileManager.default.fileExists(atPath: CommandLine.arguments[0]),
              let next = newerBuild() else { return false }
        let list: [[String: String]] = cards.map { c in [
            "kind": c.kind, "id": c.id, "title": c.title, "body": c.body, "url": c.url,
            "extras": c.extras, "added": String(c.added.timeIntervalSince1970),
            "snoozedUntil": c.snoozedUntil.map { String($0.timeIntervalSince1970) } ?? "",
            "handover": "1"] }
        guard let d = try? JSONSerialization.data(withJSONObject: list),
              (try? d.write(to: URL(fileURLWithPath: handoverPath))) != nil else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: next)
        p.arguments = ["--resume"]
        guard (try? p.run()) != nil else { return false }
        if hostLock >= 0 { close(hostLock) }  // lets the new build take the stack
        NSApp.terminate(nil)
        return true
    }

    func tick() {
        if handOverIfUpdated() { return }
        let now = Date()
        var woke = false
        for i in cards.indices {
            if let u = cards[i].snoozedUntil, u <= now { cards[i].snoozedUntil = nil; woke = true }
        }
        if cards.isEmpty {
            if emptySince == nil { emptySince = now }
            if now.timeIntervalSince(emptySince!) > 300 && !previewMode { NSApp.terminate(nil) }
            return
        }
        if woke {
            if paused { heldWhilePaused = true } else { play(approval: false) }
        }
        // never rebuild the cards on a timer unless something changed: a rebuild
        // under the pointer swallows clicks
        if woke || paused != wasPaused || look() != lastLook {
            reload()
        } else {
            for (field, added) in timeLabels { field.stringValue = ago(added) }
        }
    }

    func ago(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "now" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h"
    }

    func savePosition() {
        let f = panel.frame
        guard f.width > 0 else { return }
        anchor = NSPoint(x: f.maxX, y: f.maxY)
        let o = ["right": Double(f.maxX), "top": Double(f.maxY)]
        if let d = try? JSONSerialization.data(withJSONObject: o) {
            try? d.write(to: URL(fileURLWithPath: dataDir + "position.json"))
        }
    }

    // ---- menu ---------------------------------------------------------------------
    func stackMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        let current = previewTheme ?? currentThemeName()
        var themeItems = themeNames.map { n in menuItem(n, checked: n == current) { [weak self] in self?.setTheme(n) } }
        if hasCustomColors() {
            themeItems.append(.separator())
            themeItems.append(menuItem("Custom colours", checked: current == "custom") { [weak self] in self?.setTheme("custom") })
        }
        m.addItem(submenu("Theme", themeItems))

        if let until = pausedUntil() {
            let note = NSMenuItem(title: until == .distantFuture ? "Paused until you resume"
                                                                 : "Paused until \(shortTime(until))",
                                  action: nil, keyEquivalent: "")
            note.isEnabled = false
            m.addItem(note)
            m.addItem(menuItem("Resume pop-ups") { [weak self] in self?.setPause(nil) })
        } else {
            m.addItem(submenu("Pause pop-ups", [
                menuItem("For 30 minutes") { [weak self] in self?.setPause(Date().addingTimeInterval(minutes(30))) },
                menuItem("For 1 hour") { [weak self] in self?.setPause(Date().addingTimeInterval(minutes(60))) },
                menuItem("Until tomorrow morning") { [weak self] in self?.setPause(tomorrowMorning()) },
                menuItem("Until I resume") { [weak self] in self?.setPause(.distantFuture) },
            ]))
        }

        let currentSound = readConfig()["sound"] as? String ?? "Glass"
        var soundItems = [menuItem("Off", checked: currentSound == "off") { updateConfig { $0["sound"] = "off" } }]
        soundItems.append(.separator())
        soundItems += sounds.map { s in
            menuItem(s, checked: s == currentSound) { updateConfig { $0["sound"] = s }; NSSound(named: s)?.play() }
        }
        m.addItem(submenu("Sound", soundItems))

        let snoozed = snoozedCards
        if !snoozed.isEmpty {
            m.addItem(submenu("Snoozed (\(snoozed.count))", snoozed.map { c in
                menuItem("\(c.title): back \(shortTime(c.snoozedUntil!))") { [weak self] in
                    self?.snooze(c.id, until: nil)
                }
            }))
        }
        m.addItem(.separator())
        m.addItem(menuItem("Reset position") { [weak self] in
            self?.anchor = nil
            try? FileManager.default.removeItem(atPath: dataDir + "position.json")
            self?.render()
        })
        return m
    }

    func snoozeMenu(_ card: Card) -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "Snooze", action: nil, keyEquivalent: "").isEnabled = false
        m.addItem(menuItem("10 minutes") { [weak self] in self?.snooze(card.id, until: Date().addingTimeInterval(minutes(10))) })
        m.addItem(menuItem("1 hour") { [weak self] in self?.snooze(card.id, until: Date().addingTimeInterval(minutes(60))) })
        m.addItem(menuItem("Tomorrow morning") { [weak self] in self?.snooze(card.id, until: tomorrowMorning()) })
        return m
    }

    // ---- actions --------------------------------------------------------------
    func openSession(_ card: Card) {
        if previewMode { return }
        if let u = URL(string: card.url.isEmpty ? fallbackURL : card.url) { NSWorkspace.shared.open(u) }
        NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundle).first?.activate()
    }

    /// Open the session and paste the answer into its message box (you press Enter).
    func answer(_ card: Card, _ text: String) {
        if previewMode { remove(card.id); return }
        openSession(card)
        remove(card.id)
        let board = NSPasteboard.general
        let previous = board.string(forType: .string)
        board.clearContents()
        board.setString(text, forType: .string)
        let trusted = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        guard trusted else { return }  // the answer stays on the clipboard for ⌘V
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == claudeBundle else { return }
            let src = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: down)  // V
                e?.flags = .maskCommand
                e?.post(tap: .cghidEventTap)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let old = previous { board.clearContents(); board.setString(old, forType: .string) }
            }
        }
    }

    // ---- drawing --------------------------------------------------------------
    func makeCard(_ card: Card, y: CGFloat) -> Hit {
        let t = theme
        let isApproval = card.kind == "approval"
        let view = Hit()
        view.wantsLayer = true
        view.layer?.backgroundColor = t.card.cgColor
        view.layer?.borderColor = t.border.cgColor
        view.layer?.borderWidth = 1
        view.layer?.cornerRadius = 12
        view.onClick = { [weak self] in self?.openSession(card); self?.remove(card.id) }
        view.menuFor = { [weak self] in self?.stackMenu() ?? NSMenu() }
        view.setAccessibilityLabel("\(card.title): \(card.body)")
        let textW = cardW - textX - pad
        var cy: CGFloat = 12

        let dot = NSView(frame: NSRect(x: 14, y: 13, width: 20, height: 20))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 10
        dot.layer?.backgroundColor = (isApproval ? t.askDot : t.doneDot).cgColor
        let icon = label(isApproval ? "!" : "✓", size: 13, weight: .bold,
                         color: isApproval ? t.askIcon : t.doneIcon)
        icon.alignment = .center
        icon.frame = NSRect(x: 0, y: 1, width: 20, height: 18)
        dot.addSubview(icon)
        view.addSubview(dot)

        // right side, from the edge in: ✕, ⌄ (finished cards), clock, time
        let canExpand = !isApproval || !card.ask.isEmpty
        let buttons = canExpand ? 3 : 2
        let buttonsLeft = cardW - 12 - CGFloat(buttons) * 24
        let title = label(card.title, size: 13, weight: .semibold, color: t.title)
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: textX, y: cy, width: buttonsLeft - 36 - textX, height: 18)
        view.addSubview(title)
        let when = label(ago(card.added), size: 11, weight: .regular, color: t.meta)
        when.alignment = .right
        when.frame = NSRect(x: buttonsLeft - 36, y: cy + 1, width: 32, height: 16)
        view.addSubview(when)
        timeLabels.append((when, card.added))

        func iconButton(_ symbol: String, _ tip: String, x: CGFloat, _ action: @escaping (ActionButton) -> Void) {
            let b = ActionButton()
            b.isBordered = false
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.contentTintColor = t.meta
            b.toolTip = tip
            b.frame = NSRect(x: x, y: cy - 1, width: 22, height: 22)
            b.run = { [unowned b] in action(b) }
            b.target = b
            b.action = #selector(ActionButton.fire)
            view.addSubview(b)
        }
        var bx = buttonsLeft
        iconButton("clock", "Snooze", x: bx) { [weak self] b in
            guard let self else { return }
            self.snoozeMenu(card).popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
        }
        bx += 24
        if canExpand {
            iconButton(card.expanded ? "chevron.up" : "chevron.down",
                       card.expanded ? "Show less" : "Show the full reply", x: bx) { [weak self] _ in
                self?.toggle(card.id)
            }
            bx += 24
        }
        iconButton("xmark", "Close", x: bx) { [weak self] _ in self?.remove(card.id) }
        cy += 22

        let body = label(card.body, size: 12, weight: .regular, color: isApproval ? t.askBody : t.body)
        let bodyH = card.expanded
            ? fitHeight(body, width: textW, maxH: expandedMaxH)
            : fitHeight(body, width: textW, maxLines: collapsedLines)
        body.frame = NSRect(x: textX, y: cy, width: textW, height: bodyH)
        view.addSubview(body)
        cy += bodyH

        if !card.ask.isEmpty {
            if card.expanded {
                cy += 10
                let ask = label(card.ask, size: 12, weight: .semibold, color: t.title)
                let askH = fitHeight(ask, width: textW)
                ask.frame = NSRect(x: textX, y: cy, width: textW, height: askH)
                view.addSubview(ask)
                cy += askH + 8
                var ox = textX
                for opt in card.options {
                    let b = ActionButton()
                    b.isBordered = false
                    b.wantsLayer = true
                    b.layer?.cornerRadius = 12
                    b.layer?.backgroundColor = (opt.reply ? t.replyFill : t.appFill).cgColor
                    b.attributedTitle = NSAttributedString(string: opt.label, attributes: [
                        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                        .foregroundColor: opt.reply ? t.replyText : t.appText])
                    let w = ceil(b.attributedTitle.size().width) + 24
                    if ox + w > cardW - pad, ox > textX { ox = textX; cy += 30 }
                    b.frame = NSRect(x: ox, y: cy, width: w, height: 24)
                    b.toolTip = opt.reply ? "Open the session with this answer in the message box"
                                          : (isApproval ? "Open the session to choose this there"
                                                        : "Open the session to use this button there")
                    b.run = { [weak self] in
                        if opt.reply { self?.answer(card, opt.label) }
                        else { self?.openSession(card); self?.remove(card.id) }
                    }
                    b.target = b
                    b.action = #selector(ActionButton.fire)
                    view.addSubview(b)
                    ox += w + 6
                }
                if !card.options.isEmpty { cy += 24 }
            } else {
                cy += 6
                let hint = label("Waiting on your answer · open ⌄ for the options", size: 11,
                                 weight: .medium, color: t.meta)
                hint.frame = NSRect(x: textX, y: cy, width: textW, height: 15)
                view.addSubview(hint)
                cy += 15
            }
        }
        cy += 12
        view.frame = NSRect(x: 0, y: y, width: cardW, height: max(cy, 64))
        return view
    }

    func render() {
        root.subviews.forEach { $0.removeFromSuperview() }
        timeLabels = []
        let shownCards = visibleCards
        if shownCards.isEmpty || paused { panel.orderOut(nil); return }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let room = screenFrame.height - 2 * margin - pillH - gap
        var y: CGFloat = 0
        var shownCount = 0
        for card in shownCards {
            if !showAll && shownCount >= collapsedCount { break }
            let v = makeCard(card, y: y)
            if y + v.frame.height > room && shownCount > 0 { break }
            root.addSubview(v)
            y += v.frame.height + gap
            shownCount += 1
        }
        let hidden = shownCards.count - shownCount

        // pill row: ⋯ menu, then "Clear all" and "+N more" when there's more than one card
        var x = cardW
        func pillButton(_ text: String, menu: Bool = false, _ action: @escaping (Hit) -> Void) {
            let pill = Hit()
            pill.wantsLayer = true
            pill.layer?.backgroundColor = theme.pillFill.cgColor
            pill.layer?.cornerRadius = pillH / 2
            let l = label(text, size: 12, weight: .medium, color: theme.pillText)
            l.sizeToFit()
            let w = max(l.frame.width + 28, pillH + 8)
            x -= w
            pill.frame = NSRect(x: x, y: y, width: w, height: pillH)
            l.frame = NSRect(x: (w - l.frame.width) / 2, y: (pillH - l.frame.height) / 2,
                             width: l.frame.width, height: l.frame.height)
            pill.addSubview(l)
            pill.onClick = { [unowned pill] in action(pill) }
            pill.menuFor = { [weak self] in self?.stackMenu() ?? NSMenu() }
            pill.toolTip = menu ? "Theme, pause, sound and more" : nil
            pill.setAccessibilityLabel(menu ? "Menu" : text)
            root.addSubview(pill)
            x -= 6
        }
        pillButton("⋯", menu: true) { [weak self] pill in
            self?.stackMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: pill.bounds.height + 4), in: pill)
        }
        if shownCards.count > 1 {
            pillButton("Clear all") { [weak self] _ in self?.clearAll() }
        }
        if hidden > 0 {
            pillButton("+\(hidden) more waiting") { [weak self] _ in self?.showAll = true; self?.render() }
        } else if showAll && shownCards.count > collapsedCount {
            pillButton("Show less") { [weak self] _ in self?.showAll = false; self?.render() }
        }
        y += pillH

        var right = anchor?.x ?? (screenFrame.maxX - margin)
        var top = anchor?.y ?? (screenFrame.maxY - margin)
        right = min(max(right, screenFrame.minX + cardW), screenFrame.maxX)
        top = min(max(top, screenFrame.minY + y), screenFrame.maxY)
        let frame = NSRect(x: right - cardW, y: top - y, width: cardW, height: y)
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                panel.animator().alphaValue = 1
            }
        }
        root.frame = NSRect(x: 0, y: 0, width: cardW, height: y)

        // test aid: SESSION_POPUP_SNAPSHOT=/path.png saves a picture after each change,
        // rendered from the layers into sRGB so the saved colours match the theme exactly
        if let out = ProcessInfo.processInfo.environment["SESSION_POPUP_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [root] in
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                let w = Int(root.bounds.width * scale), h = Int(root.bounds.height * scale)
                guard w > 0, h > 0, let layer = root.layer,
                      let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.scaleBy(x: scale, y: -scale)
                layer.render(in: ctx)
                guard let img = ctx.makeImage() else { return }
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: out))
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let stack = Stack()

if previewMode {
    let name = previewTheme ?? currentThemeName()
    previewTheme = name
    stack.theme = resolveTheme(name)
    let sample: [[String: String]] = [
        ["kind": "done", "id": "preview-3", "title": "Weekly report",
         "body": "The weekly report is in reports/weekly. Spend is up 4% and cost per lead is down 6% on last week."],
        ["kind": "approval", "id": "preview-2", "title": "Data accuracy check",
         "body": "Claude needs your permission to use Bash"],
        ["kind": "done", "id": "preview-1", "title": "Theme preview: \(name)",
         "body": "This is how a finished session looks. Right-click or use ⋯ to switch themes here; the real cards open their session.",
         "extras": "{\"ask\":\"Use this theme for your pop-ups?\",\"options\":[{\"label\":\"Yes, use it\",\"reply\":true},{\"label\":\"Not now\",\"reply\":true},{\"label\":\"Commit\",\"reply\":false}]}"],
    ]
    for p in sample { stack.add(p, silent: true) }
    stack.toggle("preview-1")
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { NSApp.terminate(nil) }  // previews close themselves
} else if resumeMode {
    if let d = try? Data(contentsOf: URL(fileURLWithPath: handoverPath)),
       let list = try? JSONSerialization.jsonObject(with: d) as? [[String: String]] {
        for p in list { stack.add(p) }
    }
    try? FileManager.default.removeItem(atPath: handoverPath)
    if stack.cards.isEmpty { stack.emptySince = Date() }
} else {
    stack.add(payload)
}
app.run()
