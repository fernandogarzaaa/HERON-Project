//! macOS's own question about the owner's folders. It guards Desktop, Documents, Downloads, iCloud
//! Drive and other disks for every app, apart from Heron's own rules, and asks on the Mac's screen
//! the first time an app opens one.
//!
//! Heron opens the folder itself before a tool or a command does, so the question appears as Heron's,
//! the owner is told where to answer it, and the work goes on after the yes. A no is told apart from
//! Heron's own refusal, which `sandbox::blocked_hint` words.
//!
//! This runs only after Heron's own rules allowed the call. It reads nothing but whether the folder opens.

use std::collections::{HashMap, HashSet};
use std::io;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

/// A folder that opens at once needs no word to the owner.
const QUIET: Duration = Duration::from_millis(1500);
/// How long the work waits for the answer on the Mac.
const WAIT: Duration = Duration::from_secs(300);

/// The guarded folder `path` lies in, and what to call it.
pub fn guarded(path: &Path, home: &Path) -> Option<(PathBuf, String)> {
    for (folder, name) in [("Desktop", "your Desktop"), ("Documents", "your Documents folder"), ("Downloads", "your Downloads folder"), ("Library/Mobile Documents", "your iCloud Drive")] {
        if path.starts_with(home.join(folder)) {
            return Some((home.join(folder), name.into()));
        }
    }
    let disk = path.strip_prefix("/Volumes").ok()?.components().next()?;
    let name = disk.as_os_str().to_string_lossy();
    Some((Path::new("/Volumes").join(disk), format!("the disk {}", crate::util::preview(&name, 40))))
}

/// Where a call reads or writes files, as far as its arguments say.
pub fn places(tool: &dyn crate::tools::Tool, args: &serde_json::Value, ctx: &crate::tools::ToolCtx) -> Vec<PathBuf> {
    use crate::capability_gate::ActionKind;
    let mut out: Vec<PathBuf> = tool.read_target(args, ctx).into_iter().collect();
    match ActionKind::for_tool(tool.name()) {
        Some(ActionKind::FsWrite) => out.extend(args.get("path").and_then(|p| p.as_str()).map(|p| crate::permissions::resolve_path(&ctx.workspace, p))),
        Some(ActionKind::Shell) if tool.name() == "shell" => {
            out.push(ctx.workspace.clone());
            out.extend(crate::tools::shell::asked_folders(args, ctx).unwrap_or_default());
        }
        _ => {}
    }
    out
}

/// A look that has not come back yet. Calls that need the same folder wait for the same answer.
struct Look {
    /// None until it is back, then whether macOS said no.
    answer: tokio::sync::watch::Receiver<Option<bool>>,
    /// Somebody waited as long as Heron waits. Whoever comes after is not made to wait as well.
    unanswered: bool,
}

fn waiting() -> &'static Mutex<HashMap<PathBuf, Look>> {
    static WAITING: OnceLock<Mutex<HashMap<PathBuf, Look>>> = OnceLock::new();
    WAITING.get_or_init(Default::default)
}

/// Open the guarded folders of `paths`. `tell` gets the words for the owner once the Mac is asking, and
/// None when that is over. An error is for the model to pass on.
pub async fn open(paths: &[PathBuf], tell: impl FnMut(Option<&str>)) -> Result<(), String> {
    if !cfg!(target_os = "macos") {
        return Ok(());
    }
    let home = dirs::home_dir().unwrap_or_default();
    open_with(paths, &home, |folder| std::fs::read_dir(folder).map(|_| ()), QUIET, WAIT, tell).await
}

