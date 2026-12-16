import AppKit
import CoreAudio
import Darwin
import Observation

/// Watches Core Audio for call apps that use the microphone.
/// A call "starts" when an app keeps the mic open for a few seconds,
/// and "ends" when it has released the mic for a few seconds.
@MainActor @Observable
final class CallDetector {
    struct ActiveCall: Equatable {
        var app: MeetingApp
        var pid: pid_t
        var since: Date
    }

    private(set) var activeCalls: [MeetingApp: ActiveCall] = [:]

    var onCallStarted: ((ActiveCall) -> Void)?
    var onCallEnded: ((MeetingApp) -> Void)?

    private var timer: Timer?
    private var inputSeen: [MeetingApp: Int] = [:]   // consecutive polls with mic in use
    private var outputSeen: [MeetingApp: Int] = [:]  // consecutive polls with sound playing
    private var inputGone: [MeetingApp: Int] = [:]   // consecutive polls with neither
    private let startPolls = 2        // × 1.5 s: mic in use this long = call
    private let outputStartPolls = 4  // × 1.5 s: sound playing this long = call (no mic needed)
    private let endPolls = 4
    /// Apps where continuous sound means a call. Slack huddles never report mic use.
    /// Browsers are excluded: videos and music play sound too.
    private let outputMeansCall: Set<MeetingApp> = [.zoom, .teams, .slack, .webex, .facetime, .discord, .whatsapp]
    private let ownBundleID = Bundle.main.bundleIdentifier ?? ""
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var lastMicUsers: Set<String> = []

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        var usingMic: [MeetingApp: pid_t] = [:]
        var playing: [MeetingApp: pid_t] = [:]
        var audioUsers: Set<String> = []
        for process in AudioSystem.processes()
        where (process.isRunningInput || process.isRunningOutput) && process.bundleID != ownBundleID && process.pid != ownPID {
            let app = Self.meetingApp(for: process)
            let io = (process.isRunningInput ? "mic" : "") + (process.isRunningOutput ? "+out" : "")
            audioUsers.insert("\(process.bundleID.isEmpty ? "<no bundle id>" : process.bundleID) pid=\(process.pid) \(io) → \(app?.rawValue ?? "unknown")")
            guard let app else { continue }
            if process.isRunningInput { usingMic[app] = process.pid }
            if process.isRunningOutput && outputMeansCall.contains(app) { playing[app] = playing[app] ?? process.pid }
        }
        if audioUsers != lastMicUsers {
            Diag.log("detector: audio in use by: \(audioUsers.isEmpty ? "nobody" : audioUsers.sorted().joined(separator: ", "))")
            lastMicUsers = audioUsers
        }

        for (app, pid) in playing {
            outputSeen[app, default: 0] += 1
            if usingMic[app] == nil, activeCalls[app] == nil, outputSeen[app, default: 0] >= outputStartPolls {
                usingMic[app] = pid
                inputSeen[app] = startPolls
            }
        }
        for app in outputSeen.keys where playing[app] == nil { outputSeen[app] = 0 }

        // An active call stays active while its app keeps playing sound, even with the mic closed.
        for app in activeCalls.keys where usingMic[app] == nil {
            if let pid = playing[app] { usingMic[app] = pid }
        }

        for (app, pid) in usingMic {
            inputGone[app] = 0
            inputSeen[app, default: 0] += 1
            if activeCalls[app] == nil, inputSeen[app, default: 0] >= startPolls {
                let call = ActiveCall(app: app, pid: pid, since: Date())
                activeCalls[app] = call
                Diag.log("detector: call started in \(app.rawValue)")
                onCallStarted?(call)
            }
        }
        for app in Set(activeCalls.keys).union(inputSeen.keys) where usingMic[app] == nil {
            inputSeen[app] = 0
            inputGone[app, default: 0] += 1
            if activeCalls[app] != nil, inputGone[app, default: 0] >= endPolls {
                activeCalls[app] = nil
                Diag.log("detector: call ended in \(app.rawValue)")
                onCallEnded?(app)
            }
        }
    }

    /// All Core Audio process objects belonging to an app (including helpers), for the audio tap.
    static func audioProcessObjects(for app: MeetingApp) -> [AudioObjectID] {
        AudioSystem.processes()
            .filter { meetingApp(for: $0) == app }
            .map(\.objectID)
    }

    /// Maps an audio process to its call app. Helper processes sometimes report no bundle ID
    /// (or an unknown one), so we also walk up the parent processes to the app that launched them.
    static func meetingApp(for process: AudioProcess) -> MeetingApp? {
        if let app = MeetingApp.from(bundleID: process.bundleID) { return app }
        var pid = process.pid
        for _ in 0..<6 {
            if let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? bundleID(ofExecutable: pid),
               let app = MeetingApp.from(bundleID: id) {
                return app
            }
            guard let parent = parentPID(of: pid) else { return nil }
            pid = parent
        }
        return nil
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let parent = info.kp_eproc.e_ppid
        return parent > 1 ? parent : nil
    }

    /// Bundle ID of the .app that contains a process's executable (works for helpers too).
    private static func bundleID(ofExecutable pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        // Outermost .app wins: /Applications/Slack.app/Contents/Frameworks/Slack Helper.app/... -> Slack.app
        guard let range = path.range(of: ".app/") else { return nil }
        return Bundle(path: String(path[..<range.lowerBound]) + ".app")?.bundleIdentifier
    }
}
