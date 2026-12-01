// Session Popup: stacked cards for Claude Code sessions that are waiting for you.
//
//   session-popup <kind: done|approval> <session-id> <session-name> <message> [url] [extras-json]
//     extras-json: {"ask": "...", "options": [{"label": "...", "reply": true}]}
//   session-popup --preview [theme]      sample cards in a theme (does not touch real cards)
//
// One window holds every card. The first call becomes the host; later calls hand
// their card to it (a distributed notification) and exit.
// - newest card on top, 3 shown, "+N more" shows the rest, "Clear all"
// - one card per session: a repeat replaces it and moves it to the top
// - one click on a card opens that session; ✕ closes the card; ⌄ expands it
// - expanded: the full reply, the session's question and its buttons
// - a reply button opens the session and pastes the answer into its message
//   box (needs Accessibility permission; without it the answer is copied)
// - drag the stack anywhere; its place is remembered
// - cards stay until you click, close or clear them
// - theme from ~/.claude/session-popup/config.json {"theme": "..."}
import AppKit
import ApplicationServices

let fallbackURL = "claude://code/needs-input?source=desktop_action"
let claudeBundle = "com.anthropic.claudefordesktop"
let channel = Notification.Name("io.github.shimul-ak.session-popup.add")
let dataDir = NSHomeDirectory() + "/.claude/session-popup/"
let collapsedCount = 3, cardW: CGFloat = 360, gap: CGFloat = 8
let pad: CGFloat = 14, textX: CGFloat = 44, pillH: CGFloat = 26, margin: CGFloat = 16
let collapsedLines = 2, expandedMaxH: CGFloat = 260

// ---- themes -------------------------------------------------------------------
func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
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
    if let d = try? Data(contentsOf: URL(fileURLWithPath: dataDir + "config.json")),
       let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
       let t = o["theme"] as? String { return t }
    return "claude-auto"
}

func resolveTheme(_ name: String) -> Theme {
    if name == "claude-auto" {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return themes[dark ? "claude-dark" : "claude-light"]!
    }
    return themes[name] ?? themes["claude-light"]!
}

// ---- arguments and hand-off to an existing host --------------------------------
let a = CommandLine.arguments
let previewMode = a.count > 1 && a[1] == "--preview"
var previewTheme: String? = previewMode && a.count > 2 ? a[2] : nil

let payload: [String: String] = previewMode ? [:] : [
    "kind": a.count > 1 ? a[1] : "done",
    "id": a.count > 2 ? a[2] : UUID().uuidString,
    "title": a.count > 3 ? a[3] : "A Claude session finished",
    "body": a.count > 4 ? a[4] : "",
    "url": a.count > 5 ? a[5] : "",
    "extras": a.count > 6 ? a[6] : "",
]
try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
if !previewMode {
    let lockFD = open(dataDir + ".host.lock", O_CREAT | O_RDWR, 0o644)
    if flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
        DistributedNotificationCenter.default().postNotificationName(
            channel, object: nil, userInfo: payload, deliverImmediately: true)
        usleep(150_000)
        exit(0)
    }
}

// ---- host ----------------------------------------------------------------------
struct Option { var label: String; var reply: Bool }
struct Card {
    var id, kind, title, body, url, ask: String
    var options: [Option]
    var added: Date
    var expanded = false
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// A clickable, draggable surface. A press that moves less than 4 points is a
/// click; more than that drags the whole stack. Takes the first click even
/// when the pop-up isn't the active window.
final class Hit: NSView {
    var onClick: (() -> Void)?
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
    override func mouseDown(with event: NSEvent) { downAt = NSEvent.mouseLocation; dragged = false }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        if !dragged && hypot(p.x - downAt.x, p.y - downAt.y) > 4 {
            dragged = true
            window?.performDrag(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) { if !dragged { onClick?() } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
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
    let panel: NSPanel
    let root = FlippedView()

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
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            self?.savePosition()
        }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    @objc func received(_ n: Notification) {
        if let info = n.userInfo as? [String: String] { add(info) }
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
        let now = Date()
        let card = Card(id: p["id"] ?? "", kind: p["kind"] ?? "done", title: p["title"] ?? "",
                        body: p["body"] ?? "", url: p["url"] ?? "", ask: ask, options: options,
                        added: now)
        cards.removeAll { $0.id == card.id }
        cards.insert(card, at: 0)
        emptySince = nil
        if !silent && now.timeIntervalSince(lastSound) > 1.5 {
            NSSound(named: card.kind == "approval" ? "Ping" : "Glass")?.play()
        }
        lastSound = now
        if previewTheme == nil { theme = resolveTheme(currentThemeName()) }  // pick up theme changes
        render()
    }

    func remove(_ id: String) {
        cards.removeAll { $0.id == id }
        if previewMode && cards.isEmpty { NSApp.terminate(nil) }
        render()
    }
    func clearAll() { cards.removeAll(); showAll = false; if previewMode { NSApp.terminate(nil) }; render() }
    func toggle(_ id: String) {
        if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].expanded.toggle(); render() }
    }

