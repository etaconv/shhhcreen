import IOKit
import SwiftUI

struct Display: Codable, Identifiable, Equatable {
    let id: CGDirectDisplayID
    let uuid: String?
    let name: String
    let builtIn: Bool
    var online = true
    var active = true
    var mirrored = false
    var main = false

    func mayTurnOff(in displays: [Display]) -> Bool {
        online && !mirrored && displays.contains {
            $0.id != id && $0.online && $0.active && !$0.mirrored
        }
    }
}

struct DisplayError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func mergeDisplays(online: [Display], remembered: [Display], ports: [UInt32: String],
                   isEmptyPort: (UInt32) -> Bool) -> [Display] {
    var result = online
    for saved in remembered {
        if let uuid = saved.uuid, online.contains(where: { $0.uuid == uuid }) { continue }
        let match = ports.first { !$0.value.isEmpty && $0.value == saved.uuid }?.key
        let id = match ?? saved.id
        guard let portUUID = ports[id], !result.contains(where: { $0.id == id }) else { continue }
        if !saved.builtIn {
            if let uuid = saved.uuid, !portUUID.isEmpty && uuid != portUUID { continue }
            if isEmptyPort(id) { continue }
        }
        result.append(Display(id: id, uuid: saved.uuid, name: saved.name, builtIn: saved.builtIn,
                              online: false, active: false))
    }
    return result.sorted { $0.builtIn != $1.builtIn ? $0.builtIn : $0.id < $1.id }
}

@MainActor
final class DisplayHardware {
    private typealias List = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> CGError
    private typealias Configure = @convention(c) (CGDisplayConfigRef, UInt32, Bool) -> CGError
    private typealias Info = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    private let list: List?
    private let configure: Configure?
    private let info: Info?
    var supported: Bool { list != nil && configure != nil && info != nil }

    init() {
        let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let core = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)
        list = sky.flatMap { dlsym($0, "SLSGetDisplayList") }.map { unsafeBitCast($0, to: List.self) }
        configure = sky.flatMap { dlsym($0, "SLSConfigureDisplayEnabled") }.map { unsafeBitCast($0, to: Configure.self) }
        info = core.flatMap { dlsym($0, "CoreDisplay_DisplayCreateInfoDictionary") }.map { unsafeBitCast($0, to: Info.self) }
    }

    // SkyLight retains IDs for empty ports. A software-disabled display still
    // has DisplayAttributes on its framebuffer, even when its UUID disappears.
    private func isEmptyPort(_ id: UInt32) -> Bool {
        guard let attributes = info?(id)?.takeRetainedValue() as? [String: Any],
              let path = attributes["IODisplayLocation"] as? String else { return false }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
        guard entry != 0 else { return false }
        defer { IOObjectRelease(entry) }
        // If this driver doesn't expose the expected registry layout, keep the reconnect option.
        guard IOObjectConformsTo(entry, "IOMobileFramebufferShim") != 0 else { return false }
        return IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, nil, 0)?.takeRetainedValue() == nil
    }

    func read(remembered: [Display]) throws -> [Display] {
        guard let list, let info, supported else { throw DisplayError("Display switching is unavailable on this macOS version.") }
        var ids = [UInt32](repeating: 0, count: 64)
        var count: UInt32 = 0
        guard list(UInt32(ids.count), &ids, &count) == .success, count <= ids.count else {
            throw DisplayError("Couldn’t read displays. Try again in a moment.")
        }
        var ports: [UInt32: String] = [:]
        var online: [Display] = []
        for id in ids.prefix(Int(count)) where id != 0 {
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
            ports[id] = uuid ?? ""
            guard CGDisplayIsOnline(id) != 0 else { continue }
            let builtIn = CGDisplayIsBuiltin(id) != 0
            let attributes = info(id)?.takeRetainedValue() as? [String: Any]
            guard builtIn || ((attributes?["kCGDisplayIsVirtualDevice"] as? NSNumber)?.boolValue == false &&
                              (attributes?["kCGDisplayIsAirPlay"] as? NSNumber)?.boolValue == false) else { continue }
            let screen = NSScreen.screens.first { ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
            let name = screen?.localizedName ?? (builtIn ? "Built-in Display" : "Display \(id)")
            online.append(Display(id: id, uuid: uuid, name: name, builtIn: builtIn,
                                  active: CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0 && screen != nil,
                                  mirrored: CGDisplayIsInMirrorSet(id) != 0, main: CGDisplayIsMain(id) != 0))
        }
        return mergeDisplays(online: online, remembered: remembered, ports: ports, isEmptyPort: isEmptyPort)
    }

    func set(_ target: Display, enabled: Bool, remembered: [Display]) throws {
        let current = try read(remembered: remembered)
        guard let configure, let device = current.first(where: { $0.id == target.id && $0.uuid == target.uuid }),
              device.online != enabled else { throw DisplayError("The display list changed. Please try again.") }
        guard enabled || device.mayTurnOff(in: current) else { throw DisplayError("Keep at least one independent screen on.") }
        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else {
            throw DisplayError("Couldn’t start a display change.")
        }
        let result = configure(configuration, device.id, enabled)
        guard result == .success else {
            CGCancelDisplayConfiguration(configuration)
            throw DisplayError("macOS rejected the change (\(result.rawValue)).")
        }
        let commit = CGCompleteDisplayConfiguration(configuration, .forSession)
        guard commit == .success else { throw DisplayError("macOS couldn’t apply the change (\(commit.rawValue)).") }
    }
}

