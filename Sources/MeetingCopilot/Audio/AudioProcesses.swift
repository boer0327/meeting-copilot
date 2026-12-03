// Adapted from Carbon (https://github.com/AlexDemzz/carbon), MIT License, © 2026 Alexandre Joly.
import AppKit
import CoreAudio
import Darwin
import Foundation

/// A meeting app whose audio we can tap (Zoom, Teams, Slack, a browser…).
struct MeetingApp: Hashable, Identifiable, Sendable {
    var bundleID: String
    var name: String
    var id: String { bundleID }

    /// Apps people commonly hold calls in. Only the installed ones are offered.
    static let known: [MeetingApp] = [
        MeetingApp(bundleID: "us.zoom.xos", name: "Zoom"),
        MeetingApp(bundleID: "com.microsoft.teams2", name: "Microsoft Teams"),
        MeetingApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack"),
        MeetingApp(bundleID: "com.google.Chrome", name: "Google Chrome (Meet)"),
        MeetingApp(bundleID: "com.apple.Safari", name: "Safari"),
        MeetingApp(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        MeetingApp(bundleID: "com.apple.FaceTime", name: "FaceTime"),
        MeetingApp(bundleID: "com.cisco.webexmeetingsapp", name: "Webex"),
        MeetingApp(bundleID: "com.hnc.Discord", name: "Discord"),
    ]

    static var installed: [MeetingApp] {
        known.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
    }
}

/// Core Audio's process objects, read fresh on every call: process object IDs are never cached.
enum AudioProcesses {
    struct Process {
        var id: AudioObjectID
        var owner: MeetingApp?
    }

    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func ids() -> [AudioObjectID] {
        objectList(of: system, kAudioHardwarePropertyProcessObjectList) ?? []
    }

    static func devices() -> [AudioObjectID] {
        objectList(of: system, kAudioHardwarePropertyDevices) ?? []
    }

    /// The audio processes owned by `app`, including helpers (renderers, GPU processes) it is responsible for.
    static func owned(by app: MeetingApp) -> [AudioObjectID] {
        ids().filter { owner(of: $0)?.bundleID == app.bundleID }
    }

    /// This app's own process object, so a global tap can leave it out.
    static func ownProcess() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let status = AudioObjectGetPropertyData(
            system, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process)
        return status == noErr && process != kAudioObjectUnknown ? process : nil
    }

    /// The app that owns a process: its responsible process's outermost `.app`, else the process's own bundle.
    static func owner(of id: AudioObjectID) -> MeetingApp? {
        var pid = pid_t(0)
        var size = UInt32(MemoryLayout<pid_t>.size)
        var address = address(kAudioProcessPropertyPID)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &pid) == noErr else { return nil }
        if let responsible = responsiblePID(pid), let app = outermostApp(of: responsible) { return app }
        if let app = outermostApp(of: pid) { return app }
        guard let bundleID = string(kAudioProcessPropertyBundleID, of: id), !bundleID.isEmpty else { return nil }
        return MeetingApp(bundleID: bundleID, name: bundleID)
    }

    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t

    /// `responsibility_get_pid_responsible_for_pid`, loaded through `dlsym`: maps helper processes
    /// (e.g. Chrome's renderer, Safari's WebKit GPU process) to the app they belong to. Nil if the OS drops it.
    private static let responsibility: ResponsiblePID? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: ResponsiblePID.self)
    }()

    private static func responsiblePID(_ pid: pid_t) -> pid_t? {
        guard let responsible = responsibility?(pid), responsible > 0 else { return nil }
        return responsible
    }

    private static func outermostApp(of pid: pid_t) -> MeetingApp? {
        guard let path = path(of: pid) else { return nil }
        let components = URL(filePath: path).pathComponents
        guard let index = components.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        let url = URL(filePath: NSString.path(withComponents: Array(components[...index])), directoryHint: .isDirectory)
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return nil }
        let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? url.deletingPathExtension().lastPathComponent
        return MeetingApp(bundleID: bundleID, name: name)
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    static func objectList(of object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var address = address(selector)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func string(_ selector: AudioObjectPropertySelector, of id: AudioObjectID) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = address(selector)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
