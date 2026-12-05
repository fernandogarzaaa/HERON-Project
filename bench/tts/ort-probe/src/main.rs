//! Open one ONNX graph with the same `ort` version Heron's neural feature locks
//! (`ort` 2.0.0-rc.15 in Cargo.lock) and print the input names.
//!
//! This does not run synthesis. It answers whether that crate can parse the
//! graph. Pass the model path as the only argument.

fn main() -> ort::Result<()> {
    let path = std::env::args().nth(1).unwrap_or_else(|| {
        eprintln!("usage: heron-tts-ort-probe <model.onnx>");
        std::process::exit(2);
    });
    let environment = ort::init().build()?;
    let mut builder = ort::session::Session::builder(&environment)?;
    builder = builder.with_intra_threads(1)?;
    builder = builder.with_inter_threads(1)?;
    let session = builder.commit_from_file(&path)?;
    println!("loaded {path}");
    println!("inputs {}", session.inputs().len());
    for input in session.inputs() {
        println!("input {}", input.name());
    }
    println!("outputs {}", session.outputs().len());
    Ok(())
}
