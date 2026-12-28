// Does Zoom's (or Teams') desktop app show, through macOS Accessibility, who is in a call and who is speaking?
// Only looks: it clicks nothing and sends nothing (Teams is asked to describe its page). Join a Zoom call with someone, then run
//
//   swift scripts/dev/zoom-probe.swift            60 seconds of Zoom
//   swift scripts/dev/zoom-probe.swift 60 com.microsoft.teams2   Teams
//
// It writes ~/Desktop/zoom-probe.txt: every labelled element once, then each change with its time.
// Text over 80 characters (chat, captions) is left out. The file has people's names: delete it after.
// The terminal it runs from needs Accessibility permission.
import AppKit
import ApplicationServices

let args = CommandLine.arguments
let seconds = args.count > 1 ? Double(args[1]) ?? 60 : 60
let bundleID = args.count > 2 ? args[2] : "us.zoom.xos"
let output = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/zoom-probe.txt")

func fail(_ message: String) -> Never { print(message); exit(1) }
guard AXIsProcessTrusted() else {
    fail("Allow this terminal in System Settings → Privacy & Security → Accessibility, then run it again.")
}
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
    fail("\(bundleID) isn't running. Join a call first.")
}

let root = AXUIElementCreateApplication(app.processIdentifier)
AXUIElementSetMessagingTimeout(root, 1)
if bundleID.hasPrefix("com.microsoft.teams") {
    AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    Thread.sleep(forTimeInterval: 2)
}
let labels = ["AXTitle", "AXDescription", "AXValue", "AXHelp", "AXIdentifier", "AXDOMClassList"]
let wanted = (["AXRole", "AXSubrole"] + labels + ["AXChildren"]) as CFArray

/// Every labelled element of the app's windows, keyed by where it sits.
func snapshot() -> [(path: String, line: String)] {
    var found: [(path: String, line: String)] = []
    var visited = 0
    func walk(_ element: AXUIElement, _ path: String, _ depth: Int) {
        visited += 1
        guard visited < 6000, depth < 40 else { return }
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, wanted, AXCopyMultipleAttributeOptions(), &raw) == .success,
              let values = raw as? [AnyObject], values.count == labels.count + 3 else { return }
        let role = [values[0] as? String, values[1] as? String].compactMap { $0 }.joined(separator: "/")
        let texts = labels.enumerated().compactMap { index, name -> String? in
            let value = values[index + 2]
            let text = (value as? String) ?? (value as? [String])?.first { $0 == "vdi-frame-occlusion" } ?? (CFGetTypeID(value) == CFNumberGetTypeID() ? "\(value)" : "")
            let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            guard !flat.isEmpty else { return nil }
            return "\(name.dropFirst(2))=\(flat.count > 80 ? "<\(flat.count) characters>" : flat)"
        }
        if !texts.isEmpty { found.append((path, "\(role)  \(texts.joined(separator: " | "))")) }
        for (index, child) in ((values.last as? [AXUIElement]) ?? []).enumerated() {
            walk(child, "\(path).\(index)", depth + 1)
        }
    }
    var windows: CFTypeRef?
    AXUIElementCopyAttributeValue(root, "AXWindows" as CFString, &windows)
    for (index, window) in ((windows as? [AXUIElement]) ?? []).enumerated() { walk(window, "w\(index)", 0) }
    return found
}

let version = app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String } ?? "?"
var lines = ["\(bundleID) \(version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", "", "== At the start"]
let start = Date()
var last = snapshot()
let firstTook = Date().timeIntervalSince(start)
lines += last.map { "\($0.path)  \($0.line)" }
lines += ["", "== Changes"]
print("Watching \(bundleID) for \(Int(seconds)) s: \(last.count) labelled elements. Let each person speak in turn.")
var changes = 0, rounds = 1
while Date().timeIntervalSince(start) < seconds {
    Thread.sleep(forTimeInterval: 0.25)
    let now = snapshot()
    let stamp = String(format: "%6.2f s", Date().timeIntervalSince(start))
    let before = Dictionary(last.map { ($0.path, $0.line) }, uniquingKeysWith: { a, _ in a })
    let after = Dictionary(now.map { ($0.path, $0.line) }, uniquingKeysWith: { a, _ in a })
    for (path, line) in now where before[path] != line { lines.append("\(stamp)  + \(path)  \(line)"); changes += 1 }
    for (path, line) in last where after[path] == nil { lines.append("\(stamp)  - \(path)  \(line)"); changes += 1 }
    last = now
    rounds += 1
}
lines.append(String(format: "\n%d looks, the first took %.0f ms, %d changes", rounds, firstTook * 1000, changes))
do { try lines.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8) }
catch { fail("Couldn't write \(output.path): \(error.localizedDescription)") }
print("Done: \(output.path) (\(rounds) looks, \(changes) changes)")