    func tick() {
        if cards.isEmpty {
            if emptySince == nil { emptySince = Date() }
            if Date().timeIntervalSince(emptySince!) > 300 { NSApp.terminate(nil) }
            return
        }
        for (field, added) in timeLabels { field.stringValue = ago(added) }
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

        let canExpand = !isApproval
        let title = label(card.title, size: 13, weight: .semibold, color: t.title)
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: textX, y: cy, width: textW - (canExpand ? 80 : 56), height: 18)
        view.addSubview(title)
        let when = label(ago(card.added), size: 11, weight: .regular, color: t.meta)
        when.alignment = .right
        when.frame = NSRect(x: cardW - (canExpand ? 100 : 76), y: cy + 1, width: 34, height: 16)
        view.addSubview(when)
        timeLabels.append((when, card.added))

        func iconButton(_ symbol: String, _ tip: String, x: CGFloat, _ action: @escaping () -> Void) {
            let b = ActionButton()
            b.isBordered = false
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.contentTintColor = t.meta
            b.toolTip = tip
            b.frame = NSRect(x: x, y: cy - 1, width: 22, height: 22)
            b.run = action
            b.target = b
            b.action = #selector(ActionButton.fire)
            view.addSubview(b)
        }
        if canExpand {
            iconButton(card.expanded ? "chevron.up" : "chevron.down",
                       card.expanded ? "Show less" : "Show the full reply", x: cardW - 60) { [weak self] in
                self?.toggle(card.id)
            }
        }
        iconButton("xmark", "Close", x: cardW - 34) { [weak self] in self?.remove(card.id) }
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
                var bx = textX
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
                    if bx + w > cardW - pad, bx > textX { bx = textX; cy += 30 }
                    b.frame = NSRect(x: bx, y: cy, width: w, height: 24)
                    b.toolTip = opt.reply ? "Open the session with this answer in the message box"
                                          : "Open the session to use this button there"
                    b.run = { [weak self] in
                        if opt.reply { self?.answer(card, opt.label) }
                        else { self?.openSession(card); self?.remove(card.id) }
                    }
                    b.target = b
                    b.action = #selector(ActionButton.fire)
                    view.addSubview(b)
                    bx += w + 6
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
        if cards.isEmpty { panel.orderOut(nil); return }

        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let room = screenFrame.height - 2 * margin - pillH - gap
        var y: CGFloat = 0
        var shownCount = 0
        for card in cards {
            if !showAll && shownCount >= collapsedCount { break }
            let v = makeCard(card, y: y)
            if y + v.frame.height > room && shownCount > 0 { break }
            root.addSubview(v)
            y += v.frame.height + gap
            shownCount += 1
        }
        let hidden = cards.count - shownCount

        if cards.count > 1 {
            var x = cardW
            func pillButton(_ text: String, _ action: @escaping () -> Void) {
                let pill = Hit()
                pill.wantsLayer = true
                pill.layer?.backgroundColor = theme.pillFill.cgColor
                pill.layer?.cornerRadius = pillH / 2
                let l = label(text, size: 12, weight: .medium, color: theme.pillText)
                l.sizeToFit()
                let w = l.frame.width + 28
                x -= w
                pill.frame = NSRect(x: x, y: y, width: w, height: pillH)
                l.frame = NSRect(x: 14, y: (pillH - l.frame.height) / 2, width: l.frame.width,
                                 height: l.frame.height)
                pill.addSubview(l)
                pill.onClick = action
                root.addSubview(pill)
                x -= 6
            }
            pillButton("Clear all") { [weak self] in self?.clearAll() }
            if hidden > 0 {
                pillButton("+\(hidden) more waiting") { [weak self] in self?.showAll = true; self?.render() }
            } else if showAll && cards.count > collapsedCount {
                pillButton("Show less") { [weak self] in self?.showAll = false; self?.render() }
            }
            y += pillH
        } else {
            y -= gap
        }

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

        // test aid: SESSION_POPUP_SNAPSHOT=/path.png saves a picture after each change
        if let out = ProcessInfo.processInfo.environment["SESSION_POPUP_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [root] in
                // render the layers into an sRGB image so saved colours match the theme exactly
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                let w = Int(root.bounds.width * scale), h = Int(root.bounds.height * scale)
                guard let layer = root.layer,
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
         "body": "This is how a finished session looks. Click a card to close the preview; the real cards open their session.",
         "extras": "{\"ask\":\"Use this theme for your pop-ups?\",\"options\":[{\"label\":\"Yes, use it\",\"reply\":true},{\"label\":\"Not now\",\"reply\":true},{\"label\":\"Commit\",\"reply\":false}]}"],
    ]
    for p in sample { stack.add(p, silent: true) }
    stack.toggle("preview-1")
    // previews close themselves after a minute
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { NSApp.terminate(nil) }
} else {
    stack.add(payload)
}
app.run()
