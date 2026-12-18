# Heron Linux VM (Phase 1)

Heron.app runs its own ARM64 Linux virtual machine with Apple's Virtualization framework. The app is the hypervisor. The Rust daemon decides what an agent is allowed to do, then asks the app to do it. OrbStack and Docker are not involved.

This is a personal-use build. It is signed ad-hoc (`codesign --sign -`) or with the free self-signed certificate from `packaging/macos/make-signing-cert.sh`. It does not use a paid Apple Developer Program membership and it is not notarized. The app entitlement is `com.apple.security.virtualization` in `packaging/macos/Heron.entitlements`. The unsigned and self-signed paths in `packaging/macos/build-app.sh` both apply that file to `Heron.app` only, not to `heron-cli`.

The target machine is an Apple M5 MacBook Pro with 24 GB of RAM, macOS 27, and about 205 GB free. Defaults stay inside that: 4 CPUs, 4 GB of RAM, and a 32 GB sparse disk. Ephemeral task VMs default to 2 CPUs and 2 GB. Memory is capped at 8 GB.

## Layout

```
~/.heron/vms/linux/images/ubuntu-24.04-server-cloudimg-arm64.img
~/.heron/vms/linux/linux/          persistent workspace VM (disk, nvram, cloud-init seed)
~/.heron/vms/linux/golden/disk.img golden image used for clones
~/.heron/vms/ephemeral/<task_id>/  one copy-on-write clone per task
```

`linux`, `images`, and `golden` are reserved names and cannot be used as a VM id. A task id is one component of letters, digits, `_`, or `-`.

## Two backends, one seam

Swift `HeronVMBackend` (`macos/HeronMac/Sources/HeronCore/VM/`) and Rust `VmRuntime` (`src/vm/`) describe the same operations: create, boot, pause, resume, stop, reset, status, resources, shared folders, exec, GUI action, save golden image, spawn ephemeral, tear down.

`LinuxVMBackend` implements them with `VZVirtualMachine` on Apple silicon: EFI boot, a virtio block disk, a virtio NAT NIC, a virtio socket on port 5022, and virtiofs shares. `MacOSDesktopVMBackend` implements the same protocol and refuses every call. Phase 2 will fill that type with `VZMacOSVirtualMachine`, `VZMacPlatformConfiguration`, and `VZMacOSBootLoader` (an IPSW restore and a hardware model). No Phase 2 code runs today.

The daemon exposes the owner routes under `/api/vm` (loopback and the per-launch token; another device cannot call them) and an SSE stream at `GET /api/vm/events`. The Mac app polls `GET /api/vm/pending` and posts results. Agent tools do not talk to the hypervisor directly. They go through `Policy::decide`, then the bridge.

## Guest agent

Cloud-init installs `packaging/vm/guest-agent.py` and starts it on boot. The agent connects to the host over virtio-vsock and accepts one JSON line at a time.

Exec streams stdout, stderr, and an exit code:

```json
{"v":1,"id":"a","op":"exec","command":"uname -a","timeout_secs":30}
{"v":1,"id":"a","stream":"stdout","data":"Linux\n"}
{"v":1,"id":"a","stream":"stderr","data":""}
{"v":1,"id":"a","stream":"exit","code":0}
```

GUI actions are `screenshot`, `click`, `double_click`, `type_text`, `key_press`, `scroll`, and `launch_browser`. A browser id (`browser_id`) is a separate Chromium profile under `/tmp/heron-browsers/<id>`, so two tasks do not share cookies. The guest returns a structured error if `xdotool`, a screenshot tool, or a browser is not installed. It does not run anything on the Mac.

The console password inside the guest is `heron`. It is a local default for the VM display, not a host credential. Change it after the first boot.

## Ephemeral clones

Stop the workspace VM and choose **Save workspace VM as golden image**. That APFS-clones its disk to `golden/disk.img` with `clonefile` (a full copy only if `clonefile` fails). **Spawn** clones that golden file into `~/.heron/vms/ephemeral/<task_id>/disk.img` and boots it with its own NVRAM and MAC address. The clone has no shared folders. **Tear down** stops it and deletes that directory only. The id is checked before the delete, and a symlinked path is refused.

`vm_task` is the agent tool for the same two operations. It is `ProcessExec`, so a tainted run asks, and another device cannot approve it.

## Shared folders

