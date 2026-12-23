import Foundation
import UIKit

/// Testing a build on a phone nobody is holding. Hypostasis follows Documents/hypostasis-autopilot.txt when it is
/// launched with HYPOSTASIS_AUTOPILOT set, as in
///   xcrun devicectl device process launch -e '{"HYPOSTASIS_AUTOPILOT":"1"}' --device ID BUNDLE
/// or, for a launch by hand (a locked phone driven through iPhone Mirroring), once: at launch
/// Documents/hypostasis-autopilot-once.txt is renamed to hypostasis-autopilot.txt and followed, so the next
/// launch runs nothing. Put the files there with devicectl device copy to. One command per line,
/// picking up lines added later while it runs:
///   mac [NAME]         start that Mac (the one used last without a name) once JIT is on
///   wait SECONDS
///   type TEXT          typed into the Mac (the log shows only how long it is)
///   key CODE           a Linux key code (28 is Return, 1 is Escape)
///   cmd KEY            KEY (a character, or space) with Command held
///   move X Y, click X Y  the pointer to a spot on the Mac's screen (its pixels), and a click there
///   pointer            where the pointer is now, into the log
///   knob NAME VALUE    a translation knob (core/machine.h)
///   cpus N             the CPUs setting (1-6) for the next Mac started; it stays, so set it back afterwards
///   env NAME [VALUE]   set (or unset) an engine environment setting for the next Mac started
///   balloon MB         ask the Mac for that much of its memory back (HV_BALLOON set), log what it gave
///   snap [NAME]        the Mac's screen (1920x1080) into Documents/NAME.jpg (snap.jpg)
///   log TEXT           a marker in hypostasis.log
///   stop               stop the Mac
///   exit               quit Hypostasis
/// Each command is written to hypostasis.log as it runs, so the log has the timeline.
enum Autopilot {
    private static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    /// Launched for testing: by environment, or by a one-time file (used up here).
    static let enabled: Bool = {
        if ProcessInfo.processInfo.environment["HYPOSTASIS_AUTOPILOT"] != nil { return true }
        let once = docs.appendingPathComponent("hypostasis-autopilot-once.txt"), plan = docs.appendingPathComponent("hypostasis-autopilot.txt")
        guard FileManager.default.fileExists(atPath: once.path) else { return false }
        try? FileManager.default.removeItem(at: plan)
        return (try? FileManager.default.moveItem(at: once, to: plan)) != nil
    }()

