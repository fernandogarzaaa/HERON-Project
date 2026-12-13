// Embeds the app icon and version info into the Windows executables,
// and compiles the Slint UI (ui/*.slint) when the desktop feature is on.

/// Compile the Slint UI (ui/main.slint) when the desktop feature is on.
///
/// Only the root file is compiled: each `compile_with_config` call sets the
/// SLINT_INCLUDE_GENERATED variable, last call wins, and `include_modules!()`
/// reads exactly that one path. Compiling a second top-level file (a lane's
/// ui/views.slint, say) would silently drop MainWindow from the generated
/// code. Lanes add their UI as modules imported from main.slint, never as
/// separate compile roots. Every .slint file under ui/ is still watched for
/// rebuilds, so editing an imported file recompiles the UI.
///
/// Widget style is pinned per target: cupertino-dark on macOS and
/// fluent-dark on Windows/Linux. This matches HERON's always-dark custom
/// palette even when the desktop OS uses a light color scheme.
/// Cross-platform desktop builds in CI verify the selected styles compile.
#[cfg(feature = "desktop")]
fn compile_slint_ui() {
    fn collect_slint(dir: &std::path::Path, out: &mut Vec<std::path::PathBuf>) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() {
                collect_slint(&path, out);
            } else if path.extension().is_some_and(|ext| ext == "slint") {
                out.push(path);
            }
        }
    }
    let mut files = Vec::new();
    collect_slint(std::path::Path::new("ui"), &mut files);
    for file in &files {
        println!("cargo:rerun-if-changed={}", file.display());
    }
    // HERON's custom surface/text palette is dark on every platform.
    // Force the matching native-widget color variant, otherwise system
    // light-mode users get pale widgets and dark text on dark surfaces.
    let style = match std::env::var("CARGO_CFG_TARGET_OS").as_deref() {
        Ok("macos") => "cupertino-dark",
        _ => "fluent-dark",
    };
    let config = slint_build::CompilerConfiguration::new().with_style(style.to_string());
    slint_build::compile_with_config("ui/main.slint", config).expect("Slint UI failed to compile");
}

fn main() {
    #[cfg(feature = "desktop")]
    compile_slint_ui();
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
