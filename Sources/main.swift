// MicLock — a menu bar audio hub.
// • Switch output / input devices, set volume and mute for each.
// • HD Audio Mode: when AirPods (or any Bluetooth headset) grab the mic, put the
//   input back on the Mac's microphone so the AirPods stay in high-quality stereo
//   instead of dropping to low-quality "headset" mode.

import AppKit
import AudioToolbox
import CoreAudio
import ServiceManagement
import SwiftUI
import os

let log = Logger(subsystem: "local.miclock", category: "panel")

// MARK: - CoreAudio helpers

struct AudioDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: UInt32
    let hasInput: Bool
    let hasOutput: Bool

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }

    func symbol(input: Bool) -> String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpods.pro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") || isBluetooth { return "headphones" }
        if isBuiltIn { return input ? "laptopcomputer" : "laptopcomputer" }
        switch transport {
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
        case kAudioDeviceTransportTypeUSB: return input ? "mic" : "hifispeaker"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeVirtual: return "square.stack.3d.up"
        default: return input ? "mic" : "speaker.wave.2"
        }
    }
}

enum Audio {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func addr(_ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func allDeviceIDs() -> [AudioDeviceID] {
        var a = addr(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String {
        var a = addr(sel)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr, let v = value else { return "" }
        return v.takeRetainedValue() as String
    }

    static func uint32(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = addr(sel, scope)
        guard AudioObjectHasProperty(id, &a) else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func channelCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var a = addr(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func device(_ id: AudioDeviceID) -> AudioDevice {
        AudioDevice(id: id,
                    uid: string(id, kAudioDevicePropertyDeviceUID),
                    name: string(id, kAudioObjectPropertyName),
                    transport: uint32(id, kAudioDevicePropertyTransportType) ?? 0,
                    hasInput: channelCount(id, scope: kAudioObjectPropertyScopeInput) > 0,
                    hasOutput: channelCount(id, scope: kAudioObjectPropertyScopeOutput) > 0)
    }

    /// Screenshot mode: generic device names, no personal or virtual devices.
    static var demo = false

    static func devices() -> [AudioDevice] {
        let all = allDeviceIDs().map(device).filter { !$0.name.isEmpty }
        guard demo else { return all }
        return all.compactMap { d in
            var name = d.name
            if let r = name.range(of: "’s ") ?? name.range(of: "'s ") { name = String(name[r.upperBound...]) }
            guard d.isBuiltIn || d.isBluetooth else { return nil }
            return AudioDevice(id: d.id, uid: d.uid, name: name, transport: d.transport, hasInput: d.hasInput, hasOutput: d.hasOutput)
        }
    }

    static func defaultDevice(input: Bool) -> AudioDeviceID {
        uint32(system, input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice) ?? 0
    }

    @discardableResult
    static func setDefault(_ id: AudioDeviceID, input: Bool) -> Bool {
        func set(_ sel: AudioObjectPropertySelector) -> Bool {
            var a = addr(sel)
            var v = id
            return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &v) == noErr
        }
        if input { return set(kAudioHardwarePropertyDefaultInputDevice) }
        let ok = set(kAudioHardwarePropertyDefaultOutputDevice)
        _ = set(kAudioHardwarePropertyDefaultSystemOutputDevice) // alerts & sound effects follow too
        return ok
    }

    static func scope(_ input: Bool) -> AudioObjectPropertyScope {
        input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    }

    /// 0...1, or nil when the device has no software volume control.
    static func volume(_ id: AudioDeviceID, input: Bool) -> Float? {
        var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope(input))
        guard AudioObjectHasProperty(id, &a) else { return nil }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func setVolume(_ id: AudioDeviceID, input: Bool, _ value: Float) {
        var a = addr(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope(input))
        var v = Float32(max(0, min(1, value)))
        AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    static func isMuted(_ id: AudioDeviceID, input: Bool) -> Bool? {
        uint32(id, kAudioDevicePropertyMute, scope(input)).map { $0 != 0 }
    }

    static func setMuted(_ id: AudioDeviceID, input: Bool, _ muted: Bool) {
        var a = addr(kAudioDevicePropertyMute, scope(input))
        var v: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
    }

    static func sampleRate(_ id: AudioDeviceID) -> Double {
        var a = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeOutput)
        var v: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v)
        return v
    }

    /// Ask the output device to run at its best rate (helps it leave headset mode).
    static func bumpToHighestSampleRate(_ id: AudioDeviceID) {
        var a = addr(kAudioDevicePropertyAvailableNominalSampleRates, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &ranges) == noErr else { return }
        guard let best = ranges.map({ $0.mMaximum }).filter({ $0 <= 48000 }).max(), best > sampleRate(id) else { return }
        var r = addr(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeOutput)
        var v = best
        AudioObjectSetPropertyData(id, &r, 0, nil, UInt32(MemoryLayout<Float64>.size), &v)
    }

    /// Names of apps currently recording from a Bluetooth input (macOS 14+).
    static func appsUsingBluetoothMic() -> [String] {
        guard #available(macOS 14.0, *) else { return [] }
        var a = addr(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var procs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &procs) == noErr else { return [] }
        var names: [String] = []
        for p in procs where uint32(p, kAudioProcessPropertyIsRunningInput) == 1 {
            var da = addr(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput)
            var ds: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(p, &da, 0, nil, &ds) == noErr, ds > 0 else { continue }
            var devs = [AudioDeviceID](repeating: 0, count: Int(ds) / MemoryLayout<AudioDeviceID>.size)
            AudioObjectGetPropertyData(p, &da, 0, nil, &ds, &devs)
            guard devs.contains(where: { device($0).isBluetooth }) else { continue }
            var pid: pid_t = 0
            var ps = UInt32(MemoryLayout<pid_t>.size)
            var pa = addr(kAudioProcessPropertyPID)
            AudioObjectGetPropertyData(p, &pa, 0, nil, &ps, &pid)
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? string(p, kAudioProcessPropertyBundleID)
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names
    }

    static func listen(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       _ block: @escaping () -> Void) {
        var a = addr(sel, scope)
        AudioObjectAddPropertyListenerBlock(id, &a, DispatchQueue.main) { _, _ in block() }
    }
}

// MARK: - Model

final class Hub: ObservableObject {
    @Published var outputs: [AudioDevice] = []
    @Published var inputs: [AudioDevice] = []
    @Published var currentOut: AudioDevice?
    @Published var currentIn: AudioDevice?
    @Published var outVolume: Float?
    @Published var inVolume: Float?
    @Published var outMuted = false
    @Published var inMuted = false
    @Published var sampleRate: Double = 0
    @Published var lastAction = "Watching for headsets"
    /// Temporary: the user picked the headset mic (e.g. for a call). Never saved, so HD mode
    /// can't stay off by accident. Ends on Resume, when the headset disconnects, or 30 s
    /// after apps stop using the headset mic.
    @Published var paused = false
    @Published var micUsers: [String] = []
    private var pauseTimer: Timer?
    private var sawMicUse = false
    private var idleSeconds = 0

    @Published var hdMode: Bool { didSet { UserDefaults.standard.set(hdMode, forKey: "hdMode") } }
    @Published var preferredUID: String { didSet { UserDefaults.standard.set(preferredUID, forKey: "preferredUID") } }
    @Published var notify: Bool { didSet { UserDefaults.standard.set(notify, forKey: "notify") } }

    var onChange: (() -> Void)?
    private var watchedDevices = Set<AudioDeviceID>()

    init() {
        let d = UserDefaults.standard
        hdMode = d.object(forKey: "hdMode") as? Bool ?? true
        preferredUID = d.string(forKey: "preferredUID") ?? ""
        notify = d.object(forKey: "notify") as? Bool ?? false

        Audio.listen(Audio.system, kAudioHardwarePropertyDefaultInputDevice) { [weak self] in self?.enforce() }
        Audio.listen(Audio.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.refresh() }
        Audio.listen(Audio.system, kAudioHardwarePropertyDevices) { [weak self] in
            self?.refresh()
            if self?.paused == true, !(self?.inputs.contains { $0.isBluetooth } ?? false) { self?.resume() }
            // Let macOS finish its own switching after a headset connects, then correct it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.enforce() }
        }
        enforce()
    }

    var locking: Bool { hdMode && !paused }

    var isHeadsetMode: Bool { (currentOut?.isBluetooth ?? false) && sampleRate > 0 && sampleRate < 44100 }

    var statusText: String {
        guard let o = currentOut else { return "No output" }
        if !o.isBluetooth { return "\(Int((sampleRate / 1000).rounded())) kHz" }
        return isHeadsetMode ? "Headset mode · low quality" : "HD stereo"
    }

    var lockTargets: [AudioDevice] { inputs.filter { !$0.isBluetooth } }

    func refresh() {
        let all = Audio.devices()
        outputs = all.filter { $0.hasOutput }
        inputs = all.filter { $0.hasInput }
        let o = Audio.defaultDevice(input: false), i = Audio.defaultDevice(input: true)
        currentOut = all.first { $0.id == o }
        currentIn = all.first { $0.id == i }
        outVolume = Audio.volume(o, input: false)
        inVolume = Audio.volume(i, input: true)
        outMuted = Audio.isMuted(o, input: false) ?? false
        inMuted = Audio.isMuted(i, input: true) ?? false
        sampleRate = Audio.sampleRate(o)
        micUsers = Audio.appsUsingBluetoothMic()
        watch(o, input: false)
        watch(i, input: true)
        onChange?()
    }

    /// Listen for volume / mute / rate changes made elsewhere (keyboard keys, Control Center).
    private func watch(_ id: AudioDeviceID, input: Bool) {
        guard id != 0, !watchedDevices.contains(id) else { return }
        watchedDevices.insert(id)
        for sel in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            Audio.listen(id, sel, scope: Audio.scope(true)) { [weak self] in self?.refresh() }
            Audio.listen(id, sel, scope: Audio.scope(false)) { [weak self] in self?.refresh() }
        }
        Audio.listen(id, kAudioDevicePropertyNominalSampleRate, scope: Audio.scope(false)) { [weak self] in self?.refresh() }
    }

    func lockTarget() -> AudioDevice? {
        let all = Audio.devices().filter { $0.hasInput }
        if !preferredUID.isEmpty, let d = all.first(where: { $0.uid == preferredUID }) { return d }
        return all.first { $0.isBuiltIn }
    }

    func enforce() {
        defer { refresh() }
        guard locking, let target = lockTarget() else { return }
        let current = Audio.device(Audio.defaultDevice(input: true))
        // Only step in when a Bluetooth headset has taken the mic.
        guard current.id != target.id, current.isBluetooth else { return }
        if Audio.setDefault(target.id, input: true) {
            lastAction = "Kept mic on \(target.name)"
            let out = Audio.defaultDevice(input: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                Audio.bumpToHighestSampleRate(out); self?.refresh()
            }
            if notify { postNotification("Switched mic: \(current.name) → \(target.name)") }
        } else {
            lastAction = "Couldn't switch to \(target.name)"
        }
    }

    // User actions
    func selectOutput(_ d: AudioDevice) {
        Audio.setDefault(d.id, input: false)
        lastAction = "Output → \(d.name)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.enforce() }
    }

    func selectInput(_ d: AudioDevice) {
        if d.isBluetooth && hdMode {
            pause()
            lastAction = "Using \(d.name) mic for now"
        } else {
            lastAction = "Mic → \(d.name)"
        }
        Audio.setDefault(d.id, input: true)
        refresh()
    }

    func pause() {
        paused = true
        sawMicUse = false
        idleSeconds = 0
        pauseTimer?.invalidate()
        pauseTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !Audio.appsUsingBluetoothMic().isEmpty { self.sawMicUse = true; self.idleSeconds = 0 }
            else if self.sawMicUse { self.idleSeconds += 3 }
            if self.idleSeconds >= 30 { self.resume(); self.lastAction = "Call ended · HD mode resumed" }
            else { self.refresh() }
        }
    }

    func resume() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        paused = false
        lastAction = "HD mode resumed"
        enforce()
    }

    func setHD(_ on: Bool) {
        paused = false
        pauseTimer?.invalidate()
        hdMode = on
        lastAction = on ? "HD mode on" : "HD mode off · macOS picks the mic"
        enforce()
    }

    func setVolume(_ v: Float, input: Bool) {
        guard let d = input ? currentIn : currentOut else { return }
        Audio.setVolume(d.id, input: input, v)
        if input { inVolume = v } else { outVolume = v }
        if v > 0, input ? inMuted : outMuted { toggleMute(input: input) }
    }

    func toggleMute(input: Bool) {
        guard let d = input ? currentIn : currentOut else { return }
        Audio.setMuted(d.id, input: input, !(input ? inMuted : outMuted))
        refresh()
    }

    func postNotification(_ text: String) {
        let s = "display notification \"\(text.replacingOccurrences(of: "\"", with: "'"))\" with title \"MicLock\""
        NSAppleScript(source: s)?.executeAndReturnError(nil)
    }
}

