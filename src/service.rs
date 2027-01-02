//! The macOS login item that keeps Heron's scheduler running after the app quits.
//!
//! It is a LaunchAgent whose only job is `heron daemon`. That process already waits its turn for
//! the background lock, stays out of the way while Heron is open (see [`crate::handover`]), parks anything that needs approval, and holds subscription-login jobs until
//! the owner allows them. The plist names the binary and a log file. It holds no token and no key.

use anyhow::{bail, Context, Result};
use std::path::{Path, PathBuf};

pub const LABEL: &str = "app.heron.desktop.agent";

fn xml(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

/// The LaunchAgent plist. `binary` is this Heron, and `log` receives its stdout and stderr.
pub fn agent_plist(binary: &Path, log: &Path, home: &Path) -> String {
    let path = std::env::var("PATH").unwrap_or_else(|_| "/usr/bin:/bin:/usr/sbin:/sbin".into());
    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>{label}</string>
  <key>ProgramArguments</key>
  <array>
    <string>{binary}</string>
    <string>daemon</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>{log}</string>
  <key>StandardErrorPath</key>
  <string>{log}</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key>
    <string>{home}</string>
    <key>PATH</key>
    <string>{path}</string>
  </dict>
</dict>
</plist>
"#,
        label = LABEL,
        binary = xml(&binary.display().to_string()),
        log = xml(&log.display().to_string()),
        home = xml(&home.display().to_string()),
        path = xml(&path),
    )
}

/// The largest the login item's log may be when it starts.
const LOG_LIMIT: u64 = 5 * 1024 * 1024;

/// Empties the login item's log once it has grown too large. launchd appends to it and never trims it.
pub fn trim_log(log: &Path) {
    if std::fs::metadata(log).is_ok_and(|m| m.is_file() && m.len() > LOG_LIMIT) {
        if let Err(e) = std::fs::OpenOptions::new().write(true).open(log).and_then(|f| f.set_len(0)) {
            eprintln!("heron: {} could not be emptied: {e}", log.display());
        }
    }
}

pub fn plist_path(agents_dir: &Path) -> PathBuf {
    agents_dir.join(format!("{LABEL}.plist"))
}

/// Write the plist where launchd reads login items. The file is readable by the user and not writable
/// by anyone else. Nothing is started.
pub fn write_agent(agents_dir: &Path, binary: &Path, log: &Path, home: &Path) -> Result<PathBuf> {
    std::fs::create_dir_all(agents_dir).with_context(|| format!("creating {}", agents_dir.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(agents_dir, std::fs::Permissions::from_mode(0o755))?;
    }
    let path = plist_path(agents_dir);
    let body = agent_plist(binary, log, home);
    std::fs::write(&path, &body).with_context(|| format!("writing {}", path.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644))?;
    }
    Ok(path)
}

/// Write the plist and start it. When it does not start, the login item that was there before is put
/// back and started, or none is left, so that a switch which says off is off.
#[cfg(any(target_os = "macos", test))]
fn install_agent(agents_dir: &Path, binary: &Path, log: &Path, home: &Path, start: &dyn Fn(&Path) -> Result<()>) -> Result<()> {
    let path = plist_path(agents_dir);
    let before = match std::fs::read(&path) {
        Ok(body) => Some(body),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e).with_context(|| format!("reading {}", path.display())),
    };
    let Err(why) = write_agent(agents_dir, binary, log, home).and_then(|written| start(&written)) else { return Ok(()) };
    let undone = match &before {
        Some(body) => std::fs::write(&path, body).map_err(anyhow::Error::from).and_then(|()| start(&path)),
        None => remove_agent(agents_dir).map(|_| ()),
    };
    match undone {
        Ok(()) => Err(why),
        Err(e) => Err(why.context(format!("The login item was left half changed ({e:#}). Turn it off and on again in Settings"))),
    }
}

/// Remove the plist. True when a file was there.
pub fn remove_agent(agents_dir: &Path) -> Result<bool> {
    let path = plist_path(agents_dir);
    match std::fs::remove_file(&path) {
        Ok(()) => Ok(true),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e).with_context(|| format!("removing {}", path.display())),
    }
}

pub fn agent_installed(agents_dir: &Path) -> bool {
    plist_path(agents_dir).is_file()
}

