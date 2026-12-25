//! What a VM may see of the host disk, and where its own disks may live.
//!
//! A shared folder has to be an existing directory inside the working folder.
//! It is refused when it is, contains, or sits inside Heron's home, a personal
//! store, or a secret-named path. Ephemeral clones live only under
//! `~/.heron/vms/ephemeral/<task_id>/`.

use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::path::{Component, Path, PathBuf};

pub const DEFAULT_CPU: u32 = 4;
pub const DEFAULT_MEMORY_MIB: u32 = 4096;
pub const DEFAULT_DISK_GIB: u32 = 32;
pub const EPHEMERAL_CPU: u32 = 2;
pub const EPHEMERAL_MEMORY_MIB: u32 = 2048;

const PERSONAL: &[&str] = &[
    "Library/Keychains",
    "Library/Cookies",
    "Library/Safari",
    "Library/Messages",
    "Library/Mail",
];
const DOT_DIRS: &[&str] = &[".ssh", ".aws", ".gnupg", ".kube", ".docker"];
const RESERVED_IDS: &[&str] = &["golden", "images", "ephemeral"];

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct VmResources {
    pub cpu: u32,
    pub memory_mib: u32,
    pub disk_gib: u32,
}

impl Default for VmResources {
    fn default() -> Self {
        Self {
            cpu: DEFAULT_CPU,
            memory_mib: DEFAULT_MEMORY_MIB,
            disk_gib: DEFAULT_DISK_GIB,
        }
    }
}

impl VmResources {
    pub fn ephemeral_default() -> Self {
        Self {
            cpu: EPHEMERAL_CPU,
            memory_mib: EPHEMERAL_MEMORY_MIB,
            disk_gib: DEFAULT_DISK_GIB,
        }
    }

