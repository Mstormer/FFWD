import AVFoundation
import CoreAudio

/// Where FFWD's sound goes: the Mac's own output (default), one device, or several at once, e.g. two sets of Bluetooth
/// headphones (owner 2026-12-12: macOS can only do that through Audio MIDI Setup's Multi-Output Device, "a whole lot of
/// setup"). Several devices become a private stacked aggregate device that only FFWD sees and that goes away when FFWD
/// quits or the choice changes; the first one chosen keeps the clock, the others are drift-corrected to it. The Mac's own
/// output setting is never touched, and FFWD's volume still works (macOS's Multi-Output Device has none).
enum SoundOutput {
    static let changed = Notification.Name("FFWDSoundOutputChanged")
    static let key = "soundOutputs"
    struct Device { let id: AudioDeviceID; let uid: String; let name: String; let bluetooth: Bool }

    private static let aggregateUID = "com.amplifyinteractions.ffwd.output.\(ProcessInfo.processInfo.processIdentifier)"   // one per process: a second FFWD or a harness would otherwise be refused (kAudioHardwareIllegalOperationError)
    private static var aggregate: (id: AudioDeviceID, uids: [String])?

    /// The devices chosen, by UID, in the order they were picked (empty: the Mac's own output).
    static var chosen: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: key); rebuild(); NotificationCenter.default.post(name: changed, object: nil) }
    }

    /// Every device that can play sound, except aggregates (FFWD's own and the user's).
    static func outputs() -> [Device] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let t: UInt32 = prop(id, kAudioDevicePropertyTransportType) ?? 0
            guard t != kAudioDeviceTransportTypeAggregate, outputChannels(id) > 0,
                  let uid: String = string(id, kAudioDevicePropertyDeviceUID), uid != aggregateUID, let n = name(id) else { return nil }
            return Device(id: id, uid: uid, name: n, bluetooth: t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE)
        }
    }

    /// The device FFWD's engines should play to (nil: the Mac's own output). Chosen devices that are gone are skipped.
    static var deviceID: AudioDeviceID? {
        let present = outputs(), live = chosen.compactMap { u in present.first { $0.uid == u } }
        if live.count >= 2 { return aggregate?.id ?? { rebuild(); return aggregate?.id }() }
        return live.first?.id
    }
    /// The same as a UID, for AVPlayer (nil: the Mac's own output).
    static var deviceUID: String? {
        let present = outputs(), live = chosen.compactMap { u in present.first { $0.uid == u } }
        if live.count >= 2 { if aggregate == nil { rebuild() }; return aggregate != nil ? aggregateUID : nil }
        return live.first?.uid
    }

    static func toggle(_ uid: String) {
        var c = chosen
        if let i = c.firstIndex(of: uid) { c.remove(at: i) } else { c.append(uid) }
        chosen = c
    }

    /// Makes (or removes) the combined device for what is chosen now.
    static func rebuild() {
        let present = Set(outputs().map(\.uid)), uids = chosen.filter { present.contains($0) }
        if let a = aggregate, a.uids == uids { return }
        if let a = aggregate { AudioHardwareDestroyAggregateDevice(a.id); aggregate = nil }
        guard uids.count >= 2 else { return }
        let subs = uids.enumerated().map { i, u in [kAudioSubDeviceUIDKey: u, kAudioSubDeviceDriftCompensationKey: i == 0 ? 0 : 1] as [String: Any] }
        let desc: [String: Any] = [kAudioAggregateDeviceNameKey: "FFWD", kAudioAggregateDeviceUIDKey: aggregateUID,
                                   kAudioAggregateDeviceIsPrivateKey: 1, kAudioAggregateDeviceIsStackedKey: 1,
                                   kAudioAggregateDeviceMainSubDeviceKey: uids[0], kAudioAggregateDeviceClockDeviceKey: uids[0],
                                   kAudioAggregateDeviceSubDeviceListKey: subs]
        var id: AudioDeviceID = 0
        let err = AudioHardwareCreateAggregateDevice(desc as CFDictionary, &id)
        Trace.log("sound output: combined \(uids.count) devices -> \(err == noErr ? "\(id)" : "error \(err)")")
        if err == noErr { aggregate = (id, uids) }
    }

    /// At quit (a private device also goes when the process ends; this is tidier).
    static func tearDown() { if let a = aggregate { AudioHardwareDestroyAggregateDevice(a.id); aggregate = nil } }

    // MARK: Core Audio properties
    private static func prop<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let p = UnsafeMutablePointer<T>.allocate(capacity: 1); defer { p.deallocate() }
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, p) == noErr ? p.pointee : nil
    }
    private static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var s: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &s) == noErr, let v = s?.takeRetainedValue() else { return nil }
        return v as String
    }
    private static func name(_ id: AudioObjectID) -> String? { string(id, kAudioObjectPropertyName) }
    private static func outputChannels(_ id: AudioObjectID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16); defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