@MainActor
final class DisplayModel: ObservableObject {
    @Published var screens: [Display] = []
    @Published var busy: UInt32?
    @Published var message: String?
    private let hardware = DisplayHardware()
    private let key = "disconnectedDisplays"
    private var remembered: [Display] = []
    private var recovery: Task<Void, Never>?
    private var attemptedRecovery = false

    init() {
        if let data = UserDefaults.standard.data(forKey: key) {
            remembered = (try? JSONDecoder().decode([Display].self, from: data)) ?? []
        }
        refresh()
    }

    private func save(_ devices: [Display]) {
        remembered = devices
        UserDefaults.standard.set(try? JSONEncoder().encode(devices), forKey: key)
    }

    func refresh(onlyIfChanged: Bool = false) {
        guard busy == nil else { return }
        do {
            let current = try hardware.read(remembered: remembered)
            if onlyIfChanged && current == screens { return }
            screens = current
            message = nil
            let off = screens.filter { !$0.online }
            if off != remembered && screens.contains(where: \.active) { save(off) }
            if screens.contains(where: \.online) { attemptedRecovery = false }
            if !attemptedRecovery, !screens.contains(where: \.online), let laptop = off.first(where: \.builtIn) {
                recovery?.cancel()
                recovery = Task {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, busy == nil,
                          let live = try? hardware.read(remembered: remembered),
                          !live.contains(where: \.online) else { return }
                    attemptedRecovery = true
                    toggle(laptop, on: true)
                }
            }
        } catch { message = error.localizedDescription }
    }

    func toggle(_ screen: Display, on: Bool) {
        guard busy == nil, screen.online != on else { return }
        busy = screen.id
        message = nil
        do {
            try hardware.set(screen, enabled: on, remembered: remembered)
            if !on { save(remembered + [screen]) }
        } catch {
            busy = nil
            refresh()
            message = error.localizedDescription
            return
        }
        Task {
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(250))
                if let state = try? hardware.read(remembered: remembered),
                   state.contains(where: { ($0.id == screen.id || (screen.uuid != nil && $0.uuid == screen.uuid)) && $0.online == on }) {
                    busy = nil
                    refresh()
                    return
                }
            }
            busy = nil
            refresh()
            message = "Couldn’t confirm the change. Check the cable or reconnect the display."
        }
    }
}