    pub fn validate(&self) -> Result<()> {
        if !(1..=8).contains(&self.cpu) {
            bail!("CPU count must be from 1 to 8");
        }
        if !(1024..=8192).contains(&self.memory_mib) || !self.memory_mib.is_multiple_of(256) {
            bail!("memory must be a multiple of 256 MiB, from 1024 to 8192");
        }
        if !(8..=128).contains(&self.disk_gib) {
            bail!("disk size must be from 8 to 128 GiB");
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ShareGrant {
    pub host_path: String,
    #[serde(default)]
    pub read_only: bool,
}

pub struct ShareContext<'a> {
    pub workspace: &'a Path,
    pub heron_home: &'a Path,
    pub user_home: Option<&'a Path>,
}

pub fn check_share(path: &Path, ctx: &ShareContext<'_>) -> Result<()> {
    if path.as_os_str().is_empty() {
        bail!("a shared folder needs a path");
    }
    if !path.is_absolute() || path.components().any(|c| matches!(c, Component::ParentDir)) {
        bail!("a shared folder must be an absolute path inside the working folder");
    }
    if !path.is_dir() {
        bail!("a shared folder must be an existing directory");
    }
    let share = concrete(path);
    let workspace = concrete(ctx.workspace);
    if share != workspace && !share.starts_with(&workspace) {
        bail!("only a directory inside the working folder can be shared");
    }
    if share
        .components()
        .any(|c| matches!(c, Component::Normal(name) if secret_component(&name.to_string_lossy())))
    {
        bail!("that path is named like a secret, so it cannot be shared");
    }
    for secret in secret_roots(ctx) {
        if overlaps(&share, &secret) {
            bail!(
                "that folder would expose {} and cannot be shared",
                secret.display()
            );
        }
    }
    Ok(())
}

pub fn validate_task_id(task_id: &str) -> Result<()> {
    if (1..=64).contains(&task_id.len())
        && task_id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        return Ok(());
    }
    bail!("task id must be 1 to 64 letters, digits, dashes or underscores");
}

pub fn validate_vm_id(id: &str) -> Result<()> {
    validate_task_id(id)?;
    if RESERVED_IDS.contains(&id) {
        bail!("vm id '{id}' is reserved");
    }
    Ok(())
}

/// The only directory teardown may delete for this task.
pub fn ephemeral_dir(home: &Path, task_id: &str) -> Result<PathBuf> {
    validate_task_id(task_id)?;
    let root = home.join("vms").join("ephemeral");
    let dir = root.join(task_id);
    if dir.parent() != Some(root.as_path()) {
        bail!(
            "refusing to use an ephemeral path outside {}",
            root.display()
        );
    }
    Ok(dir)
}

pub fn machine_dir(home: &Path, id: &str) -> Result<PathBuf> {
    validate_vm_id(id)?;
    Ok(home.join("vms").join("linux").join(id))
}

pub fn golden_disk(home: &Path) -> PathBuf {
    home.join("vms")
        .join("linux")
        .join("golden")
        .join("disk.img")
}

pub fn image_dir(home: &Path) -> PathBuf {
    home.join("vms").join("linux").join("images")
}

fn concrete(path: &Path) -> PathBuf {
    dunce::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

fn overlaps(share: &Path, secret: &Path) -> bool {
    share == secret || secret.starts_with(share) || share.starts_with(secret)
}

fn secret_roots(ctx: &ShareContext<'_>) -> Vec<PathBuf> {
    let mut roots = vec![ctx.heron_home.to_path_buf()];
    if let Some(user) = ctx.user_home {
        roots.extend(DOT_DIRS.iter().map(|name| user.join(name)));
        roots.extend(PERSONAL.iter().map(|rel| user.join(rel)));
    }
    roots
}

/// A macOS desktop VM has no host shell. A tainted run cannot mount a host folder.
/// Ephemeral clones never receive a share. `gui_action` is the action name when `op` is `gui`.
pub fn guard_vm_isolation(
    kind: &str,
    op: &str,
    tainted: bool,
    share_count: usize,
    gui_action: Option<&str>,
) -> Result<()> {
    if kind == "macos_desktop" && op == "exec" {
        bail!("the macOS desktop VM has no shell, so Heron will not run this on the host");
    }
    if kind == "macos_desktop" && gui_action == Some("launch_browser") {
        bail!("the macOS desktop VM has no browser launcher, so Heron will not touch the host");
    }
    if op == "spawn_ephemeral" && share_count > 0 {
        bail!("an ephemeral VM cannot mount a host folder");
    }
    if tainted && share_count > 0 && matches!(op, "create" | "shares" | "spawn_ephemeral") {
        bail!("a tainted run cannot mount a host folder into the VM");
    }
    Ok(())
}

pub fn secret_component(name: &str) -> bool {
    let n = name.to_ascii_lowercase();
    const EXACT: &[&str] = &[
        ".ssh",
        ".aws",
        ".gnupg",
        ".kube",
        ".docker",
        ".env",
        ".netrc",
        ".npmrc",
        ".pypirc",
        ".git-credentials",
        ".heron-signing",
        "heron-signing",
        "credentials",
        "credentials.json",
        "credentials.toml",
        "secrets.json",
        "heron.db",
        "heron.db-wal",
        "heron.db-shm",
        "keychains",
        "id_rsa",
        "id_ed25519",
        "id_ecdsa",
        "id_rsa.pub",
        "id_ed25519.pub",
        "id_ecdsa.pub",
    ];
    EXACT.contains(&n.as_str())
        || n.starts_with(".env.")
        || n.ends_with(".pem")
        || n.ends_with(".key")
        || n.ends_with(".p8")
        || n.ends_with(".p12")
        || n.ends_with(".pfx")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn layout() -> (tempfile::TempDir, PathBuf, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let workspace = dir.path().join("ws");
        let heron = dir.path().join("home");
        let user = dir.path().join("user");
        std::fs::create_dir_all(&workspace).unwrap();
        std::fs::create_dir_all(&heron).unwrap();
        std::fs::create_dir_all(user.join(".ssh")).unwrap();
        std::fs::create_dir_all(user.join("Library/Keychains")).unwrap();
        std::fs::create_dir_all(user.join("Work")).unwrap();
        (dir, workspace, heron, user)
    }

    #[test]
    fn shares_stay_inside_the_workspace_and_off_secret_paths() {
        let (_dir, workspace, heron, user) = layout();
        let ctx = ShareContext {
            workspace: &workspace,
            heron_home: &heron,
            user_home: Some(&user),
        };
        assert!(check_share(&workspace, &ctx).is_ok());
        std::fs::create_dir_all(workspace.join("notes")).unwrap();
        assert!(check_share(&workspace.join("notes"), &ctx).is_ok());
        for bad in [
            workspace.join(".env"),
            workspace.join(".ssh"),
            workspace.join("id_rsa"),
            workspace.join("keys.pem"),
        ] {
            if bad.extension().is_some()
                || bad.file_name().unwrap() == ".env"
                || bad.file_name().unwrap() == "id_rsa"
            {
                std::fs::write(&bad, "x").unwrap();
            } else {
                std::fs::create_dir_all(&bad).unwrap();
            }
            assert!(check_share(&bad, &ctx).is_err(), "{}", bad.display());
        }
        assert!(check_share(&heron, &ctx).is_err());
        assert!(check_share(&user, &ctx).is_err());
        assert!(check_share(&user.join(".ssh"), &ctx).is_err());
        assert!(check_share(&user.join("Library/Keychains"), &ctx).is_err());
        assert!(
            check_share(&user.join("Work"), &ctx).is_err(),
            "outside the working folder"
        );
        assert!(check_share(Path::new("notes"), &ctx).is_err());
        assert!(check_share(&workspace.join("..").join("home"), &ctx).is_err());
    }

    #[test]
    fn ephemeral_ids_cannot_escape_their_directory() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let ok = ephemeral_dir(&home, "task_1").unwrap();
        assert_eq!(ok, home.join("vms").join("ephemeral").join("task_1"));
        for bad in [
            "",
            "../linux",
            "a/b",
            "a\\b",
            ".",
            "..",
            "golden",
            "task.1",
            "has space",
        ] {
            if bad == "golden" {
                assert!(validate_vm_id(bad).is_err());
            }
            if bad != "golden" {
                assert!(ephemeral_dir(&home, bad).is_err(), "{bad}");
            }
        }
        assert!(
            ephemeral_dir(&home, "golden").is_ok(),
            "golden is a fine task id; it is not a vm id"
        );
        assert!(validate_vm_id("linux").is_ok());
        assert!(validate_vm_id("images").is_err());
    }

    #[test]
    fn tainted_runs_cannot_mount_host_folders_or_leave_the_guest() {
        assert!(guard_vm_isolation("macos_desktop", "shares", true, 1, None).is_err());
        assert!(guard_vm_isolation("linux", "create", true, 1, None).is_err());
        assert!(guard_vm_isolation("macos_desktop", "shares", false, 1, None).is_ok());
        assert!(guard_vm_isolation("macos_desktop", "spawn_ephemeral", false, 1, None).is_err());
        assert!(guard_vm_isolation("linux", "spawn_ephemeral", false, 0, None).is_ok());
        let shell = guard_vm_isolation("macos_desktop", "exec", false, 0, None).unwrap_err();
        assert!(shell.to_string().contains("no shell"));
        assert!(shell.to_string().contains("will not run this on the host"));
        let browser = guard_vm_isolation("macos_desktop", "gui", false, 0, Some("launch_browser"))
            .unwrap_err();
        assert!(browser.to_string().contains("will not touch the host"));
        assert!(guard_vm_isolation("macos_desktop", "gui", true, 0, Some("click")).is_ok());
        assert!(guard_vm_isolation("linux", "exec", true, 0, None).is_ok());
    }

    #[test]
    fn resources_reject_anything_outside_the_safe_range() {
        assert!(VmResources::default().validate().is_ok());
        assert!(VmResources {
            cpu: 0,
            ..VmResources::default()
        }
        .validate()
        .is_err());
        assert!(VmResources {
            cpu: 9,
            ..VmResources::default()
        }
        .validate()
        .is_err());
        assert!(VmResources {
            memory_mib: 512,
            ..VmResources::default()
        }
        .validate()
        .is_err());
        assert!(VmResources {
            memory_mib: 1000,
            ..VmResources::default()
        }
        .validate()
        .is_err());
        assert!(VmResources {
            disk_gib: 4,
            ..VmResources::default()
        }
        .validate()
        .is_err());
        assert!(VmResources {
            memory_mib: 8192,
            ..VmResources::default()
        }
        .validate()
        .is_ok());
    }

    #[cfg(unix)]
    #[test]
    fn a_symlink_that_leaves_the_workspace_is_refused() {
        let (_dir, workspace, heron, user) = layout();
        let ctx = ShareContext {
            workspace: &workspace,
            heron_home: &heron,
            user_home: Some(&user),
        };
        let link = workspace.join("escape");
        std::os::unix::fs::symlink(user.join(".ssh"), &link).unwrap();
        assert!(check_share(&link, &ctx).is_err());
    }
}

#[cfg(test)]
#[path = "../bug_props/vm.rs"]
mod bug_props;