    @MainActor static func run(start: @escaping (VirtualMac) -> Void) async {
        guard enabled else { return }
        let url = docs.appendingPathComponent("hypostasis-autopilot.txt")
        HypostasisLog.log("autopilot", "following \(url.lastPathComponent)")
        var done = 0 // lines already run
        while !Task.isCancelled {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            var lines = text.components(separatedBy: "\n")
            lines.removeLast() // only whole lines: the last piece has no newline yet
            if lines.count < done { done = 0 } // a new file
            while done < lines.count, !Task.isCancelled {
                let line = lines[done].trimmingCharacters(in: .whitespaces)
                done += 1
                if line.isEmpty || line.hasPrefix("#") { continue }
                /* What is typed may be a password: the log gets its length only. */
                HypostasisLog.log("autopilot", line.hasPrefix("type ") ? "type (\(line.count - 5) characters)" : line)
                await perform(line, start: start)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    @MainActor private static func perform(_ line: String, start: (VirtualMac) -> Void) async {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "mac":
            for _ in 0..<240 where !JITBootstrap.ready { try? await Task.sleep(nanoseconds: 500_000_000) }
            guard JITBootstrap.ready else { HypostasisLog.log("autopilot", "JIT is not on; not starting a Mac"); return }
            let all: [VirtualMac] = Machines.shared.all
            var mac: VirtualMac?
            if arg.isEmpty {
                mac = all.max { a, b in (a.lastUsed ?? a.added) < (b.lastUsed ?? b.added) }
            } else {
                mac = all.first { $0.name.lowercased() == arg.lowercased() }
            }
            guard let mac else {
                HypostasisLog.log("autopilot", "no Mac called \(arg); there are \(all.map(\.name))")
                return
            }
            start(mac)
        case "wait":
            try? await Task.sleep(nanoseconds: UInt64((Double(arg) ?? 0) * 1e9))
        case "type":
            await Keys.typeSlowly(arg)
        case "key":
            if let code = UInt16(arg) { Keys.press(code) }
        case "move", "click": // guest display pixels: nudged there in small steps, as macOS accelerates big ones
            let xy = arg.split(separator: " ").compactMap { Int32($0) }
            guard xy.count == 2 else { HypostasisLog.log("autopilot", "\(parts[0]) wants X Y"); return }
            var px: Int32 = 0, py: Int32 = 0
            for _ in 0..<1500 {
                guard hypostasis_vm_pointer(&px, &py) == 0 else { break }
                let dx = xy[0] - px, dy = xy[1] - py
                if abs(dx) < 3 && abs(dy) < 3 { break }
                hypostasis_vm_mouse_move(max(-16, min(16, dx)), max(-16, min(16, dy)))
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            if parts[0] == "click" {
                hypostasis_vm_mouse_button(0, 1)
                try? await Task.sleep(nanoseconds: 120_000_000)
                hypostasis_vm_mouse_button(0, 0)
            }
        case "pointer":
            var px: Int32 = 0, py: Int32 = 0
            let rc = hypostasis_vm_pointer(&px, &py)
            HypostasisLog.log("autopilot", "pointer \(rc == 0 ? "at \(px), \(py)" : "not known yet")")
        case "cmd": // "cmd space", "cmd q": the key with Command held
            if let c = arg == "space" ? " " : arg.first { Keys.chord(125, c) }
        case "knob":
            let kv = arg.split(separator: " ")
            if kv.count == 2, let value = Int32(kv[1]) {
                let found = hypostasis_vm_knob(String(kv[0]), value)
                HypostasisLog.log("autopilot", found != 0 ? "knob \(kv[0]) = \(value)" : "no knob \(kv[0]) (or no Mac running)")
            }
        case "snap": // the Mac's screen, full size, into Documents/snap.jpg (or NAME.jpg): "snap", "snap safari"
            let name = arg.isEmpty ? "snap" : arg
            let url = docs.appendingPathComponent("\(name).jpg")
            if let image = MacPreview.capture(width: 1920, height: 1080),
               let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.9), (try? data.write(to: url, options: .atomic)) != nil {
                HypostasisLog.log("autopilot", "snap \(url.lastPathComponent), \(data.count / 1024) KB")
            } else {
                HypostasisLog.log("autopilot", "snap: no screen to read")
            }
        case "cpus": // "cpus 2": the CPU count the next Mac started gets (the CPUs setting, kept: put it back after a test)
            if let n = Int(arg), (1...6).contains(n) {
                UserDefaults.standard.set(n, forKey: "hypostasis.cpus")
                HypostasisLog.log("autopilot", "cpus \(n) for the next start")
            } else {
                HypostasisLog.log("autopilot", "cpus wants 1 to 6")
            }
        case "env": // "env HV_QOS ui": an engine setting read when the next Mac starts (one not in hypostasis-env.txt, which wins)
            let kv = arg.split(separator: " ", maxSplits: 1).map(String.init)
            if kv.count == 2 {
                setenv(kv[0], kv[1], 1)
                HypostasisLog.log("autopilot", "env \(kv[0])=\(kv[1]) for the next start")
            } else if kv.count == 1 {
                unsetenv(kv[0])
                HypostasisLog.log("autopilot", "env \(kv[0]) unset")
            }
        case "balloon": // "balloon 2048": ask the Mac to hand 2 GB of its memory back (needs HV_BALLOON in hypostasis-env.txt)
            let got = hypostasis_vm_balloon(Int(arg) ?? -1)
            HypostasisLog.log("autopilot", got < 0 ? "no balloon (set HV_BALLOON in hypostasis-env.txt)" : "balloon: the Mac has handed over \(got) MB")
        case "tlsamples": // the sample Mac programs into Documents/Mac Apps (Mac apps without macOS)
            guard let dmg = Bundle.main.url(forResource: "tl-samples", withExtension: "dmg") else { HypostasisLog.log("autopilot", "no samples in this build"); break }
            try? FileManager.default.createDirectory(at: MacAppsStore.folder, withIntermediateDirectories: true)
            var err = [CChar](repeating: 0, count: 512)
            let n = hypostasis_tl_import_dmg(dmg.path, MacAppsStore.folder.path, &err, err.count)
            HypostasisLog.log("autopilot", "tlsamples: \(n) copied \(String(cString: err))")
        case "tl": // "tl Hello (C)": run a program from Documents/Mac Apps (or a path) through the translation layer; output to the log
            let url = arg.hasPrefix("/") ? URL(fileURLWithPath: arg) : MacAppsStore.folder.appendingPathComponent(arg)
            guard let app = MacApp(url: url) else { HypostasisLog.log("autopilot", "tl: \(url.path) is not a Mac app or program"); break }
            let out = MacAppsStore.output(for: app)
            let exe = app.executable
            let (rc, why) = await Task.detached { () -> (Int32, String) in
                var err = [CChar](repeating: 0, count: 512)
                let rc = hypostasis_tl_run(exe, out.path, &err, err.count)
                return (rc, String(cString: err))
            }.value
            let text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
            HypostasisLog.log("autopilot", "tl: \(app.name) returned \(rc) \(why)")
            for line in text.prefix(4000).split(separator: "\n").prefix(40) { HypostasisLog.log("tl-out", String(line)) }
        case "log": // already in the log; the wall clock too, to line it up with things measured elsewhere
            HypostasisLog.log("autopilot", String(format: "at %.3f", Date().timeIntervalSince1970))
        case "stop":
            hypostasis_vm_stop()
        case "exit":
            HypostasisLog.log("autopilot", "quitting")
            try? await Task.sleep(nanoseconds: 300_000_000)
            exit(0)
        default:
            HypostasisLog.log("autopilot", "unknown command")
        }
    }
}
