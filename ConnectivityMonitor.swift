// ConnectivityMonitor — menu bar internet connectivity monitor for macOS
//
// Layered checks every 10s:
//   ping 1.1.1.1  -> raw IP connectivity
//   DNS resolve   -> resolver health
//   HTTPS request -> real-world reachability
//
// Menu bar icon (shape-coded, not color-coded): ✓ up (HTTP works)  ⚠ degraded (IP works, web doesn't)  ✕ down
// Outage transitions are appended to ~/Library/Logs/connectivity-monitor.log
//
// Build:  swiftc -O ConnectivityMonitor.swift -o connectivity-monitor
// Run:    ./connectivity-monitor              menu bar app (Ctrl+C or Quit to stop)
//         ./connectivity-monitor --check-once single check printed to stdout

import AppKit
import Foundation

// MARK: - Checks

struct CheckResult {
    let ok: Bool
    let detail: String
}

struct CheckSet {
    let ping: CheckResult
    let dns: CheckResult
    let http: CheckResult

    var status: OverallStatus {
        if http.ok { return .up }
        if ping.ok || dns.ok { return .degraded }
        return .down
    }

    var summary: String {
        func f(_ name: String, _ r: CheckResult) -> String {
            "\(name) \(r.ok ? "ok" : "FAIL")(\(r.detail))"
        }
        return [f("ping", ping), f("dns", dns), f("http", http)].joined(separator: " ")
    }
}

enum OverallStatus: String {
    case up = "UP"
    case degraded = "DEGRADED"
    case down = "DOWN"

    // Shape-coded (not color-coded) so states are distinguishable regardless of color vision.
    var icon: String {
        switch self {
        case .up: return "✓"
        case .degraded: return "⚠︎"
        case .down: return "✕"
        }
    }
}

enum Checker {
    static let pingHost = "1.1.1.1"
    static let dnsName = "example.com"
    static let httpURL = URL(string: "https://www.gstatic.com/generate_204")!

    static func runAll() -> CheckSet {
        let group = DispatchGroup()
        var ping = CheckResult(ok: false, detail: "-")
        var dns = CheckResult(ok: false, detail: "-")
        var http = CheckResult(ok: false, detail: "-")
        let q = DispatchQueue.global(qos: .utility)
        group.enter(); q.async { ping = Checker.ping(host: pingHost); group.leave() }
        group.enter(); q.async { dns = Checker.dns(name: dnsName); group.leave() }
        group.enter(); q.async { http = Checker.http(url: httpURL); group.leave() }
        group.wait()
        return CheckSet(ping: ping, dns: dns, http: http)
    }

