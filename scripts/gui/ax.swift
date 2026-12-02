// ax <pid> <command> …: reads and sets what the GUI checks need through the accessibility API, aimed at the app with
// that pid (never System Events). Commands:
//   window-frame <name part>             x y w h of the first window whose title contains it
//   set-window-frame <name part> x y w h    moves and sizes the first window whose title contains it
//   window-count                         the app's windows
//   sheet-count <name part>              sheets on the first window whose title contains it
//   press-button <name part> <n>         presses the n-th (1-based) button of that window
//   focused-description                  the AXDescription of the focused element
//   focused-frame <name part>            x y w h of the focused element, from that window's top left (points); nothing when none
//   texts <name part>                    every static text and field placeholder in that window and its sheets
//   press <name part> <label> [n]        presses the n-th (default first) element there whose title or description is the label
//   focus-field <name part> <identifier> puts the keyboard in the field with that accessibility identifier
//   raise <name part>                    brings the first window whose title contains it to the front of the app's
//   set-field <name part> <key> <text>   sets AXValue of a text field there, as Voice Control and other assistive tools
//                                        do, without focusing it; key: its identifier, placeholder or label, or #n
//   field-value <name part> <key>        that field's AXValue
//   enabled <name part> <key>            1 or 0: whether the element with that identifier, title or label is enabled
// Built by scripts/build-gui-tools.sh.
import ApplicationServices
import Foundation

