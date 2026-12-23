import AppKit
import ApplicationServices
import WingmanCore

/// Thin helpers over the Accessibility C API.
extension AXUIElement {
    func get(_ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, name as CFString, &v) == .success ? v : nil
    }
    func string(_ name: String) -> String? { get(name) as? String }
    func element(_ name: String) -> AXUIElement? {
        guard let v = get(name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    func elements(_ name: String) -> [AXUIElement] { get(name) as? [AXUIElement] ?? [] }
    /// One round trip for many attributes; a trip per attribute is what makes screen readers slow.
    func many(_ names: [String]) -> [CFTypeRef?] {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(self, names as CFArray, [], &out) == .success, let a = out as? [CFTypeRef] else {
            return Array(repeating: nil, count: names.count)
        }
        return a.map { v in
            if CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetType(v as! AXValue) == .axError { return nil }
            return v is NSNull ? nil : v
        }
    }
    var pid: pid_t { var p: pid_t = 0; AXUIElementGetPid(self, &p); return p }
    var actions: [String] { var n: CFArray?; AXUIElementCopyActionNames(self, &n); return n as? [String] ?? [] }
    var frame: CGRect? { AX.rect(get("AXPosition"), get("AXSize")) }
}

enum AX {
    static func rect(_ p: CFTypeRef?, _ s: CFTypeRef?) -> CGRect? {
        guard let p, let s, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var o = CGPoint.zero, z = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &o), AXValueGetValue(s as! AXValue, .cgSize, &z) else { return nil }
        return CGRect(origin: o, size: z)
    }

    static let attributes = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue", "AXPosition", "AXSize",
                             "AXEnabled", "AXFocused", "AXSelected", "AXPlaceholderValue", "AXHelp", "AXHidden", "AXTitleUIElement", "AXIdentifier"]

    /// Reads one element. `deep` also looks inside for a name, as rows and icon buttons often have none of their own.
    static func read(_ e: AXUIElement, id: Int = 0, deep: Bool = true) -> Element {
        make(e, e.many(attributes), id: id, deep: deep)
    }

    static func make(_ e: AXUIElement, _ v: [CFTypeRef?], id: Int, deep: Bool) -> Element {
        let axRole = v[0] as? String ?? "", sub = v[1] as? String ?? ""
        let title = v[2] as? String ?? "", desc = v[3] as? String ?? "", place = v[10] as? String ?? "", help = v[11] as? String ?? ""
        let role = shortRole(axRole, sub)
        let secure = sub == "AXSecureTextField"
        var value: String?
        if !secure {
            if let s = v[4] as? String { value = String(s.prefix(2000)) }
            else if let n = v[4] as? NSNumber, !["checkbox", "switch", "radio", "button"].contains(role) { value = n.stringValue }
        }
        var label = [title, desc].first { !$0.isEmpty } ?? ""
        if label.isEmpty, let t = v[13], CFGetTypeID(t) == AXUIElementGetTypeID() {
            let t = t as! AXUIElement
            label = t.string("AXValue") ?? t.string("AXTitle") ?? ""
        }
        let isText = ["field", "textarea", "search", "combo"].contains(role)
        if label.isEmpty { label = place }
        if label.isEmpty, role == "text", let value { label = value }
        if label.isEmpty { label = help }
        if label.isEmpty, deep, !isText { label = innerText(e) }
        var on = (v[9] as? NSNumber)?.boolValue ?? false
        if ["checkbox", "switch", "radio"].contains(role) { on = (v[4] as? NSNumber)?.intValue == 1 }
        return Element(id: id, role: role, label: label, value: value, secure: secure,
                       focused: (v[8] as? NSNumber)?.boolValue ?? false, enabled: (v[7] as? NSNumber)?.boolValue ?? true,
                       selected: on, frame: rect(v[5], v[6]) ?? .zero)
    }

    /// Up to a few words of text from inside an element. Icon names only count when there is no text.
    static func innerText(_ root: AXUIElement) -> String {
        var parts: [String] = [], icons: [String] = [], queue = [root], seen = 0
        while !queue.isEmpty, seen < 14, parts.count < 4 {
            let e = queue.removeFirst(); seen += 1
            let v = e.many(["AXRole", "AXValue", "AXTitle", "AXDescription", "AXChildren"])
            if seen > 1 {
                let t = [v[1] as? String, v[2] as? String, v[3] as? String].compactMap { $0 }.first { !$0.isEmpty }
                if let t, !parts.contains(t) {
                    if v[0] as? String == "AXImage" { icons.append(String(t.prefix(80))) } else { parts.append(String(t.prefix(80))) }
                }
            }
            queue += (v[4] as? [AXUIElement] ?? []).prefix(8)
        }
        return (parts.isEmpty ? Array(icons.prefix(1)) : parts).joined(separator: ", ")
    }

    static func shortRole(_ r: String, _ sub: String) -> String {
        switch (r, sub) {
        case (_, "AXSearchField"): return "search"
        case (_, "AXSwitch"), (_, "AXToggle"): return "switch"
        case (_, "AXCloseButton"): return "button"
        case ("AXTextField", _): return "field"
        case ("AXTextArea", _): return "textarea"
        case ("AXComboBox", _): return "combo"
        case ("AXStaticText", _), ("AXHeading", _): return "text"
        case ("AXPopUpButton", _), ("AXMenuButton", _): return "popup"
        case ("AXRadioButton", _): return "radio"
        case ("AXCheckBox", _): return "checkbox"
        case ("AXMenuItem", _), ("AXMenuBarItem", _): return "menuitem"
        case ("AXDisclosureTriangle", _): return "button"
        default: return r.hasPrefix("AX") ? r.dropFirst(2).lowercased() : (r.isEmpty ? "unknown" : r.lowercased())
        }
    }
}