// MARK: - UI

struct HubView: View {
    @ObservedObject var hub: Hub
    @State private var loginOn = SMAppService.mainApp.status == .enabled
    @State private var loginError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if loginError {
                Text("To open at login, move MicLock to Applications first.")
                    .font(.caption).foregroundStyle(.orange)
            }
            hdCard
            section("Output", input: false, devices: hub.outputs, current: hub.currentOut,
                    volume: hub.outVolume, muted: hub.outMuted)
            section("Input", input: true, devices: hub.inputs, current: hub.currentIn,
                    volume: hub.inVolume, muted: hub.inMuted)
        }
        .padding(16)
        .frame(width: 340)
    }

    // Title plus one pull-down for the rarely changed options (progressive disclosure).
    var header: some View {
        HStack {
            Text("Audio Hub").font(.headline)
            Spacer()
            Menu {
                Toggle("Open at Login", isOn: Binding(get: { loginOn }, set: setLogin))
                Toggle("Notify When Mic Switches", isOn: $hub.notify)
                Divider()
                Button("Sound Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                }
                Button("Audio MIDI Setup…") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app"))
                }
                Divider()
                Button("Quit MicLock") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle").imageScale(.large)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More options")
        }
    }

    // The reason the app exists, so it comes first and carries the live status.
    var hdCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { hub.hdMode }, set: { hub.setHD($0) })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("HD Audio Mode").font(.body.weight(.semibold))
                    Label {
                        Text(status.text).foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: status.symbol).foregroundStyle(status.color)
                    }
                    .font(.callout)
                    .labelStyle(.titleAndIcon)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .accessibilityHint("Keeps the mic on your Mac so Bluetooth headphones stay in full-quality stereo.")

            if hub.paused {
                HStack {
                    Text("Resumes on its own 30 seconds after the call ends.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Resume Now") { hub.resume() }.controlSize(.small)
                }
            } else {
                Text("Keeps the mic on your Mac so Bluetooth headphones stay in full-quality stereo.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if hub.hdMode && hub.lockTargets.count > 1 {
                Picker("Mic to use:", selection: $hub.preferredUID) {
                    Text("Built-in Microphone").tag("")
                    ForEach(hub.lockTargets.filter { !$0.isBuiltIn }) { Text($0.name).tag($0.uid) }
                }
                .font(.callout)
                .onChange(of: hub.preferredUID) { _ in hub.enforce() }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.6)))
    }

    var status: (text: String, symbol: String, color: Color) {
        guard let out = hub.currentOut else { return ("No output device", "speaker.slash", .secondary) }
        let kHz = Int((hub.sampleRate / 1000).rounded())
        if hub.paused {
            return ("Paused while you use the headset mic", "pause.circle.fill", .orange)
        }
        if out.isBluetooth {
            if hub.isHeadsetMode {
                let who = hub.micUsers.isEmpty ? "reduced quality" : "\(hub.micUsers.joined(separator: ", ")) is using the AirPods mic"
                return ("Headset mode · \(who)", "exclamationmark.triangle.fill", .orange)
            }
            return ("HD stereo · \(kHz) kHz", "checkmark.circle.fill", .green)
        }
        return (hub.hdMode ? "Ready for Bluetooth headphones" : "Off · macOS picks the mic",
                hub.hdMode ? "checkmark.circle" : "circle.dashed", .secondary)
    }

    func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = false
        } catch { loginError = true }
        loginOn = SMAppService.mainApp.status == .enabled
    }

    func section(_ title: String, input: Bool, devices: [AudioDevice], current: AudioDevice?,
                 volume: Float?, muted: Bool) -> some View {
        let noun = input ? "input" : "output"
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                Button { hub.toggleMute(input: input) } label: {
                    Image(systemName: input ? (muted ? "mic.slash.fill" : "mic.fill")
                                            : (muted ? "speaker.slash.fill" : "speaker.wave.2.fill"))
                        .foregroundStyle(muted ? Color.red : Color.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(muted ? "Unmute \(noun)" : "Mute \(noun)")
                .accessibilityLabel(muted ? "Unmute \(noun)" : "Mute \(noun)")
                if let v = volume {
                    Slider(value: Binding(get: { Double(v) }, set: { hub.setVolume(Float($0), input: input) }), in: 0...1)
                        .accessibilityLabel("\(title) volume")
                        .accessibilityValue("\(Int((v * 100).rounded())) percent")
                    Text("\(Int((v * 100).rounded()))%").font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                        .accessibilityHidden(true)
                } else {
                    Text("Volume is set on the device").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            VStack(spacing: 2) {
                ForEach(devices) { d in
                    DeviceRow(device: d, input: input, selected: d.id == current?.id,
                              note: input && d.isBluetooth && hub.locking ? "Pauses HD mode" : nil) {
                        input ? hub.selectInput(d) : hub.selectOutput(d)
                    }
                }
            }
            if input, !hub.lastAction.isEmpty {
                Text(hub.lastAction).font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            }
        }
    }
}

struct DeviceRow: View {
    let device: AudioDevice
    let input: Bool
    let selected: Bool
    let note: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: device.symbol(input: input))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(selected ? Color.accentColor : Color.primary.opacity(0.08)))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                Text(device.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if let note, hover, !selected { Text(note).font(.caption).foregroundStyle(.secondary) }
                if selected { Image(systemName: "checkmark").font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor) }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hover ? Color.primary.opacity(0.07) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(device.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(note ?? "")
    }
}