    static func ping(host: String) -> CheckResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/ping")
        p.arguments = ["-c", "1", "-W", "2000", "-t", "3", host]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        let start = Date()
        do { try p.run() } catch { return CheckResult(ok: false, detail: "ping unavailable") }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return CheckResult(ok: false, detail: "no reply") }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if let range = text.range(of: #"time=([\d.]+) ms"#, options: .regularExpression) {
            let ms = text[range].dropFirst(5).dropLast(3)
            return CheckResult(ok: true, detail: "\(ms) ms")
        }
        return CheckResult(ok: true, detail: "\(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }

    static func dns(name: String) -> CheckResult {
        var hints = addrinfo(
            ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
            ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        let start = Date()
        let rc = getaddrinfo(name, nil, &hints, &res)
        if let res { freeaddrinfo(res) }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        return rc == 0
            ? CheckResult(ok: true, detail: "\(ms) ms")
            : CheckResult(ok: false, detail: "resolve failed")
    }

    static func http(url: URL) -> CheckResult {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 5
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let sem = DispatchSemaphore(value: 0)
        var result = CheckResult(ok: false, detail: "timeout")
        let start = Date()
        session.dataTask(with: url) { _, resp, err in
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if err == nil, let code = (resp as? HTTPURLResponse)?.statusCode, (200...299).contains(code) {
                result = CheckResult(ok: true, detail: "\(ms) ms")
            } else if let code = (resp as? HTTPURLResponse)?.statusCode {
                result = CheckResult(ok: false, detail: "HTTP \(code)")
            } else {
                result = CheckResult(ok: false, detail: "unreachable")
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 7)
        return result
    }
}

// MARK: - Logging

final class OutageLog {
    static let path = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Logs/connectivity-monitor.log")

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    func append(_ line: String) {
        let entry = "\(formatter.string(from: Date()))  \(line)\n"
        if !FileManager.default.fileExists(atPath: Self.path) {
            FileManager.default.createFile(atPath: Self.path, contents: nil)
        }
        if let handle = FileHandle(forWritingAtPath: Self.path) {
            handle.seekToEndOfFile()
            handle.write(entry.data(using: .utf8)!)
            handle.closeFile()
        }
    }
}

// MARK: - Duration formatting

func formatDuration(_ interval: TimeInterval) -> String {
    let s = Int(interval)
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m \(s % 60)s" }
    return "\(s / 3600)h \((s % 3600) / 60)m"
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let checkInterval: TimeInterval = 10
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private let log = OutageLog()

    private var currentStatus: OverallStatus?
    private var statusSince = Date()
    private let launchedAt = Date()
    private var outageCount = 0
    private var totalDownTime: TimeInterval = 0

    private let heartbeatInterval: TimeInterval = 3600
    private var lastHeartbeat = Date()
    private var checksSinceHeartbeat = 0
    private var outagesSinceHeartbeat = 0

    private let pingItem = NSMenuItem(title: "Ping: —", action: nil, keyEquivalent: "")
    private let dnsItem = NSMenuItem(title: "DNS: —", action: nil, keyEquivalent: "")
    private let httpItem = NSMenuItem(title: "HTTP: —", action: nil, keyEquivalent: "")
    private let statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    private let outageLine = NSMenuItem(title: "Outages: 0", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "…"

        let menu = NSMenu()
        menu.addItem(statusLine)
        menu.addItem(outageLine)
        menu.addItem(.separator())
        menu.addItem(pingItem)
        menu.addItem(dnsItem)
        menu.addItem(httpItem)
        menu.addItem(.separator())
        let openLog = NSMenuItem(title: "Open Log", action: #selector(openLogFile), keyEquivalent: "l")
        openLog.target = self
        menu.addItem(openLog)
        let quit = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu

        log.append("--- monitor started (interval \(Int(checkInterval))s) ---")

        timer = Timer.scheduledTimer(withTimeInterval: checkInterval, repeats: true) { [weak self] _ in
            self?.runCheckCycle()
        }
        runCheckCycle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        log.append("--- monitor stopped (ran \(formatDuration(Date().timeIntervalSince(launchedAt))), \(outageCount) outages, \(formatDuration(totalDownTime)) down) ---")
    }

    private func runCheckCycle() {
        DispatchQueue.global(qos: .utility).async {
            let checks = Checker.runAll()
            DispatchQueue.main.async { self.apply(checks) }
        }
    }

    private func apply(_ checks: CheckSet) {
        let newStatus = checks.status
        checksSinceHeartbeat += 1

        if newStatus != currentStatus {
            let now = Date()
            if let old = currentStatus {
                let held = now.timeIntervalSince(statusSince)
                if old != .up { totalDownTime += held }
                if old == .up && newStatus != .up {
                    outageCount += 1
                    outagesSinceHeartbeat += 1
                }
                log.append("\(newStatus.rawValue)  [\(checks.summary)]  — was \(old.rawValue) for \(formatDuration(held))")
            } else {
                log.append("\(newStatus.rawValue)  [\(checks.summary)]")
            }
            currentStatus = newStatus
            statusSince = now
        }

        if Date().timeIntervalSince(lastHeartbeat) >= heartbeatInterval {
            log.append("heartbeat: still \(newStatus.rawValue)  (\(checksSinceHeartbeat) checks, \(outagesSinceHeartbeat) outages in last \(formatDuration(Date().timeIntervalSince(lastHeartbeat))))")
            lastHeartbeat = Date()
            checksSinceHeartbeat = 0
            outagesSinceHeartbeat = 0
        }

        statusItem.button?.title = newStatus.icon
        statusLine.title = "\(newStatus.rawValue) for \(formatDuration(Date().timeIntervalSince(statusSince)))"
        outageLine.title = "Outages: \(outageCount) (total \(formatDuration(totalDownTime)) down)"
        pingItem.title = "Ping \(Checker.pingHost): \(checks.ping.detail)"
        dnsItem.title = "DNS \(Checker.dnsName): \(checks.dns.detail)"
        httpItem.title = "HTTP gstatic: \(checks.http.detail)"
    }

    @objc private func openLogFile() {
        NSWorkspace.shared.open(URL(fileURLWithPath: OutageLog.path))
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry point

if CommandLine.arguments.contains("--check-once") {
    let checks = Checker.runAll()
    print("status: \(checks.status.rawValue)")
    print("  ping \(Checker.pingHost): \(checks.ping.ok ? "ok" : "FAIL") (\(checks.ping.detail))")
    print("  dns  \(Checker.dnsName): \(checks.dns.ok ? "ok" : "FAIL") (\(checks.dns.detail))")
    print("  http \(Checker.httpURL.host ?? ""): \(checks.http.ok ? "ok" : "FAIL") (\(checks.http.detail))")
    exit(checks.status == .down ? 1 : 0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