struct DisplayPanel: View {
    @ObservedObject var model: DisplayModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Shhhcreen").font(.headline)
                Spacer()
                Text("\(model.screens.filter(\.online).count) on")
                    .foregroundStyle(.secondary).font(.subheadline)
            }
            VStack(spacing: 0) {
                ForEach(model.screens) { screen in
                    if screen.id != model.screens.first?.id { Divider().padding(.leading, 50) }
                    row(screen)
                }
            }
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
            if let message = model.message {
                Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else if model.screens.contains(where: \.mirrored) {
                Text("Turn off mirroring to switch screens independently.").foregroundStyle(.secondary)
            } else if model.screens.count <= 1 {
                Text("Connect another display to switch screens.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Display Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
        .font(.callout).padding(16).frame(width: 322)
        .onAppear { model.refresh() }
        // Unplugging an already-disabled monitor may not trigger a screen change notification.
        .task(id: hasOfflineMonitor) {
            while hasOfflineMonitor {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                model.refresh(onlyIfChanged: true)
            }
        }
    }

    private var hasOfflineMonitor: Bool {
        model.screens.contains { !$0.online && !$0.builtIn }
    }

    private func row(_ screen: Display) -> some View {
        let allowed = !screen.online || screen.mayTurnOff(in: model.screens)
        let duplicate = model.screens.filter { $0.name == screen.name }.count > 1
        let title = screen.name + (duplicate ? " · \(screen.id)" : "")
        let subtitle = !screen.online ? "Off" : screen.mirrored ? "Mirrored" : screen.main ? "Main display" : "Extended display"
        return HStack(spacing: 10) {
            Image(systemName: screen.builtIn ? "laptopcomputer" : "display")
                .font(.system(size: 21)).frame(width: 31)
                .foregroundStyle(screen.online && allowed ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).lineLimit(2)
                    .foregroundStyle(allowed ? Color.primary : Color.secondary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if model.busy == screen.id {
                ProgressView().controlSize(.small).frame(width: 38)
            } else {
                Toggle(title, isOn: Binding(get: { screen.online }, set: { model.toggle(screen, on: $0) }))
                    .labelsHidden().toggleStyle(.switch).disabled(!allowed || model.busy != nil)
                    // A disabled switch that is on keeps the accent colour in the focused popover.
                    .tint(allowed ? .accentColor : .gray)
                    .help(allowed ? "Turn \(title) \(screen.online ? "off" : "on")" : "One independent display must stay on.")
            }
        }.padding(11)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel = NSPopover()
    private let model = DisplayModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let icon = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Shhhcreen")
        icon?.isTemplate = true
        item.button?.image = icon
        item.button?.toolTip = "Shhhcreen"
        item.button?.target = self
        item.button?.action = #selector(showPanel)
        panel.behavior = .transient
        let host = NSHostingController(rootView: DisplayPanel(model: model))
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func refresh() { model.refresh() }

    @objc private func showPanel() {
        if panel.isShown { panel.performClose(nil); return }
        guard let button = item.button else { return }
        model.refresh()
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.contentViewController?.view.window?.makeKey()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !panel.isShown { showPanel() }
        return true
    }
}

@MainActor func run() throws {
    if CommandLine.arguments.contains("--check") {
        let devices = try DisplayHardware().read(remembered: [])
        for device in devices {
            print("\(device.name): \(device.online ? "on" : "off"), may turn off: \(device.mayTurnOff(in: devices))")
        }
    } else if CommandLine.arguments.contains("--self-test") {
        let laptop = Display(id: 1, uuid: "A", name: "Laptop", builtIn: true)
        let monitor = Display(id: 2, uuid: "B", name: "Monitor", builtIn: false)
        let online = [laptop, monitor]
        precondition(!laptop.mayTurnOff(in: [laptop]))
        precondition(monitor.mayTurnOff(in: online) && laptop.mayTurnOff(in: online))
        var asleep = monitor
        asleep.active = false
        precondition(!laptop.mayTurnOff(in: [laptop, asleep]))
        var mirror = monitor
        mirror.mirrored = true
        precondition(!mirror.mayTurnOff(in: [laptop, mirror]))
        let ports: [UInt32: String] = [1: "A", 2: "", 3: "B", 4: ""]
        let off = mergeDisplays(online: [laptop], remembered: [monitor], ports: ports) { _ in false }
        precondition(off.count == 2 && off[1].id == 3 && !off[1].online)
        precondition(!laptop.mayTurnOff(in: off))
        precondition(mergeDisplays(online: online, remembered: [monitor], ports: ports) { _ in false } == online)
        precondition(mergeDisplays(online: [laptop], remembered: [monitor], ports: [1: "A"]) { _ in false } == [laptop])
        let other = Display(id: 4, uuid: "C", name: "Other", builtIn: false)
        let remaining = mergeDisplays(online: [laptop], remembered: [monitor, other],
                                      ports: [1: "A", 2: "", 4: ""]) { $0 == 2 }
        precondition(remaining.map(\.id) == [1, 4] && !remaining[1].online)
        precondition(mergeDisplays(online: [laptop], remembered: [monitor], ports: [2: "D"]) { _ in false } == [laptop])
        print("Display safety and reconnection tests passed.")
    } else {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

try MainActor.assumeIsolated { try run() }