// MARK: - App shell

/// Borderless panel styled like a menu bar popover, placed by hand so it always sits
/// fully below the menu bar, even when the icon is hidden behind the notch.
final class HubPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() } // Esc closes it
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let hub = Hub()
    var panel: HubPanel!
    var hosting: NSHostingView<AnyView>!
    var clickMonitor: Any?
    let width: CGFloat = 340

    func applicationDidFinishLaunching(_ n: Notification) {
        // Dev aid: `MicLock --snapshot out.png [dark] [demo]` renders the hub to an image and exits.
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            let args = CommandLine.arguments
            Audio.demo = args.contains("demo")
            hub.refresh()
            let dark = args.contains("dark")
            let view = NSHostingView(rootView: HubView(hub: hub).background(Color(nsColor: .windowBackgroundColor)))
            view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            view.frame.size = view.fittingSize
            let win = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.contentView = view
            view.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / view.bounds.width
                let pad: CGFloat = 32
                let size = NSSize(width: view.bounds.width + pad * 2, height: view.bounds.height + pad * 2)
                let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                           pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0)!
                out.size = size
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
                let rect = NSRect(x: pad, y: pad, width: view.bounds.width, height: view.bounds.height)
                let path = NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14)
                let shadow = NSShadow()
                shadow.shadowBlurRadius = 18
                shadow.shadowOffset = NSSize(width: 0, height: -6)
                shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.5 : 0.22)
                NSGraphicsContext.saveGraphicsState()
                shadow.set()
                NSColor.black.setFill()
                path.fill()
                NSGraphicsContext.restoreGraphicsState()
                path.addClip()
                rep.draw(in: rect)
                (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.08)).setStroke()
                path.lineWidth = 1
                path.stroke()
                NSGraphicsContext.restoreGraphicsState()
                try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
                exit(0)
            }
            return
        }
        buildPanel()
        item.autosaveName = "MicLockStatusItem"
        item.button?.action = #selector(statusClicked)
        item.button?.target = self
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        hub.onChange = { [weak self] in self?.refreshIcon(); self?.resizePanelIfShown() }
        hub.refresh()
    }

    // Launching the app again (Spotlight, Finder) opens the hub — a way back in if the
    // menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    func buildPanel() {
        panel = HubPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 400),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.hidePanel("escape") }
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 12
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        hosting = NSHostingView(rootView: AnyView(ScrollView { HubView(hub: hub) }))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: blur.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        panel.contentView = blur
    }

    @objc func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            hidePanel()
            item.menu = quickMenu()
            item.button?.performClick(nil)
            item.menu = nil // so the next left click opens the hub again
        } else if panel.isVisible && !closing {
            log.debug("icon click: panel open, closing")
            hidePanel()
        } else if Date().timeIntervalSince(lastHide) < 0.4 {
            // Pressing the icon already closed the panel (it lost focus on mouse-down);
            // this mouse-up belongs to the same click, so don't reopen it.
            log.debug("icon click: panel just closed by this click, staying closed")
        } else {
            log.debug("icon click: opening")
            showPanel()
        }
    }

    /// Height the hub wants, capped to the space below the menu bar.
    func contentHeight(on screen: NSScreen) -> CGFloat {
        let measure = NSHostingView(rootView: HubView(hub: hub))
        measure.frame.size.width = width
        return min(measure.fittingSize.height, screen.visibleFrame.height - 16)
    }

    func showPanel() {
        hub.refresh()
        let button = item.button
        let buttonFrame = button.flatMap { b in b.window?.convertToScreen(b.convert(b.bounds, to: nil)) }
        let screen = button?.window?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let h = contentHeight(on: screen)

        // Under the icon when it's visible; at the right edge when it sits behind the notch
        // or the menu bar has hidden it.
        var x = vf.maxX - width - 8
        if let f = buttonFrame, f.width > 0, !isBehindNotch(f, on: screen), button?.window?.occlusionState.contains(.visible) == true {
            x = f.midX - width / 2
        }
        x = min(max(x, vf.minX + 8), vf.maxX - width - 8)
        let final = NSRect(x: x, y: vf.maxY - h - 6, width: width, height: h)

        // Open: fade in while dropping a few points from the menu bar (fade only with Reduce Motion).
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        closing = false
        panel.alphaValue = 0
        panel.setFrame(reduceMotion ? final : final.offsetBy(dx: 0, dy: 10), display: false)
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.15 : 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1) // quick start, soft landing
            panel.animator().alphaValue = 1
            panel.animator().setFrame(final, display: true)
        }
        // No NSApp.activate: the panel is non-activating, so the app you're in keeps focus.
        item.button?.highlight(true)

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hidePanel("click outside")
        }
    }

    func isBehindNotch(_ f: NSRect, on screen: NSScreen) -> Bool {
        guard #available(macOS 12.0, *), let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return false }
        return f.maxX > left.maxX && f.minX < right.minX
    }

    func resizePanelIfShown() {
        guard panel?.isVisible == true, let screen = panel.screen else { return }
        let h = contentHeight(on: screen)
        var f = panel.frame
        guard abs(f.height - h) > 1 else { return }
        f.origin.y = f.maxY - h
        f.size.height = h
        panel.setFrame(f, display: true, animate: true)
    }

    var closing = false
    var lastHide = Date.distantPast

    func hidePanel(_ reason: String = "icon") {
        if panel?.isVisible == true, !closing { log.debug("hide: \(reason, privacy: .public)") }
        lastHide = Date()
        item.button?.highlight(false)
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
        guard let panel, panel.isVisible, !closing else { return }
        closing = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.closing else { return } // reopened mid-fade
            panel.orderOut(nil)
            panel.alphaValue = 1
            self.closing = false
        })
    }

    func windowDidResignKey(_ notification: Notification) { hidePanel("lost focus") }

    // MARK: Right-click menu: the quick actions without opening the hub.

    func quickMenu() -> NSMenu {
        let m = NSMenu()
        let status = NSMenuItem(title: hub.paused ? "Paused while you use the headset mic" : "Sound: \(hub.statusText)",
                                action: nil, keyEquivalent: "")
        status.isEnabled = false
        m.addItem(status)
        m.addItem(.separator())

        let hd = NSMenuItem(title: "HD Audio Mode", action: #selector(menuToggleHD), keyEquivalent: "")
        hd.state = hub.hdMode ? (hub.paused ? .mixed : .on) : .off
        hd.target = self
        m.addItem(hd)
        if hub.paused {
            let r = NSMenuItem(title: "Resume HD Mode Now", action: #selector(menuResume), keyEquivalent: "")
            r.target = self
            m.addItem(r)
        }
        m.addItem(.separator())
        m.addItem(deviceMenu("Output", devices: hub.outputs, current: hub.currentOut, input: false))
        m.addItem(deviceMenu("Input", devices: hub.inputs, current: hub.currentIn, input: true))
        m.addItem(.separator())
        let open = NSMenuItem(title: "Open Audio Hub", action: #selector(menuOpen), keyEquivalent: "")
        open.target = self
        m.addItem(open)
        let settings = NSMenuItem(title: "Sound Settings…", action: #selector(menuSoundSettings), keyEquivalent: "")
        settings.target = self
        m.addItem(settings)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit MicLock", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return m
    }

    func deviceMenu(_ title: String, devices: [AudioDevice], current: AudioDevice?, input: Bool) -> NSMenuItem {
        let sub = NSMenu()
        for d in devices {
            let i = NSMenuItem(title: d.name, action: #selector(menuPickDevice(_:)), keyEquivalent: "")
            i.target = self
            i.state = d.id == current?.id ? .on : .off
            i.representedObject = (d.id, input)
            i.image = NSImage(systemSymbolName: d.symbol(input: input), accessibilityDescription: nil)
            sub.addItem(i)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    @objc func menuToggleHD() { hub.setHD(!(hub.hdMode && !hub.paused)) }
    @objc func menuResume() { hub.resume() }
    @objc func menuOpen() { DispatchQueue.main.async { self.showPanel() } }
    @objc func menuSoundSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
    }
    @objc func menuPickDevice(_ sender: NSMenuItem) {
        guard let (id, input) = sender.representedObject as? (AudioDeviceID, Bool),
              let d = (input ? hub.inputs : hub.outputs).first(where: { $0.id == id }) else { return }
        input ? hub.selectInput(d) : hub.selectOutput(d)
    }

    func refreshIcon() {
        let symbol = hub.isHeadsetMode ? "waveform.badge.exclamationmark"
            : (hub.locking ? "waveform" : "waveform.slash")
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Audio Hub")
        item.button?.toolTip = "Audio Hub: \(hub.paused ? "HD mode paused" : hub.statusText)\nRight-click for quick actions"
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
