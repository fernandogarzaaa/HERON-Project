// Embeds the app icon and version info into the Windows executable, and Heron's own source code into
// a release, so that Heron can read how it works.

use std::io::Write;
use std::path::Path;

#[path = "src/own_code/which.rs"]
mod which;

fn main() {
    carry_own_code();
    println!("cargo:rerun-if-changed=packaging/icons/icon.ico");
    link_clang_runtime_for_kokoro();
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        let mut res = winresource::WindowsResource::new();
        res.set_icon("packaging/icons/icon.ico");
        res.set("ProductName", "Heron");
        res.set("FileDescription", "Heron — personal AI agent");
        if let Err(e) = res.compile() {
            // An icon is cosmetic: never fail the build over it.
            println!("cargo:warning=could not embed Windows resources: {e}");
        }
    }
}

/// ONNX Runtime's prebuilt macOS library (Kokoro, through `ort`) uses `@available` checks, which
/// call `___isPlatformVersionAtLeast` from clang's runtime library. rustc links without the default
/// libraries, so a release build of the binaries fails to link unless that library is named. It is
/// found next to the active toolchain's clang; when it is missing the build goes on, and the linker
/// reports the symbol as before.
fn link_clang_runtime_for_kokoro() {
    if std::env::var_os("CARGO_FEATURE_KOKORO").is_none() || std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("macos") {
        return;
    }
    let Ok(out) = std::process::Command::new("xcrun").args(["clang", "--print-resource-dir"]).output() else {
        println!("cargo:warning=could not run xcrun to find clang's runtime library");
        return;
    };
    let dir = String::from_utf8_lossy(&out.stdout).trim().to_string();
    let lib = std::path::Path::new(&dir).join("lib/darwin/libclang_rt.osx.a");
    if out.status.success() && lib.is_file() {
        println!("cargo:rustc-link-arg={}", lib.display());
    } else {
        println!("cargo:warning=clang's runtime library was not found at {}", lib.display());
    }
}

/// Write the source files into one zip, and name the commit. Only for a release: a build for
/// development reads the folder it was built from, and packing it again at each change would be slow.
/// Only what git tracks is taken, so nothing that merely lies in the folder gets into the program.
fn carry_own_code() {
    let at = Path::new(&std::env::var("OUT_DIR").expect("cargo sets OUT_DIR")).join("own_code.zip");
    let git = |args: &[&str]| std::process::Command::new("git").args(args).output().ok().filter(|o| o.status.success()).map(|o| String::from_utf8_lossy(&o.stdout).into_owned());
    let release = std::env::var("PROFILE").as_deref() == Ok("release");
    // A source folder without its own git history may lie inside another project.
    let listed = release.then(|| Path::new(".git").exists().then(|| git(&["ls-files", "-z"])).flatten()).flatten();
    let Some(listed) = listed else {
        if release {
            println!("cargo:warning=this is no git checkout, so Heron will not carry its own source code");
        }
        std::fs::write(&at, b"").expect("writing own_code.zip");
        println!("cargo:rustc-env=HERON_COMMIT=");
        return;
    };
    let mut commit = git(&["rev-parse", "HEAD"]).unwrap_or_default().trim().to_string();
    if !commit.is_empty() && git(&["status", "--porcelain", "--untracked-files=no"]).is_none_or(|s| !s.trim().is_empty()) {
        commit.push_str("-changed");
    }
    println!("cargo:rustc-env=HERON_COMMIT={commit}");
    for file in ["HEAD", "index", "packed-refs"] {
        if let Some(path) = git(&["rev-parse", "--git-path", file]).filter(|p| Path::new(p.trim()).exists()) {
            println!("cargo:rerun-if-changed={}", path.trim());
        }
    }
    let mut zip = zip::ZipWriter::new(std::fs::File::create(&at).expect("creating own_code.zip"));
    let how = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated).compression_level(Some(9));
    for path in listed.split('\0').filter(|p| which::carried(p)) {
        println!("cargo:rerun-if-changed={path}");
        // A link could point anywhere, and a file that is not text can't be read by Heron.
        let fits = std::fs::symlink_metadata(path).is_ok_and(|m| m.is_file() && m.len() <= which::MAX_FILE);
        if let Some(text) = fits.then(|| std::fs::read_to_string(path).ok()).flatten() {
            zip.start_file(path, how).and_then(|()| Ok(zip.write_all(text.as_bytes())?)).expect("writing own_code.zip");
        }
    }
    zip.finish().expect("finishing own_code.zip");
}
