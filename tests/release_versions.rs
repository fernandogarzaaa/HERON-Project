//! The one-line installers download the version they belong to.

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
