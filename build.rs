// Embeds the app icon and version info into the Windows executable.

fn main() {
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