let a = CommandLine.arguments
guard a.count >= 3, let pid = pid_t(a[1]) else { print("usage: ax <pid> <command> …"); exit(2) }
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 3)
func attr(_ e: AXUIElement, _ n: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
func children(_ e: AXUIElement, role: String? = nil) -> [AXUIElement] {
    ((attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).filter { role == nil || (attr($0, kAXRoleAttribute) as? String) == role }
}
func windows() -> [AXUIElement] { (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
func title(_ w: AXUIElement) -> String { (attr(w, kAXTitleAttribute) as? String) ?? "" }
func window(_ part: String, prefix: Bool = false) -> AXUIElement? { windows().first { prefix ? title($0).hasPrefix(part) : title($0).contains(part) } }
func point(_ v: AnyObject?) -> CGPoint { var p = CGPoint.zero; if let v { AXValueGetValue(v as! AXValue, .cgPoint, &p) }; return p }
func size(_ v: AnyObject?) -> CGSize { var s = CGSize.zero; if let v { AXValueGetValue(v as! AXValue, .cgSize, &s) }; return s }

switch a[2] {
case "window-frame":
    guard a.count > 3, let w = window(a[3]) else { exit(1) }
    let p = point(attr(w, kAXPositionAttribute)), s = size(attr(w, kAXSizeAttribute))
    print(Int(p.x), Int(p.y), Int(s.width), Int(s.height))
case "set-window-frame":
    guard a.count > 7, let w = window(a[3]), let x = Double(a[4]), let y = Double(a[5]), let wd = Double(a[6]), let h = Double(a[7]) else { exit(1) }
    var p = CGPoint(x: x, y: y), s = CGSize(width: wd, height: h)
    AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
    AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
case "window-count":
    print(windows().count)
case "sheet-count":
    guard a.count > 3, let w = window(a[3]) else { print(0); exit(0) }
    print(children(w, role: kAXSheetRole).count)
case "press-button":
    guard a.count > 4, let w = window(a[3]), let n = Int(a[4]) else { exit(1) }
    let buttons = children(w, role: kAXButtonRole)
    guard buttons.indices.contains(n - 1) else { exit(1) }
    exit(AXUIElementPerformAction(buttons[n - 1], kAXPressAction as CFString) == .success ? 0 : 1)
case "raise":
    guard a.count > 3, let w = window(a[3]) else { exit(1) }
    exit(AXUIElementPerformAction(w, kAXRaiseAction as CFString) == .success ? 0 : 1)
case "focused-frame":
    // Where the focused element's focus ring and text selection are, in the window's own picture (scripts/accent-shots.sh
    // leaves them out of the scan for the user's colour, which they keep).
    guard a.count > 3, let w = window(a[3]), let f = attr(app, kAXFocusedUIElementAttribute) else { exit(0) }
    let e = f as! AXUIElement
    let wp = point(attr(w, kAXPositionAttribute)), ep = point(attr(e, kAXPositionAttribute)), es = size(attr(e, kAXSizeAttribute))
    guard es.width > 0, es.height > 0 else { exit(0) }
    print(Int(ep.x - wp.x), Int(ep.y - wp.y), Int(es.width), Int(es.height))
case "focused-description":
    guard let f = attr(app, kAXFocusedUIElementAttribute) else { exit(1) }
    print((attr(f as! AXUIElement, kAXDescriptionAttribute) as? String) ?? "")
case "texts":
    // Every static text's value and every field's placeholder in the window, its sheets included, one a line.
    guard a.count > 3, let w = window(a[3]) else { exit(1) }
    var lines: [String] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
        guard depth < 40 else { return }
        let role = (attr(e, kAXRoleAttribute) as? String) ?? ""
        if role == kAXStaticTextRole, let v = attr(e, kAXValueAttribute) as? String, !v.isEmpty { lines.append(v) }
        if role == kAXTextFieldRole, let p = attr(e, kAXPlaceholderValueAttribute) as? String, !p.isEmpty { lines.append("[field] " + p) }
        for c in children(e) { walk(c, depth + 1) }
    }
    walk(w, 0)
    print(lines.joined(separator: "\n"))
case "press":
    // press <name part> <label> [n]: presses the n-th (1-based, default the first) element in the window (sheets and
    // toolbar included) whose title or description is the label.
    guard a.count > 4, let w = window(a[3]) else { exit(1) }
    var found: [AXUIElement] = []
    func find(_ e: AXUIElement, _ depth: Int) {
        guard depth < 40 else { return }
        if (attr(e, kAXTitleAttribute) as? String) == a[4] || (attr(e, kAXDescriptionAttribute) as? String) == a[4] { found.append(e) }
        for c in children(e) { find(c, depth + 1) }
    }
    find(w, 0)
    let n = a.count > 5 ? (Int(a[5]) ?? 1) : 1
    guard found.indices.contains(n - 1) else { exit(1) }
    let e = found[n - 1]
    exit(AXUIElementPerformAction(e, kAXPressAction as CFString) == .success ? 0 : 1)
case "focus-field":
    // focus-field <name part> <identifier>: puts the keyboard in the field with that accessibility identifier.
    guard a.count > 4, let w = window(a[3]) else { exit(1) }
    func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
        guard depth < 40 else { return nil }
        if (attr(e, kAXIdentifierAttribute) as? String) == a[4] { return e }
        for c in children(e) { if let f = find(c, depth + 1) { return f } }
        return nil
    }
    guard let e = find(w, 0) else { exit(1) }
    exit(AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success ? 0 : 1)
case "set-field", "field-value", "enabled":
    // Fields and sheets included, found by identifier, placeholder, title or label, or the n-th text field (#n).
    guard a.count > 4, let w = window(a[3]) else { exit(1) }
    let key = a[4], fieldsOnly = a[2] != "enabled"
    var fields: [AXUIElement] = [], named: [AXUIElement] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
        guard depth < 40 else { return }
        let role = (attr(e, kAXRoleAttribute) as? String) ?? ""
        let isField = role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole
        if isField { fields.append(e) }
        if !fieldsOnly || isField {
            let names = [kAXIdentifierAttribute, kAXPlaceholderValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].compactMap { attr(e, $0) as? String }
            if names.contains(key) { named.append(e) }
        }
        for c in children(e) { walk(c, depth + 1) }
    }
    walk(w, 0)
    let found: AXUIElement?
    if fieldsOnly, key.hasPrefix("#"), let n = Int(key.dropFirst()) { found = fields.indices.contains(n - 1) ? fields[n - 1] : nil } else { found = named.first }
    guard let e = found else { print("ax: no element \(key)"); exit(1) }
    switch a[2] {
    case "set-field":
        guard a.count > 5 else { exit(2) }
        let r = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, a[5] as CFString)
        exit(r == .success ? 0 : 1)
    case "field-value":
        print((attr(e, kAXValueAttribute) as? String) ?? "")
    default:
        print((attr(e, kAXEnabledAttribute) as? Bool) == true ? 1 : 0)
    }
default:
    print("ax: unknown command \(a[2])"); exit(2)
}
