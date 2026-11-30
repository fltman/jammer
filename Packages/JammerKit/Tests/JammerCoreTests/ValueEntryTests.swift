import Foundation
import Testing
@testable import JammerCore

@Suite("Values typed beside a slider")
struct ValueEntryTests {
    @Test("A level as people write it: comma or point, the typographic minus, the unit; kept in range")
    func decibels() {
        #expect(ValueEntry.decibels("-3") == -3)
        #expect(ValueEntry.decibels("−3,5 dB") == -3.5)
        #expect(ValueEntry.decibels("+2") == 2)
        #expect(ValueEntry.decibels("40") == 12)
        #expect(ValueEntry.decibels("loud") == nil)
    }

    @Test("A pan: negative or L/V is left, R/H is right, C/M the middle, in percent")
    func pan() {
        #expect(ValueEntry.pan("-30") == -0.3)
        #expect(ValueEntry.pan("L 30") == -0.3 && ValueEntry.pan("V30") == -0.3)
        #expect(ValueEntry.pan("R 25") == 0.25 && ValueEntry.pan("H 25") == 0.25)
        #expect(ValueEntry.pan("C") == 0 && ValueEntry.pan("Mitten") == 0)
        #expect(ValueEntry.pan("150") == 1)
        #expect(ValueEntry.pan("x") == nil)
    }

    @Test("A dialog's number field steps with the arrows: one step, ten with shift, within its range, rounded to the step, from what was typed in either language")
    func stepping() {
        #expect(ValueEntry.stepped("0.3", steps: 1, step: 0.05, range: 0.02...2) == 0.35)
        #expect(ValueEntry.stepped("0,3", steps: -10, step: 0.05, range: 0.02...2) == 0.02, "ten down, held at the range's end")
        #expect(ValueEntry.stepped("1.98", steps: 1, step: 0.05, range: 0.02...2) == 2)
        #expect(ValueEntry.stepped("40", steps: 1, step: 5, range: 0...95) == 45)
        #expect(ValueEntry.stepped("93", steps: 1, step: 5, range: 0...95) == 95)
        #expect(ValueEntry.stepped("−1", steps: -1, step: 0.1, range: -20...0) == -1.1)
        #expect(ValueEntry.stepped("", steps: 1, step: 5, range: 0...95) == 5, "an empty field starts from zero")
        #expect(ValueEntry.stepped("abc", steps: -1, step: 0.1, range: -20...0) == -0.1)
        #expect(ValueEntry.shown(0.35, step: 0.05) == "0.35" && ValueEntry.shown(45, step: 5) == "45" && ValueEntry.shown(-1.1, step: 0.1, decimalMark: ",") == "-1,1")
    }
}
