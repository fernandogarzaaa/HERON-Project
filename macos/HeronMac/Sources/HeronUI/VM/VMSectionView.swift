import SwiftUI
import HeronText
import Virtualization
import HeronCore

struct VMConsoleView: NSViewRepresentable {
    let machine: VZVirtualMachine?
    var locksDisplaySize = false
    var onView: ((VZVirtualMachineView) -> Void)?

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let view = VZVirtualMachineView()
        view.capturesSystemKeys = false
        view.automaticallyReconfiguresDisplay = !locksDisplaySize
        view.virtualMachine = machine
        onView?(view)
        return view
    }

    func updateNSView(_ view: VZVirtualMachineView, context: Context) {
        view.capturesSystemKeys = false
        view.automaticallyReconfiguresDisplay = !locksDisplaySize
        if view.virtualMachine !== machine {
            view.virtualMachine = machine
        }
        onView?(view)
    }
}

struct VMSectionView: View {
    @State private var store: VMStore
    @State private var kind: VMBackendKind = .linux
    private let workspace: String

    init(workspace: String) {
        self.workspace = workspace
        _store = State(initialValue: VMStore(backend: VMHost.shared.linux, workspace: workspace))
    }

    init(store: VMStore) {
        self.workspace = store.workspace
        _store = State(initialValue: store)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            kindPicker
            controlsBody
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await store.refresh() }
    }

    private var kindPicker: some View {
        HSegments("VM", selection: $kind, VMBackendKind.allCases, showsTitle: true, name: \.title)
        .onChange(of: kind) { _, newKind in
            let backend: any HeronVMBackend = newKind == .linux ? VMHost.shared.linux : VMHost.shared.macosDesktop
            store = VMStore(backend: backend, workspace: workspace)
            Task { await store.refresh() }
        }
    }

    private var noun: String { kind == .macOSDesktop ? "macOS desktop" : "Linux" }

    private var controlsBody: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            status
            if let fraction = store.installFraction {
                ProgressView(value: fraction) {
                    Text(store.installPhase.isEmpty ? "Installing" : store.installPhase).font(HeronFont.callout)
                }
            }
            console
            controls
            resources
            shares
            ephemeral
            Text(kind == .macOSDesktop
                ? "Create downloads an IPSW and installs it in this VM. Pixel actions stay inside the guest console and never touch this Mac's desktop. A tainted run cannot add a shared folder."
                : "Shell commands use this VM when shell_backend is \"vm\". Pixel actions are the vm_gui tool. Both go through the same permission prompts as every other tool.")
                .font(HeronFont.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            SectionLabel("Status")
            if let selected = store.selected {
                Text("\(selected.id) · \(selected.power.rawValue)").font(HeronFont.mono)
                Text(selected.message).font(HeronFont.callout).foregroundStyle(.secondary)
            } else {
                Text("No \(noun) VM yet.").font(HeronFont.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var console: some View {
        SectionLabel("Console")
        if let machine = store.machine() {
            VMConsoleView(machine: machine, locksDisplaySize: kind == .macOSDesktop) { view in
                store.attachConsole(view)
            }
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            Text("The console appears when a \(noun) VM is running.")
                .font(HeronFont.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        }
    }

    private var controls: some View {
        HStack {
            Button("Create") { Task { await store.create() } }.buttonStyle(HButtonStyle(.primary)).disabled(!store.canCreate)
            let power = store.selected?.power
            Button("Boot") { Task { await store.boot() } }.buttonStyle(HButtonStyle(.secondary)).disabled(power != .stopped && power != .error)
            Button("Pause") { Task { await store.pause() } }.buttonStyle(HButtonStyle(.secondary)).disabled(power != .running)
            Button("Resume") { Task { await store.resume() } }.buttonStyle(HButtonStyle(.secondary)).disabled(power != .paused)
            Button("Stop") { Task { await store.stop() } }.buttonStyle(HButtonStyle(.secondary)).disabled(!store.booting && power != .starting && power != .running && power != .paused)
            Button("Reset") { Task { await store.reset() } }.buttonStyle(HButtonStyle(.secondary)).disabled(power == nil)
        }
    }

    private var resources: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Resources")
            Stepper("CPU \(store.cpu)", value: $store.cpu, in: 1...8)
            Stepper("Memory \(store.memoryGiB) GB", value: $store.memoryGiB, in: 1...8)
            Stepper("Disk \(store.diskGiB) GB", value: $store.diskGiB, in: 8...128).disabled(store.diskIsFixed)
            Button("Apply") { Task { await store.applyResources() } }.buttonStyle(HButtonStyle(.secondary))
            Text("Defaults are 4 CPU, 4 GB and a 32 GB sparse disk. Memory stays at or below 8 GB on this Mac. The disk keeps the size it is created with.")
                .font(HeronFont.callout).foregroundStyle(.secondary)
        }
    }

    private var shares: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Shared folders")
            HStack {
                TextField("Folder inside the working folder", text: $store.sharePath)
                Button("Share") { Task { await store.addShare() } }.buttonStyle(HButtonStyle(.secondary))
            }
            Button("Share the working folder") { Task { await store.shareWorkspace() } }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(workspace.isEmpty)
            ForEach(store.selected?.shares ?? []) { grant in
                HStack {
                    Text(grant.hostPath).font(HeronFont.mono).lineLimit(1)
                    Spacer()
                    Button("Remove") { Task { await store.removeShare(grant.hostPath) } }.buttonStyle(HButtonStyle(.secondary))
                }
            }
            Text("Nothing is shared until you add it. Heron's home, Keychain, ~/.ssh and secret-named paths are refused.")
                .font(HeronFont.callout).foregroundStyle(.secondary)
        }
    }

    private var ephemeral: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Ephemeral task")
            HStack {
                TextField("Task id", text: $store.taskId)
                Button("Spawn") { Task { await store.spawnTask() } }.buttonStyle(HButtonStyle(.secondary))
                Button("Tear down") { Task { await store.teardownTask() } }.buttonStyle(HButtonStyle(.secondary))
            }
            Button("Save workspace VM as golden image") { Task { await store.saveGolden() } }.buttonStyle(HButtonStyle(.secondary))
            Text(kind == .macOSDesktop
                ? "Spawn clones the golden macOS disk and auxiliary storage with APFS copy-on-write, gives the clone a new machine identifier, and deletes only that folder when the task ends."
                : "Spawn clones the golden disk with APFS copy-on-write under ~/.heron/vms/ephemeral and deletes only that folder when the task ends.")
                .font(HeronFont.callout).foregroundStyle(.secondary)
        }
    }
}