/// `~/Library/LaunchAgents` for the person running Heron.
pub fn user_agents_dir() -> Result<PathBuf> {
    let home = dirs::home_dir().context("no home directory, so the login item has nowhere to go")?;
    Ok(home.join("Library").join("LaunchAgents"))
}

/// Whether this Mac has the login item plist. Always false elsewhere.
pub fn login_item_installed() -> bool {
    #[cfg(target_os = "macos")]
    {
        user_agents_dir().ok().as_deref().is_some_and(agent_installed)
    }
    #[cfg(not(target_os = "macos"))]
    {
        false
    }
}

/// Whether `home` is another data folder than the `~/.heron` the login item runs on.
#[cfg(any(target_os = "macos", test))]
fn is_separate_home(home: &Path, user_home: &Path) -> bool {
    let real = |p: &Path| dunce::canonicalize(p).unwrap_or_else(|_| p.to_path_buf());
    real(home) != real(&user_home.join(".heron"))
}

/// Install or remove the login item. There is one for the person, and it runs on `~/.heron`, so a Heron
/// with a `HERON_HOME` of its own may not replace or remove it. The bool is whether it is installed afterwards.
pub fn set_login_item(on: bool, log: &Path) -> Result<bool> {
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (on, log);
        bail!("The login item is a macOS LaunchAgent.");
    }
    #[cfg(target_os = "macos")]
    {
        let dir = user_agents_dir()?;
        if is_separate_home(&crate::config::default_home(), &dirs::home_dir().context("no home directory")?) {
            bail!("This Heron uses its own data folder (HERON_HOME), and the login item belongs to the Heron in ~/.heron. Change it there.");
        }
        if on {
            let binary = std::env::current_exe().context("cannot find this Heron binary")?;
            let home = dirs::home_dir().context("no home directory")?;
            install_agent(&dir, &binary, log, &home, &bootstrap)?;
            Ok(true)
        } else {
            let plist = plist_path(&dir);
            if plist.is_file() {
                bootout(&plist)?;
            }
            remove_agent(&dir)?;
            Ok(false)
        }
    }
}

/// Tell launchd to run the plist now, replacing one already loaded.
#[cfg(target_os = "macos")]
pub fn bootstrap(plist: &Path) -> Result<()> {
    let uid = unsafe { libc::getuid() };
    let domain = format!("gui/{uid}");
    let _ = std::process::Command::new("/bin/launchctl").args(["bootout", &domain, &plist.display().to_string()]).status();
    let status = std::process::Command::new("/bin/launchctl")
        .args(["bootstrap", &domain, &plist.display().to_string()])
        .status()
        .context("could not run launchctl")?;
    if !status.success() {
        bail!("launchctl did not start the login item ({status})");
    }
    Ok(())
}

/// Stop it and forget it, when it was loaded.
#[cfg(target_os = "macos")]
pub fn bootout(plist: &Path) -> Result<()> {
    let uid = unsafe { libc::getuid() };
    let domain = format!("gui/{uid}");
    let status = std::process::Command::new("/bin/launchctl").args(["bootout", &domain, &plist.display().to_string()]).status();
    match status {
        Ok(code) if code.success() || code.code() == Some(3) => Ok(()),
        Ok(code) => bail!("launchctl did not stop the login item ({code})"),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e).context("could not run launchctl"),
    }
}

/// The process launchd runs as the login item of this `home`. None when it runs none, or when the login
/// item belongs to another data folder.
pub fn running_login_item(home: &Path) -> Option<i32> {
    #[cfg(target_os = "macos")]
    {
        if is_separate_home(home, &dirs::home_dir()?) || !login_item_installed() {
            return None;
        }
        let job = format!("gui/{}/{LABEL}", unsafe { libc::getuid() });
        let out = std::process::Command::new("/bin/launchctl").args(["print", &job]).output().ok()?;
        pid_in(&String::from_utf8_lossy(&out.stdout))
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = home;
        None
    }
}

