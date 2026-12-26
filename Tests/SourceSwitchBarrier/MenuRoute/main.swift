import AppKit

var checks = 0
func check(_ value: Bool, _ message: String) {
    checks += 1
    if !value { fputs("FAIL: \(message)\n", stderr); exit(1) }
}

let app = ["front", "secure", "trusted", "post"]
let element = ["AXFocusedWindow", "field", "fieldOwner", "windowOwner", "AXRole", "AXSubrole"]
let pair: [String] = app + element + app
let clock = ["source", "uptime"]
let normal = attempt()
check(normal.answers == ["start:0:true", "wait:0:true", "confirm:0:false", "recipient:true"] && normal.refusal == 0,
      "normal switch completes without a recorded failure")
// The leading source read belongs to the notification callback.
let order: [[String]] = [app, pair, ["uptime", "menu"], app, clock, ["source"], app, clock, pair, clock, pair]
check(normal.calls == Array(order.joined()), "check order is unchanged: \(normal.calls)")

let expected: [String: [Int]] = [
    "front": [100, 200, 300], "secure": [400], "trusted": [500], "post": [600],
    "AXFocusedWindow": [705, 1500], "field": [800, 1600], "fieldOwner": [900, 900], "windowOwner": [1000, 1000],
    "AXRole": [1105, 1100], "AXSubrole": [1205, 1200], "uptime": [1700], "source": [1800]
]
var seen = Set<Int>()
for (offset, name) in normal.calls.enumerated() {
    for (variant, code) in (expected[name] ?? []).enumerated() {
        let result = attempt(failing: offset + 1, variant: variant)
        // The first clock read sets the deadline. Later reads test it.
        // A notification read that disagrees leaves the switch waiting.
        if !result.failed {
            check(name == "uptime" || name == "source", "\(name) \(offset) must fail")
            check(result.refusal == 0, "waiting is not a failure")
            continue
        }
        check(result.refusal == code, "\(name) \(offset) variant \(variant): \(result.refusal) is not \(code)")
        seen.insert(code)
    }
}
check(seen == Set(expected.values.joined()), "every system check has its own code")

for status in Int32(1)...11 {
    let result = attempt(menuStatus: status)
    check(result.answers == ["start:-50:true"] && result.refusal == 1900 + Int(status), "menu status \(status) kept")
}
check(attempt(menuStatus: 200).refusal == 1999, "unknown menu status stays in range")
check(attempt(menuStarts: false).refusal == 1900, "menu success without a start time")
check(attempt(target: english).refusal == 1300, "different target")
check(attempt(field: stranger).refusal == 1400, "different bound field")
print("PASS: menu switch failure codes \(checks) checks")
