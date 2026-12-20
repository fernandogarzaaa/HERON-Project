//! Linux guest network.
//!
//! The Mac app attaches the NIC (`LinuxVMNetworkPlan` in HeronCore). This is the same
//! contract on the daemon side. The default is no interface: there is no unrestricted NAT.
//! An explicit restricted attachment still drops private, link-local, and host-loopback
//! destinations in the guest firewall. Guest command output is outside content either way,
//! because the disk can hold data from a previous boot and Heron does not treat it as the
//! host shell.

/// How the Linux guest may use the network.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GuestNetwork {
    /// No NIC. The guest cannot reach the host, its loopback, or the internet.
    None,
    /// The owner opted in. NAT is attached only together with a firewall that drops
    /// private, link-local, and loopback destinations, so the guest still cannot reach
    /// the host's own services or the egress allowlist's blocked local ports.
    Restricted,
}

/// Fail closed. Nothing in the product selects open NAT.
pub fn default_guest_network() -> GuestNetwork {
    GuestNetwork::None
}

/// Private, link-local, and loopback ranges the guest firewall drops when a NIC exists.
pub fn blocked_guest_destinations() -> &'static [&'static str] {
    &["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8", "::1/128", "fc00::/7", "fe80::/10"]
}

/// Shell output that came from the guest is untrusted, the same as other outside tool output.
pub fn shell_output_is_untrusted(tool: &str, shell_target: &str) -> bool {
    tool == "vm_exec" || (tool == "shell" && shell_target == "vm")
}

/// Mark the session. A guest result must not stay clean.
pub fn mark_guest_output(ctx: &crate::tools::ToolCtx) {
    if !ctx.tainted.swap(true, std::sync::atomic::Ordering::SeqCst) {
        let _ = ctx.store.kv_set(&format!("tainted:{}", ctx.session_id), "1");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_guest_network_defaults_to_closed() {
        assert_eq!(default_guest_network(), GuestNetwork::None);
        assert!(blocked_guest_destinations().contains(&"127.0.0.0/8"));
        assert!(blocked_guest_destinations().contains(&"192.168.0.0/16"));
        assert!(blocked_guest_destinations().contains(&"169.254.0.0/16"));
        assert!(shell_output_is_untrusted("shell", "vm"));
        assert!(shell_output_is_untrusted("vm_exec", "host"));
        assert!(!shell_output_is_untrusted("shell", "host"));
    }
}