/// Lists what is visible in the front app's window, within a time budget.
struct ScreenReader {
    static let interactive: Set<String> = ["button", "field", "textarea", "search", "combo", "popup", "radio", "checkbox", "switch",
                                           "menuitem", "link", "slider", "incrementor", "tab", "colorwell", "datefield"]
    static let skip: Set<String> = ["scrollbar", "menubar", "splitter", "ruler", "growarea", "valueindicator", "busyindicator"]
    var limit = 260
    var budget: TimeInterval = 0.45

    struct Result { var snapshot: Snapshot; var refs: [Int: AXUIElement] }

    func read(_ app: NSRunningApplication) -> Result {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.6)
        let name = app.localizedName ?? "", bundle = app.bundleIdentifier ?? ""
        let window = root.element("AXFocusedWindow") ?? root.element("AXMainWindow") ?? root.elements("AXWindows").first
        var walk = Walk(limit: limit, deadline: Date().addingTimeInterval(budget))
        // An open menu or pop-up covers the window, so it comes first.
        for m in openMenus(root) { walk.visit(m, clip: .infinite, depth: 0) }
        if let window {
            let clip = window.frame ?? .infinite
            let sheets = window.elements("AXSheets")
            for s in sheets { walk.visit(s, clip: .infinite, depth: 0) }
            if sheets.isEmpty { walk.visit(window, clip: clip, depth: 0) }
        }
        var snap = Snapshot(app: name, bundleID: bundle, window: window?.string("AXTitle") ?? "(no window)", url: walk.url,
                            elements: walk.found, truncated: walk.cut)
        // The focused element matters most for typing, so make sure it is flagged.
        if let f = root.element("AXFocusedUIElement"), !snap.elements.contains(where: \.focused) {
            if let i = walk.refs.first(where: { CFEqual($0.value, f) })?.key, let n = snap.elements.firstIndex(where: { $0.id == i }) {
                snap.elements[n].focused = true
            }
        }
        return Result(snapshot: snap, refs: walk.refs)
    }

    private func openMenus(_ root: AXUIElement) -> [AXUIElement] {
        var out: [AXUIElement] = root.elements("AXChildren").filter { $0.string("AXRole") == "AXMenu" }
        if let f = root.element("AXFocusedUIElement"), f.string("AXRole") == "AXMenu" { out.append(f) }
        return out
    }

    private struct Walk {
        let limit: Int, deadline: Date
        var found: [Element] = [], refs: [Int: AXUIElement] = [:], url: String?, cut = false, lastText = ""

        init(limit: Int, deadline: Date) { self.limit = limit; self.deadline = deadline }

        mutating func visit(_ e: AXUIElement, clip: CGRect, depth: Int) {
            guard depth < 45 else { return }
            guard found.count < limit, Date() < deadline else { cut = true; return }
            let v = e.many(AX.attributes + ["AXVisibleRows", "AXVisibleChildren", "AXChildren", "AXURL"])
            if (v[12] as? NSNumber)?.boolValue == true { return }
            let role = AX.shortRole(v[0] as? String ?? "", v[1] as? String ?? "")
            if skip.contains(role) { return }
            let frame = AX.rect(v[5], v[6])
            var inner = clip
            if let frame, frame.width > 0, frame.height > 0 {
                let seen = frame.intersection(clip)
                // Off-screen content is dropped, except plain containers that report odd sizes.
                if seen.isNull || seen.width < 2 || seen.height < 2 { if role != "group" && role != "webarea" { return } }
                else if ["scrollarea", "webarea", "window"].contains(role) { inner = seen }
            }
            if role == "webarea", url == nil { url = (v[18] as? URL)?.absoluteString ?? (v[18] as? String) }

            let own = AX.make(e, v, id: found.count + 1, deep: ScreenReader.interactive.contains(role) || role == "row")
            var descend = true
            if ScreenReader.interactive.contains(role) {
                add(own, e); descend = role == "combo" || role == "tab"
                if role == "link" || role == "button" { lastText = own.label }
            } else if role == "row" || role == "cell" && depth > 0 && own.label.count > 1 {
                add(own, e); lastText = own.label
                // Rows still hold their own buttons.
                for c in (v[17] as? [AXUIElement] ?? []) { controls(in: c, depth: 0) }
                descend = false
            } else if role == "text" {
                if own.label.count > 1, own.label != lastText { add(own, e); lastText = own.label }
                descend = false
            } else if role == "image" {
                if own.label.count > 1, e.actions.contains("AXPress") { add(own, e) }
            }
            guard descend else { return }
            let kids = (v[15] as? [AXUIElement]).flatMap { $0.isEmpty ? nil : $0 } ?? (role == "list" || role == "outline" || role == "table"
                ? (v[16] as? [AXUIElement]).flatMap { $0.isEmpty ? nil : $0 } : nil) ?? v[17] as? [AXUIElement] ?? []
            for k in kids { visit(k, clip: inner, depth: depth + 1) }
        }

        private mutating func controls(in e: AXUIElement, depth: Int) {
            guard depth < 4, found.count < limit, Date() < deadline else { return }
            let v = e.many(["AXRole", "AXSubrole", "AXChildren"])
            if ["button", "checkbox", "switch", "popup", "field"].contains(AX.shortRole(v[0] as? String ?? "", v[1] as? String ?? "")) {
                add(AX.read(e, id: found.count + 1), e); return
            }
            for c in (v[2] as? [AXUIElement] ?? []).prefix(12) { controls(in: c, depth: depth + 1) }
        }

        private mutating func add(_ el: Element, _ e: AXUIElement) { found.append(el); refs[el.id] = e }
    }
}
