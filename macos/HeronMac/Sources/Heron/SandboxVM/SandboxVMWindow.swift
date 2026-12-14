import AppKit
import HeronCore
import SwiftUI
import UniformTypeIdentifiers
import Virtualization

/// The sandbox Mac window (heron-copilot-display.md §5): create, install, start, stop, delete,
/// save and reset the clean state, the shared folder, clipboard and network, and which desktop
/// Heron drives. Shown only when `heron.sandboxVM.enabled` is on.
struct SandboxVMScene: Scene {
    var body: some Scene {
        Window("Sandbox Mac", id: "sandbox-vm") {
            SandboxVMRoot()
                .frame(minWidth: 720, minHeight: 520)
        }
    }
}

struct SandboxVMCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            if SandboxVM.enabled(.standard) {
                Button("Sandbox Mac…") { openWindow(id: "sandbox-vm") }
            }
        }
    }
}

struct SandboxVMRoot: View {
    var body: some View {
        if let refusal = VMHost.refusal() {
            Text(refusal).font(.title3).padding(40)
        } else if !SandboxVM.enabled(.standard) {
            Text("The sandbox Mac is off.").padding(40)
        } else {
            #if arch(arm64)
            SandboxVMList()
            #else
            Text(SandboxVM.intelMessage).padding(40)
            #endif
        }
    }
}

#if arch(arm64)

@MainActor
final class SandboxVMStore: ObservableObject {
    let library = VMLibrary()
    @Published var machines: [SandboxMachine] = []
    @Published var error: String?
    @Published var target = DesktopTarget(stored: UserDefaults.standard.string(forKey: DesktopTarget.key))

    init() { reload() }

    func reload() {
        let existing = Dictionary(uniqueKeysWithValues: machines.map { ($0.spec.name, $0) })
        machines = library.list().map { existing[$0.name] ?? SandboxMachine(spec: $0, library: library) }
    }

    func create(name: String) {
        do {
            let d = VMHost.defaults()
            try library.create(VMSpec(name: name, cpus: d.cpus, memoryGB: d.memoryGB))
            reload()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func delete(_ machine: SandboxMachine) {
        do {
            try library.delete(machine.spec.name, state: machine.state)
            if target == .sandbox(machine.spec.name) { setTarget(.host) }
            machines.removeAll { $0 === machine }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func run(_ body: () throws -> Void) {
        do { try body() } catch { self.error = error.localizedDescription }
    }

    /// Which desktop Heron's driver acts on. Switching ends any live permit (DesktopTarget).
    func setTarget(_ target: DesktopTarget) {
        self.target = target
        UserDefaults.standard.set(target.stored, forKey: DesktopTarget.key)
    }
}

struct SandboxVMList: View {
    @StateObject private var store = SandboxVMStore()
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A clean Mac for risky or throwaway jobs. It isn't a copy of this Mac: you install macOS in it and sign in to only what you choose. Apple's licence allows two per Mac.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Name", text: $newName).frame(width: 220)
                Button("Create") { store.create(name: newName); newName = "" }
                    .disabled(newName.isEmpty || store.machines.count >= SandboxVM.maxMachines)
                Spacer()
                Picker("Heron drives", selection: Binding(get: { store.target.stored }, set: { store.setTarget(DesktopTarget(stored: $0)) })) {
                    Text("This Mac").tag("host")
                    ForEach(store.machines, id: \.spec.name) { m in Text(m.spec.name).tag("vm:\(m.spec.name)") }
                }.frame(width: 260)
            }
            if let error = store.error { Text(error).foregroundStyle(.red) }
            List(store.machines, id: \.spec.name) { machine in
                SandboxVMRow(machine: machine, store: store)
            }
        }
        .padding(20)
    }
}

struct SandboxVMRow: View {
    @ObservedObject var machine: SandboxMachine
    let store: SandboxVMStore
    @State private var showScreen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(machine.spec.name).font(.headline)
                Text(machine.state.rawValue.replacingOccurrences(of: "_", with: " ")).foregroundStyle(.secondary)
                if machine.guestConnected { Text("· Heron's helper connected").foregroundStyle(.secondary) }
                Spacer()
                switch machine.state {
                case .notInstalled:
                    Button("Install latest macOS") { Task { await machine.install(ipsw: nil) } }
                    Button("Install from IPSW…") { if let url = pickFile() { Task { await machine.install(ipsw: url) } } }
                case .installing:
                    ProgressView(value: machine.installProgress).frame(width: 160)
                case .stopped:
                    Button("Start") { Task { await machine.start(); showScreen = true } }
                    Button("Save clean state") { store.run { try store.library.saveClean(machine.spec.name, state: machine.state) } }
                    Button("Reset to clean") { store.run { try store.library.resetToClean(machine.spec.name, state: machine.state) } }
                        .disabled(!store.library.hasCleanState(machine.spec.name))
                    Button("Delete", role: .destructive) { store.delete(machine) }
                case .running:
                    Button(showScreen ? "Hide screen" : "Show screen") { showScreen.toggle() }
                    Button("Stop") { Task { await machine.stop() } }
                case .starting, .stopping:
                    ProgressView().controlSize(.small)
                }
            }
            if machine.state == .stopped || machine.state == .notInstalled {
                HStack {
                    Button(machine.spec.sharedFolder.map { "Shared: \(URL(fileURLWithPath: $0).lastPathComponent)" } ?? "Share a folder…") {
                        var spec = machine.spec
                        spec.sharedFolder = pickFolder()?.path
                        machine.update(spec)
                    }
                    Toggle("Read-only", isOn: Binding(get: { machine.spec.sharedReadOnly }, set: { v in var s = machine.spec; s.sharedReadOnly = v; machine.update(s) }))
                        .disabled(machine.spec.sharedFolder == nil)
                    Toggle("Clipboard", isOn: Binding(get: { machine.spec.clipboard }, set: { v in var s = machine.spec; s.clipboard = v; machine.update(s) }))
                    Toggle("Network", isOn: Binding(get: { machine.spec.network }, set: { v in var s = machine.spec; s.network = v; machine.update(s) }))
                }
                .toggleStyle(.checkbox)
            }
            if let error = machine.lastError { Text(error).foregroundStyle(.red).font(.caption) }
            if showScreen, machine.state == .running, let vm = machine.vm {
                VMScreen(vm: vm).frame(minHeight: 360)
            }
        }
        .padding(.vertical, 6)
    }

    private func pickFile() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "ipsw") ?? .data]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func pickFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// The guest's screen in a Heron window.
struct VMScreen: NSViewRepresentable {
    let vm: VZVirtualMachine

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let view = VZVirtualMachineView()
        view.capturesSystemKeys = false
        view.virtualMachine = vm
        return view
    }

    func updateNSView(_ view: VZVirtualMachineView, context: Context) {
        view.virtualMachine = vm
    }
}

#endif