async fn open_with(paths: &[PathBuf], home: &Path, look: impl Fn(&Path) -> io::Result<()> + Clone + Send + 'static, quiet: Duration, wait: Duration, mut tell: impl FnMut(Option<&str>)) -> Result<(), String> {
    let mut seen = HashSet::new();
    for (folder, name) in paths.iter().filter_map(|p| guarded(p, home)).filter(|(f, _)| seen.insert(f.clone())) {
        let unanswered = || format!("The Mac is still asking whether Heron may open {name}, and nobody has answered there. Nothing was done. Tell the user to click Allow on the Mac's screen and then tell you to go on.");
        // One question at a time: the first look stays until it is answered, and the others share it.
        let mut answer = {
            let mut looks = waiting().lock().unwrap_or_else(|e| e.into_inner());
            match looks.get(&folder) {
                Some(there) if there.unanswered => return Err(unanswered()),
                Some(there) => there.answer.clone(),
                None => {
                    let (done, answer) = tokio::sync::watch::channel(None);
                    looks.insert(folder.clone(), Look { answer: answer.clone(), unanswered: false });
                    let (look, at) = (look.clone(), folder.clone());
                    // A thread of its own: it stays for as long as the question is on the screen.
                    std::thread::spawn(move || {
                        let refused = matches!(look(&at), Err(e) if e.kind() == io::ErrorKind::PermissionDenied);
                        waiting().lock().unwrap_or_else(|e| e.into_inner()).remove(&at);
                        let _ = done.send(Some(refused));
                    });
                    answer
                }
            }
        };
        // A look that ended without an answer refused nothing: the tool finds out for itself.
        let mut refused = async || answer.wait_for(Option::is_some).await.is_ok_and(|a| *a == Some(true));
        let refused = match tokio::time::timeout(quiet, refused()).await {
            Ok(refused) => refused,
            Err(_) => {
                tell(Some(&format!("Your Mac is asking whether Heron may open {name}. Click Allow on the Mac's screen and I'll go on.")));
                let answered = tokio::time::timeout(wait, refused()).await;
                tell(None);
                match answered {
                    Ok(refused) => refused,
                    Err(_) => {
                        if let Some(there) = waiting().lock().unwrap_or_else(|e| e.into_inner()).get_mut(&folder) {
                            there.unanswered = true;
                        }
                        return Err(unanswered());
                    }
                }
            }
        };
        if refused {
            return Err(format!(
                "macOS does not let Heron open {name}: someone said no to it on the Mac before. This is the Mac's own setting, not a rule of Heron's, and the Mac does not ask twice. \
                 Tell the user to open System Settings on the Mac, then Privacy & Security, Files and Folders, and switch it on under Heron."
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOME: &str = "/Users/dana";

    fn at(p: &str) -> Vec<PathBuf> {
        vec![PathBuf::from(p)]
    }

    #[test]
    fn it_knows_the_folders_macos_guards() {
        let of = |p: &str| guarded(Path::new(p), Path::new(HOME)).map(|(f, _)| f);
        assert_eq!(of("/Users/dana/Downloads/a/b.pdf").as_deref(), Some(Path::new("/Users/dana/Downloads")));
        assert_eq!(of("/Volumes/Backup/x").as_deref(), Some(Path::new("/Volumes/Backup")));
        assert_eq!(of("/Users/dana/Downloads-old"), None);
        assert_eq!(of("/Users/dana/code"), None);
    }

    #[tokio::test]
    async fn an_open_folder_says_nothing_and_a_no_names_the_macs_setting() {
        let mut said = vec![];
        open_with(&at("/Users/dana/Documents/x"), Path::new(HOME), |_| Ok(()), QUIET, WAIT, |t| said.push(t.map(String::from))).await.unwrap();
        // A folder that is not there is the tool's to report.
        open_with(&at("/Volumes/None1/x"), Path::new(HOME), |_| Err(io::ErrorKind::NotFound.into()), QUIET, WAIT, |t| said.push(t.map(String::from))).await.unwrap();
        assert!(said.is_empty());
        let err = open_with(&at("/Users/dana/Desktop/x"), Path::new(HOME), |_| Err(io::ErrorKind::PermissionDenied.into()), QUIET, WAIT, |_| {}).await.unwrap_err();
        assert!(err.contains("not a rule of Heron's") && err.contains("Files and Folders"), "{err}");
    }

    #[tokio::test]
    async fn the_owner_is_told_and_the_work_goes_on_after_the_yes() {
        let mut said = vec![];
        let slow = |_: &Path| {
            std::thread::sleep(Duration::from_millis(120));
            Ok(())
        };
        open_with(&at("/Volumes/Slow1/x"), Path::new(HOME), slow, Duration::from_millis(10), WAIT, |t| said.push(t.map(String::from))).await.unwrap();
        assert!(said[0].as_ref().unwrap().contains("Your Mac is asking whether Heron may open the disk Slow1"), "{said:?}");
        assert_eq!((said.len(), said[1].clone()), (2, None));
    }

    #[tokio::test]
    async fn two_reads_at_once_share_the_one_look() {
        let looks = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let count = looks.clone();
        let slow = move |_: &Path| {
            count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            std::thread::sleep(Duration::from_millis(150));
            Ok(())
        };
        let read = |p: &'static str| { let slow = slow.clone(); async move { open_with(&at(p), Path::new(HOME), slow, WAIT, WAIT, |_| {}).await } };
        let (a, b) = tokio::join!(read("/Volumes/Pair/x"), read("/Volumes/Pair/y"));
        assert_eq!((a, b), (Ok(()), Ok(())));
        assert_eq!(looks.load(std::sync::atomic::Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn an_unanswered_question_is_not_asked_a_second_time() {
        let slow = |_: &Path| {
            std::thread::sleep(Duration::from_millis(400));
            Ok(())
        };
        let tick = Duration::from_millis(20);
        assert!(open_with(&at("/Volumes/Slow2/x"), Path::new(HOME), slow, tick, tick, |_| {}).await.unwrap_err().contains("still asking"));
        assert!(open_with(&at("/Volumes/Slow2/x"), Path::new(HOME), |_| panic!("looked twice"), tick, tick, |_| {}).await.unwrap_err().contains("still asking"));
    }
}
