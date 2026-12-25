//! The process that reads a document, run as Heron runs it.

use std::io::{Cursor, Write};
use std::process::{Command, Output, Stdio};

fn read(kind: &str, bytes: &[u8]) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_heron"))
        .args(["read-document", kind])
        .env_clear()
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(bytes).unwrap();
    child.wait_with_output().unwrap()
}

/// The sample workbook with its first sheet replaced.
fn workbook(sheet: &str) -> Vec<u8> {
    let sample = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/documents/budget.xlsx")).unwrap();
    let mut from = zip::ZipArchive::new(Cursor::new(sample)).unwrap();
    let mut to = zip::ZipWriter::new(Cursor::new(vec![]));
    for i in 0..from.len() {
        let mut entry = from.by_index(i).unwrap();
        let name = entry.name().unwrap().to_string();
        to.start_file(&name, zip::write::SimpleFileOptions::default()).unwrap();
        if name == "xl/worksheets/sheet1.xml" {
            to.write_all(sheet.as_bytes()).unwrap();
        } else {
            std::io::copy(&mut entry, &mut to).unwrap();
        }
    }
    to.finish().unwrap().into_inner()
}

fn two_cells(last: &str, row: usize) -> Vec<u8> {
    workbook(&format!(
        r#"<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1"><v>1234</v></c></row><row r="{row}"><c r="{last}"><v>5678</v></c></row></sheetData></worksheet>"#
    ))
}

#[test]
fn a_file_that_needs_too_much_memory_ends_only_its_own_reading() {
    let small = read("xlsx", &two_cells("C3", 3));
    assert!(small.status.success() && String::from_utf8_lossy(&small.stdout).contains("5678"), "{small:?}");
    // Two cells, far apart: as a full table they would take several gigabytes.
    let large = read("xlsx", &two_cells("XFD5000", 5_000));
    assert!(!large.status.success() && large.stdout.is_empty(), "{:?}", large.status);
    assert!(String::from_utf8_lossy(&large.stderr).contains("memory allocation"), "{}", String::from_utf8_lossy(&large.stderr));
}
