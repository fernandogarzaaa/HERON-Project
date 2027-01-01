//! Release inputs for the installers and the Mac identity models.

#[test]
fn the_installers_name_this_version() {
    let version = env!("CARGO_PKG_VERSION");
    let unix = include_str!("../scripts/install.sh");
    let windows = include_str!("../scripts/install.ps1");
    assert!(unix.contains(&format!("VERSION=\"${{HERON_VERSION:-v{version}}}\"")), "scripts/install.sh");
    assert!(windows.contains(&format!("else {{ \"v{version}\" }}")), "scripts/install.ps1");
    for script in [unix, windows] {
        assert!(script.contains(&format!("HERON-Project/v{version}/scripts/install.")), "the address in the comment");
    }
}

#[test]
fn identity_conversion_uses_matching_torch_and_torchaudio_wheels() {
    let requirements = include_str!("../packaging/macos/identity/requirements.txt");
    let pin = |package: &str| {
        let mut pins = requirements.lines().filter_map(|line| {
            let (name, version) = line.split('#').next()?.trim().split_once("==")?;
            (name.trim() == package).then(|| version.trim())
        });
        let version = pins.next().filter(|s| !s.is_empty()).unwrap_or_else(|| panic!("missing {package} pin"));
        assert!(pins.next().is_none(), "duplicate {package} pin");
        version
    };
    assert_eq!(pin("torch"), pin("torchaudio"), "Use a matching pair for the Mac identity converter");
}
