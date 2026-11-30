import AppKit
import JammerCore

/// ↑ and ↓ in a dialog's number field step its value, ⇧ ten steps at a time, within the field's range (COMFORT 17: a
/// number field takes typing and the arrow keys). The value is read and shown by ValueEntry, so "0,3" and "0.3" both
/// step, and the field shows the user's decimal mark. A dialog keeps its stepper as long as it is open.
@MainActor
final class NumberStepper: NSObject, NSTextFieldDelegate {
    private var fields: [ObjectIdentifier: (step: Double, range: ClosedRange<Double>)] = [:]

    func attach(_ field: NSTextField, step: Double, range: ClosedRange<Double>) {
        fields[ObjectIdentifier(field)] = (step, range)
        field.delegate = self
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let field = control as? NSTextField, let f = fields[ObjectIdentifier(field)] else { return false }
        let steps: Int
        switch selector {
        case #selector(NSResponder.moveUp(_:)): steps = 1
        case #selector(NSResponder.moveDown(_:)): steps = -1
        case #selector(NSResponder.moveUpAndModifySelection(_:)): steps = 10
        case #selector(NSResponder.moveDownAndModifySelection(_:)): steps = -10
        default: return false
        }
        let v = ValueEntry.stepped(textView.string, steps: steps, step: f.step, range: f.range)
        textView.string = ValueEntry.shown(v, step: f.step, decimalMark: Locale.current.decimalSeparator == "," ? "," : ".")
        textView.selectAll(nil)
        return true
    }
}
