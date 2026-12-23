import Foundation
import CoreGraphics

public struct Element: Equatable, Sendable {
    public var id: Int
    public var role: String        // short: button, field, text, link, row…
    public var label: String
    public var value: String?
    public var secure = false
    public var focused = false
    public var enabled = true
    public var selected = false
    public var frame: CGRect

    public init(id: Int, role: String, label: String, value: String? = nil, secure: Bool = false,
                focused: Bool = false, enabled: Bool = true, selected: Bool = false, frame: CGRect = .zero) {
        self.id = id; self.role = role; self.label = label; self.value = value; self.secure = secure
        self.focused = focused; self.enabled = enabled; self.selected = selected; self.frame = frame
    }

    public var isTextInput: Bool { ["field", "textarea", "search", "combo"].contains(role) }
}

public struct Snapshot: Sendable {
    public var app: String
    public var bundleID: String
    public var window: String
    public var url: String?
    public var elements: [Element]
    public var truncated = false
    public var pngBase64: String?
    /// Screen rectangle the picture covers, and the picture's width in pixels.
    public var imageRect: CGRect = .zero
    public var imageWidth: Double = 0

    public init(app: String, bundleID: String, window: String, url: String? = nil, elements: [Element],
                truncated: Bool = false) {
        self.app = app; self.bundleID = bundleID; self.window = window; self.url = url
        self.elements = elements; self.truncated = truncated
    }

    public func element(_ id: Int) -> Element? { elements.first { $0.id == id } }

    public func describe() -> String {
        var s = "APP: \(app)\nWINDOW: \(Self.clean(window, 80))\n"
        if let url { s += "URL: \(Self.clean(url, 160))\n" }
        for e in elements {
            s += "\(e.id) \(e.role)"
            if !e.label.isEmpty { s += " '\(Self.clean(e.label, 90))'" }
            if e.secure { s += " (password)" }
            else if let v = e.value, !v.isEmpty, v != e.label { s += " = '\(Self.clean(v, e.focused ? 400 : 80))'" }
            if e.focused { s += " [focused]" }
            if e.selected { s += " [on]" }
            if !e.enabled { s += " [disabled]" }
            s += "\n"
        }
        if elements.isEmpty { s += "(no readable elements)\n" }
        if truncated { s += "(more not shown; scroll to see it)\n" }
        return s
    }

    static func clean(_ s: String, _ max: Int) -> String {
        let one = s.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
        return one.count > max ? String(one.prefix(max)) + "…" : one
    }
}