Nothing is mounted until you add a folder. A grant has to be an existing directory inside the working folder. It is refused when the path is, contains, or sits inside any of:

- Heron's home (`~/.heron`)
- `~/.ssh`, `~/.aws`, `~/.gnupg`, `~/.kube`, `~/.docker`
- `~/Library/Keychains`, Cookies, Safari, Messages, or Mail
- a secret-named path (`.env`, `id_rsa`, `credentials.json`, `*.pem`, `*.key`, and the same set the file tools already refuse)

The daemon checks this before the app does, and the app checks again before it attaches a virtiofs device. There is no agent tool that adds a share.

## Policy

`shell_backend = "vm"` in `config.toml` sends the `shell` tool to the workspace VM. If the VM is down, or the setting is anything other than `host` or `vm`, the command is refused. It is not run on the Mac instead. An empty value, from an older config file, still means `host`.

`vm_exec` is the same command in a chosen VM (`task_id` selects an ephemeral clone). Its effect is `classify_shell`, the same function the host shell uses.

`vm_gui` classifies each action:

| Action | Effect |
| --- | --- |
| screenshot | local read |
| click, double-click, scroll, ordinary type and key | process exec |
| type that names a secret | sensitive write |
| type with a newline, or Return / Super / close-window keys | privileged |
| launch_browser | network egress |
| anything else | privileged |

Privileged and sensitive effects ask every time, including in Don't ask mode, and another device cannot approve them. A tainted run asks before any mutating or outbound GUI action. `vm_gui` results are treated as outside content, so a later action in that turn asks rather than getting looser. A VM result never clears taint. High-risk effects stay on the Mac; the phone's allow list is unchanged and does not include these effects.

Lifecycle buttons in Settings › Virtual Machine are owner actions. They are audited. They are not a way for the model to skip the gate.

## What CI runs

Rust tests use `MockRuntime`. Swift tests use `MockVMBackend`, the path rules, the frame codec, and a real `clonefile` of a tiny file. `LinuxVMBackend` is compiled. A boot against a real hypervisor runs only when `HERON_VM_BOOT=1`. CI does not set that.

## Boot it on the Mac

1. Build the unsigned app from the repo root:

   ```bash
   bash packaging/macos/build-app.sh --unsigned
   ```

   Confirm the entitlement:

   ```bash
   codesign -d --entitlements - dist/Heron.app | grep virtualization
   ```

2. Download an Ubuntu 24.04 arm64 cloud image (raw, not qcow2) and put it where Heron looks:

   ```bash
   mkdir -p ~/.heron/vms/linux/images
   curl -L -o ~/.heron/vms/linux/images/ubuntu-24.04-server-cloudimg-arm64.img \
     https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img
   ```

   A Debian qcow2 has to be converted first: `qemu-img convert -f qcow2 -O raw debian.qcow2 debian.img`.

3. Open `dist/Heron.app`. In Settings › Virtual Machine, leave the resources at 4 CPU / 4 GB / 32 GB, optionally share the working folder, and press Create, then Boot. The console view is the guest display. Sign in as `heron` / `heron` if you need the display. The first boot runs cloud-init and starts the guest agent.

4. For a browser inside the guest, run `/opt/heron/install-gui.sh` once in the VM (it installs Xvfb, xdotool, scrot, and Chromium). Stop the VM and press **Save workspace VM as golden image** before spawning task clones.

5. Point shell commands at the VM, then restart Heron so it rereads the file:

   ```toml
   # ~/.heron/config.toml
   [agent]
   shell_backend = "vm"
   ```

6. Ask Heron to run `uname -a`. Expect `aarch64` in the tool result. On the Mac, `ps` should not show that command. In Settings › Activity the call is audited like any other shell call.

7. Try to share `~/.ssh` or `~/Library/Keychains`. The button returns an error and the audit log says the share was denied.

8. Spawn a task with id `notes-1`. It should appear as its own running VM and should not list any shared folders. Tear it down and confirm `~/.heron/vms/ephemeral/notes-1` is gone and the golden image is still there.

9. The macOS desktop segment explains Phase 2 and does not start a VM.

To boot from a test instead of the app, on the Mac only:

```bash
HERON_VM_BOOT=1 swift test --package-path macos/HeronMac --filter testRealBootIsLocalOnly
```

That test is skipped unless the variable is set. Do not set it in CI.
