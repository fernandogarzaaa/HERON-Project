# Heron macOS desktop VM

Heron.app can run a second Mac inside itself with Apple's Virtualization framework. The guest is a `VZVirtualMachine` configured as a Mac (`VZMacPlatformConfiguration`, `VZMacOSBootLoader`). The seam calls that pair `VZMacOSVirtualMachine`. The Rust daemon still decides what an agent may do. The app is the hypervisor. Nothing in this path posts clicks or keystrokes to the Mac you are sitting at.

This is a personal-use build. It is signed ad-hoc (`codesign --sign -`) or with the free self-signed certificate from `packaging/macos/make-signing-cert.sh`. It does not use a paid Apple Developer Program membership and it is not notarized. The app entitlement is `com.apple.security.virtualization` in `packaging/macos/Heron.entitlements`. `packaging/macos/build-app.sh` applies that file to `Heron.app` for the unsigned, self-signed, and Developer ID paths. The entitlement is what lets the app start a virtual machine. Notarization is not required for it.

The guest only runs on Apple silicon. On an Intel Mac the controls say the sandbox Mac needs Apple silicon.

## Layout

```
~/.heron/vms/macos/images/          IPSW restore images
~/.heron/vms/macos/desktop/         persistent desktop (disk.img, aux.img, hardware.bin, machine.bin)
~/.heron/vms/macos/golden/          golden disk, auxiliary storage, and hardware model
~/.heron/vms/ephemeral/<task_id>/   one copy-on-write clone per task, with a new machine identifier
```

`desktop` is the persistent id. `golden`, `images`, and `ephemeral` stay reserved. A task id is one component of letters, digits, `_`, or `-`, the same rule as the Linux clones.

## Install

Create downloads the latest IPSW `VZMacOSRestoreImage` supports on this Mac (or uses a file you already have), reads `VZMacOSConfigurationRequirements`, and installs with `VZMacOSInstaller`. Progress is reported while the image downloads and while macOS installs. The hardware model (`VZMacHardwareModel`) and auxiliary storage (`VZMacAuxiliaryStorage`) are saved next to the disk. The machine identifier (`VZMacMachineIdentifier`) is saved too. CPU and memory stay inside Heron's caps (8 CPUs, 8 GB) and are raised when the restore image's minimum is higher, up to that cap.

The console is a `VZVirtualMachineView` in Settings › Virtual Machine. It does not capture system keys. The guest display is 1280×800. Graphics are `VZMacGraphicsDeviceConfiguration`. The keyboard is a Mac keyboard plus a USB keyboard. The pointer is a USB screen-coordinate device, so a pixel has an absolute position, and a Mac trackpad. The network is NAT. Nothing is mounted until you add a folder.

## Pixels

`vm_gui` with `kind` `macos_desktop` sends `screenshot`, `click`, `double_click`, `type_text`, `key_press`, and `scroll` to that console view. Coordinates are guest pixels, origin at the top left. The view turns them into pointer and key events on itself. Heron does not call the host's event tap, and it does not move the host cursor. `launch_browser` and `vm_exec` are refused: this guest has no shell and no browser launcher, so Heron will not run them on the host instead.

The same permission effects as the Linux `vm_gui` tool apply. A tainted run asks before a mutating or outbound action. A VM result never clears taint.

## Clones

Stop the desktop and choose **Save workspace VM as golden image**. That APFS-clones `disk.img` and `aux.img` with `clonefile`. **Spawn** clones both into `~/.heron/vms/ephemeral/<task_id>/`, copies the hardware model, and writes a new machine identifier. The clone has no shared folders. **Tear down** stops it and deletes that directory only. A symlinked path is refused.

`vm_task` with `kind` `macos_desktop` is the agent tool for the same two operations.

## Shared folders

A grant has to be an existing directory inside the working folder, under the same secret-path rules as the Linux VM. The daemon checks this before the app does. A tainted run cannot add one, even when the path would otherwise be allowed. An ephemeral clone cannot have one. There is no clipboard bridge to the host.

## What CI runs

Rust tests use `MockRuntime`. Swift tests build the configuration plan, round-trip hardware-model and machine-identifier bytes, clone a disk and auxiliary file with `clonefile`, refuse tainted shares, and serialize GUI actions through a mock display. They do not start `VZVirtualMachine`. A boot against a real hypervisor runs only when `HERON_VM_BOOT=1`. CI does not set that.

```bash
HERON_VM_BOOT=1 swift test --package-path macos/HeronMac --filter testRealMacOSBootIsLocalOnly
```

That test is skipped unless the variable is set. Do not set it in CI. The Mac must already have an installed desktop at `~/.heron/vms/macos/desktop/`.
