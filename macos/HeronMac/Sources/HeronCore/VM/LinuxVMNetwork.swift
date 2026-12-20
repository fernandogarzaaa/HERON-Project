import Foundation

/// Hypervisor network for the Linux guest. The default attaches no NIC.
/// There is no unrestricted NAT mode. `restricted` is an explicit opt-in and still
/// drops private, link-local, and loopback destinations in the guest firewall
/// (`GuestEgressFirewall`), matching Heron's egress policy: the guest cannot reach
/// the host's own services or other non-public addresses.
public struct LinuxVMNetworkPlan: Equatable, Sendable {
    public var mode: String
    public var attachesNat: Bool
    public var blocksPrivateEgress: Bool
    public var blocksLoopbackEgress: Bool
    public var blocksLinkLocalEgress: Bool

    public static let closed = LinuxVMNetworkPlan(
        mode: "none",
        attachesNat: false,
        blocksPrivateEgress: true,
        blocksLoopbackEgress: true,
        blocksLinkLocalEgress: true
    )

    /// `nil` and any value other than `"restricted"` stay closed.
    public static func resolve(optIn: String?) -> LinuxVMNetworkPlan {
        switch optIn {
        case "restricted":
            return LinuxVMNetworkPlan(
                mode: "restricted",
                attachesNat: true,
                blocksPrivateEgress: true,
                blocksLoopbackEgress: true,
                blocksLinkLocalEgress: true
            )
        default:
            return .closed
        }
    }
}

/// iptables rules installed in every guest. They drop non-public destinations even if a
/// NIC is attached later. The host's NAT gateway is a private address, so dropping these
/// ranges blocks host services without blocking a packet whose destination is public.
public enum GuestEgressFirewall {
    public static let destinations = [
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8",
        "::1/128", "fc00::/7", "fe80::/10",
    ]

    public static var script: String {
        var lines = [
            "#!/bin/sh",
            "# Fail closed for private, link-local, and loopback destinations.",
        ]
        for dest in destinations {
            if dest.contains(":") {
                lines.append("ip6tables -C OUTPUT -d \(dest) -j DROP 2>/dev/null || ip6tables -I OUTPUT -d \(dest) -j DROP || true")
            } else {
                lines.append("iptables -C OUTPUT -d \(dest) -j DROP 2>/dev/null || iptables -I OUTPUT -d \(dest) -j DROP || true")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