/// The process number in what `launchctl print` says about a job.
#[cfg(any(target_os = "macos", test))]
fn pid_in(printed: &str) -> Option<i32> {
    printed.lines().find_map(|line| line.trim().strip_prefix("pid = ")).and_then(|pid| pid.trim().parse().ok()).filter(|pid| *pid > 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_login_items_process_is_read_from_launchctl() {
        let printed = "gui/501/app.heron.desktop.agent = {\n\tstate = running\n\n\tprogram = /x/heron-cli\n\truns = 1\n\tpid = 51064\n\tlast exit code = (never exited)\n}\n";
        assert_eq!(pid_in(printed), Some(51064));
        assert_eq!(pid_in("gui/501/app.heron.desktop.agent = {\n\tstate = spawn scheduled\n}\n"), None);
    }

    #[test]
    fn a_log_that_grew_too_large_is_emptied() {
        let dir = tempfile::tempdir().unwrap();
        let log = dir.path().join("daemon.log");
        trim_log(&log);
        assert!(!log.exists());
        std::fs::write(&log, "short").unwrap();
        trim_log(&log);
        assert_eq!(std::fs::read(&log).unwrap(), b"short");
        std::fs::File::create(&log).unwrap().set_len(LOG_LIMIT + 1).unwrap();
        trim_log(&log);
        assert_eq!(std::fs::metadata(&log).unwrap().len(), 0);
    }

    #[test]
    fn a_heron_with_its_own_data_folder_leaves_the_login_item_alone() {
        let user = tempfile::tempdir().unwrap();
        let usual = user.path().join(".heron");
        assert!(!is_separate_home(&usual, user.path()));
        assert!(is_separate_home(&user.path().join("HeronTest/data"), user.path()));
        #[cfg(unix)]
        {
            std::fs::create_dir(&usual).unwrap();
            std::os::unix::fs::symlink(&usual, user.path().join("alias")).unwrap();
            assert!(!is_separate_home(&user.path().join("alias"), user.path()), "another name for the same folder");
        }
    }

    #[test]
    fn the_login_item_runs_the_daemon_and_carries_no_secret() {
        let dir = tempfile::tempdir().unwrap();
        let binary = dir.path().join("heron-cli");
        let log = dir.path().join("heron").join("daemon.log");
        let home = dir.path().join("home");
        let written = write_agent(&dir.path().join("LaunchAgents"), &binary, &log, &home).unwrap();
        let text = std::fs::read_to_string(&written).unwrap();
        assert!(text.contains(&format!("<string>{}</string>", binary.display())));
        assert!(text.contains("<string>daemon</string>"));
        assert!(text.contains("<key>RunAtLoad</key>\n  <true/>"));
        assert!(text.contains("<key>KeepAlive</key>\n  <true/>"));
        assert!(text.contains(&log.display().to_string()));
        let program = text.split("<key>EnvironmentVariables</key>").next().unwrap().to_ascii_lowercase();
        assert!(!program.contains("token") && !program.contains("password") && !program.contains("secret") && !program.contains("api_key"), "{text}");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(&written).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o644);
        }
        assert!(remove_agent(written.parent().unwrap()).unwrap());
        assert!(!agent_installed(written.parent().unwrap()));
    }

    #[test]
    fn a_login_item_that_does_not_start_leaves_what_was_there() {
        let dir = tempfile::tempdir().unwrap();
        let agents = dir.path().join("LaunchAgents");
        let install = |binary: &str, start: &dyn Fn(&Path) -> Result<()>| install_agent(&agents, Path::new(binary), Path::new("/tmp/log"), dir.path(), start);
        let refuse = |_: &Path| -> Result<()> { bail!("launchctl said no") };
        assert!(install("/old/heron", &refuse).unwrap_err().to_string().contains("launchctl said no"));
        assert!(!agent_installed(&agents), "nothing was there, so nothing is left");
        install("/old/heron", &|_| Ok(())).unwrap();
        let old = std::fs::read(plist_path(&agents)).unwrap();
        // The new one does not start. The old one does.
        let started = std::cell::RefCell::new(vec![]);
        let only_old = |p: &Path| {
            let is_old = std::fs::read(p).unwrap() == old;
            started.borrow_mut().push(is_old);
            if is_old { Ok(()) } else { bail!("launchctl said no") }
        };
        assert!(install("/new/heron", &only_old).is_err());
        assert_eq!((std::fs::read(plist_path(&agents)).unwrap(), started.into_inner()), (old, vec![false, true]));
        // Neither starts: the owner is told.
        assert!(format!("{:#}", install("/new/heron", &refuse).unwrap_err()).contains("half changed"));
    }

    #[test]
    fn a_path_with_an_ampersand_is_escaped() {
        let text = agent_plist(Path::new("/tmp/a&b"), Path::new("/tmp/log"), Path::new("/Users/a&b"));
        assert!(text.contains("/tmp/a&amp;b"));
        assert!(!text.contains("/tmp/a&b<"));
    }
}
