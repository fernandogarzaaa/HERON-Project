//! Documents and slide decks in the working folder: Markdown made into Word (DOCX), PDF and
//! PowerPoint (PPTX, which Keynote opens). Markdown is the editable form: to change a document,
//! edit its Markdown and make it again. Every output goes through the same permission gate as
//! `write_file` (`write_risk` on the output, `read_risk` on a source file) and is written with a
//! checkpoint, so `undo` and `POST /api/runs/{id}/undo-files` put the previous file back.
//!
//! Everything here is pure Rust: `pulldown-cmark` reads the Markdown, `zip` (deflate through
//! `zlib-rs`) packs the Office files, and the PDF writer is Heron's own.

pub mod docx;
pub mod markdown;
pub mod package;
pub mod pdf;
pub mod pptx;

use super::fs::{read_risk, shown, write_risk, write_with_checkpoint};
use super::{arg_str, card, opt_str, schema, FnTool, ToolCtx};
use crate::permissions::{resolve_path, stricter, Effect};
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};

/// The most Markdown one call takes.
pub const MAX_MARKDOWN_BYTES: usize = 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Format {
    Docx,
    Pdf,
    Pptx,
}

impl Format {
    fn of(path: &Path) -> Option<Format> {
        match path.extension()?.to_str()?.to_ascii_lowercase().as_str() {
            "docx" => Some(Format::Docx),
            "pdf" => Some(Format::Pdf),
            "pptx" => Some(Format::Pptx),
            _ => None,
        }
    }
}

/// The file made from Markdown, in the format its extension names.
pub fn render(md: &str, format: Format, title: &str) -> Result<Vec<u8>> {
    match format {
        Format::Docx => docx::render(&markdown::parse(md), title),
        Format::Pdf => Ok(pdf::render(&markdown::parse(md), title)),
        Format::Pptx => pptx::render(&markdown::slides(md), title),
    }
}

/// The Markdown a call gives: inline as `markdown`, or read from the workspace file `source`.
fn markdown_of(args: &Value, ctx: &ToolCtx) -> Result<(String, Option<PathBuf>)> {
    match (opt_str(args, "markdown"), opt_str(args, "source")) {
        (Some(_), Some(_)) => bail!("give either markdown or source, not both"),
        (Some(md), None) => {
            if md.len() > MAX_MARKDOWN_BYTES {
                bail!("the Markdown is over {MAX_MARKDOWN_BYTES} bytes");
            }
            Ok((md.to_string(), None))
        }
        (None, Some(source)) => {
            let path = resolve_path(&ctx.workspace, source);
            let meta = std::fs::metadata(&path).with_context(|| format!("cannot read {source}"))?;
            if meta.len() as usize > MAX_MARKDOWN_BYTES {
                bail!("{source} is over {MAX_MARKDOWN_BYTES} bytes");
            }
            let text = String::from_utf8(std::fs::read(&path)?).map_err(|_| anyhow::anyhow!("{source} is not a text file"))?;
            Ok((text, Some(path)))
        }
        (None, None) => bail!("give the content as markdown, or a Markdown file as source"),
    }
}

/// The write to the output, and the read of a source file, judged as `write_file` and `read_file`
/// judge them; the stricter answer wins.
fn risk(args: &Value, ctx: &ToolCtx) -> Effect {
    let write = write_risk(args, ctx);
    match opt_str(args, "source") {
        Some(source) => stricter(write, read_risk(&json!({"path": source}), ctx)),
        None => write,
    }
}

fn summary(args: &Value) -> String {
    args.get("path").and_then(|p| p.as_str()).unwrap_or(".").to_string()
}

fn detail(args: &Value, ctx: &ToolCtx) -> String {
    let path = resolve_path(&ctx.workspace, &summary(args));
    let verb = card::version(&path).map_or("Create".into(), |v| format!("Replace (now at version {v})"));
    let from = match (opt_str(args, "source"), opt_str(args, "markdown")) {
        (Some(source), _) => format!("from {source}{}", card::version(&resolve_path(&ctx.workspace, source)).map(|v| format!(" (now at version {v})")).unwrap_or_default()),
        (_, Some(md)) => {
            format!("from Markdown ({} bytes)\n{}", md.len(), card::whole(md))
        }
        _ => String::new(),
    };
    format!("{verb} {} {from}", shown(&path, ctx))
}

async fn make(args: &Value, ctx: &ToolCtx, allowed: &[Format]) -> Result<String> {
    let raw = arg_str(args, "path")?;
    let path = resolve_path(&ctx.workspace, raw);
    let Some(format) = Format::of(&path).filter(|f| allowed.contains(f)) else {
        let names: Vec<&str> = allowed.iter().map(|f| match f {
            Format::Docx => ".docx",
            Format::Pdf => ".pdf",
            Format::Pptx => ".pptx",
        }).collect();
        bail!("the output must end in {} (Keynote opens .pptx)", names.join(" or "));
    };
    let (md, source) = markdown_of(args, ctx)?;
    if source.as_deref() == Some(path.as_path()) {
        bail!("the output would replace its own source");
    }
    let title = opt_str(args, "title").map(str::to_string).unwrap_or_else(|| path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default());
    let (md, title) = if format == Format::Pdf { (pdf::plain(&md).into_owned(), pdf::plain(&title).into_owned()) } else { (md, title) };
    let missing = if format == Format::Pdf { pdf::missing(&format!("{md}{title}")) } else { String::new() };
    if !missing.is_empty() {
        bail!("Heron's PDFs only have the letters of Western European languages, so these can't be shown: {}. Nothing was written. Make a Word document (.docx) instead, or leave them out", missing.chars().take(20).map(String::from).collect::<Vec<_>>().join(" "));
    }
    let bytes = render(&md, format, &title)?;
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::FsWrite, &crate::capability_gate::target_of("create_document", args), ctx)?;
    if let Some(parent) = path.parent() {
        tokio::fs::create_dir_all(parent).await?;
    }
    write_with_checkpoint(&permit, ctx, &path, &bytes)?;
    let what = match format {
        Format::Pptx => format!("{} slides", markdown::slides(&md).len().max(1)),
        _ => format!("{} bytes", bytes.len()),
    };
    Ok(format!("wrote {} ({what}). To change it, edit the Markdown and make it again; undo puts the previous file back.", shown(&path, ctx)))
}

fn params(path_help: &str) -> Value {
    schema(
        json!({
            "path": {"type": "string", "description": path_help},
            "markdown": {"type": "string", "description": "The content as Markdown. Give this or source."},
            "source": {"type": "string", "description": "A Markdown file in the working folder to make it from. Give this or markdown."},
            "title": {"type": "string", "description": "The document title (default: the file name)"}
        }),
        &["path"],
    )
}

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: "create_document",
            description: "Make a Word document (.docx) or a PDF (.pdf, Western European letters only; use .docx for other alphabets and emoji) from Markdown: headings, paragraphs, bold, italic, code, lists, quotes and rules. To edit one, change its Markdown (keep it in a .md file) and make it again. The previous file is checkpointed and can be undone.",
            parameters: params("Output file, ending in .docx or .pdf"),
            summary,
            risk,
            detail: Some(detail),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(make(a, c, &[Format::Docx, Format::Pdf])),
        },
        FnTool {
            name: "create_slides",
            description: "Make a slide deck (.pptx, which PowerPoint and Keynote open) from Markdown. Each `---` or level 1-2 heading starts a slide; the heading is its title and list items and paragraphs are its points (indent for sub-points). To edit a deck, change its Markdown and make it again. The previous file is checkpointed and can be undone.",
            parameters: params("Output file, ending in .pptx"),
            summary,
            risk,
            detail: Some(detail),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(make(a, c, &[Format::Pptx])),
        },
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn make(args: &Value, ctx: &ToolCtx, allowed: &[Format]) -> Result<String> {
        let token = crate::capability_gate::harness_token(ctx, "create_document", args, risk(args, ctx)).map_err(|e| anyhow::anyhow!("{e}"))?;
        crate::capability_gate::scope(token, super::make(args, ctx, allowed)).await
    }

    fn ctx(dir: &Path) -> ToolCtx {
        let cfg = crate::config::Config { home: dir.join("home"), ..Default::default() };
        let ws = dir.join("ws");
        std::fs::create_dir_all(&ws).unwrap();
        std::fs::create_dir_all(&cfg.home).unwrap();
        let store = crate::store::Store::in_memory().unwrap();
        ToolCtx { workspace: dunce::canonicalize(&ws).unwrap(), memory: crate::memory::Memory::new(store.clone(), None), store, session_id: "s".into(), cfg: std::sync::Arc::new(cfg), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, own_grants: None }
    }

    #[tokio::test]
    async fn documents_and_decks_are_made_checkpointed_and_undone() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(dir.path());
        std::fs::write(c.workspace.join("notes.md"), "# Notes\n\n- first\n").unwrap();
        let out = make(&json!({"path": "out/notes.docx", "source": "notes.md"}), &c, &[Format::Docx, Format::Pdf]).await.unwrap();
        assert!(out.replace('\\', "/").contains("out/notes.docx"), "{out}");
        let first = std::fs::read(c.workspace.join("out/notes.docx")).unwrap();
        assert!(first.starts_with(b"PK"));
        // Edit the Markdown and make it again: the old file is checkpointed, and undo restores it.
        std::fs::write(c.workspace.join("notes.md"), "# Notes\n\n- first\n- second\n").unwrap();
        make(&json!({"path": "out/notes.docx", "source": "notes.md"}), &c, &[Format::Docx, Format::Pdf]).await.unwrap();
        assert_ne!(std::fs::read(c.workspace.join("out/notes.docx")).unwrap(), first);
        crate::tools::fs::undo_last(&c).unwrap().expect("an undo");
        assert_eq!(std::fs::read(c.workspace.join("out/notes.docx")).unwrap(), first);
        crate::tools::fs::undo_last(&c).unwrap().expect("an undo");
        assert!(!c.workspace.join("out/notes.docx").exists(), "the first make is undone too");

        make(&json!({"path": "deck.pptx", "markdown": "# One\n---\n# Two"}), &c, &[Format::Pptx]).await.unwrap();
        let p = package::tests::parts(&std::fs::read(c.workspace.join("deck.pptx")).unwrap());
        assert!(p.contains_key("ppt/slides/slide2.xml"));
        make(&json!({"path": "r.pdf", "markdown": "hello"}), &c, &[Format::Docx, Format::Pdf]).await.unwrap();
        pdf::tests::check_pdf(&std::fs::read(c.workspace.join("r.pdf")).unwrap());
    }

    /// A run that makes a deck and then remakes it is put back whole by the run's undo, the route
    /// behind `POST /api/runs/{id}/undo-files`.
    #[tokio::test]
    async fn a_runs_documents_are_undone_with_the_run() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(dir.path());
        std::fs::write(c.workspace.join("deck.pptx"), b"the owner's deck").unwrap();
        let frame = crate::agent::RunFrame::new("run-docs".into(), c.workspace.clone(), c.store.clone(), crate::agent::null_sink());
        crate::agent::in_run(frame, async {
            let tools = crate::tools::ToolRegistry::builtin();
            let slides = tools.get("create_slides").unwrap();
            crate::capability_gate::harness_call(slides.as_ref(), &json!({"path": "deck.pptx", "markdown": "# One"}), &c).await.unwrap();
            crate::capability_gate::harness_call(slides.as_ref(), &json!({"path": "deck.pptx", "markdown": "# One\n---\n# Two"}), &c).await.unwrap();
            crate::capability_gate::harness_call(tools.get("create_document").unwrap().as_ref(), &json!({"path": "brief.pdf", "markdown": "# Brief"}), &c).await.unwrap();
        })
        .await;
        assert!(c.workspace.join("brief.pdf").exists());
        let crate::run_undo::UndoRun::Done(report) = crate::run_undo::undo_run(&c.store, "run-docs", None).unwrap() else { panic!("expected a restore") };
        assert!(report.conflict.is_none(), "{report:?}");
        assert_eq!(std::fs::read(c.workspace.join("deck.pptx")).unwrap(), b"the owner's deck");
        assert!(!c.workspace.join("brief.pdf").exists());
    }

    #[tokio::test]
    async fn bad_calls_are_refused_before_anything_is_written() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(dir.path());
        let docs = [Format::Docx, Format::Pdf];
        for (args, allowed) in [
            (json!({"path": "a.key", "markdown": "x"}), &[Format::Pptx][..]),
            (json!({"path": "a.pptx", "markdown": "x"}), &docs[..]),
            (json!({"path": "a.docx"}), &docs[..]),
            (json!({"path": "a.docx", "markdown": "x", "source": "y.md"}), &docs[..]),
            (json!({"path": "a.docx", "source": "missing.md"}), &docs[..]),
            (json!({"path": "a.docx", "markdown": "x".repeat(MAX_MARKDOWN_BYTES + 1)}), &docs[..]),
        ] {
            assert!(make(&args, &c, allowed).await.is_err(), "{args}");
        }
        assert_eq!(std::fs::read_dir(&c.workspace).unwrap().count(), 0, "nothing written");
    }

    #[test]
    fn the_gate_judges_the_output_like_write_file_and_the_source_like_read_file() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(dir.path());
        assert_eq!(risk(&json!({"path": "a.docx", "markdown": "x"}), &c), write_risk(&json!({"path": "a.docx"}), &c));
        assert_eq!(risk(&json!({"path": "a.docx", "markdown": "x"}), &c), Effect::WorkspaceWrite);
        // Heron's own home is refused as a write target, as for write_file.
        let home = c.cfg.home.join("config.toml");
        assert_eq!(risk(&json!({"path": home.to_string_lossy(), "markdown": "x"}), &c), Effect::Refused);
        // A source outside the working folder is judged as a read of it.
        let outside = dirs::home_dir().unwrap().join("heron-office-gate-test").join("elsewhere.md");
        let judged = risk(&json!({"path": "a.docx", "source": outside.to_string_lossy()}), &c);
        assert_eq!(judged, Effect::Privileged);
        std::fs::write(c.workspace.join(".env"), "TOKEN=x\n").unwrap();
        assert_eq!(risk(&json!({"path": "a.docx", "source": ".env"}), &c), Effect::SensitiveWrite);
        assert!(detail(&json!({"path": "a.docx", "markdown": "# Hi"}), &c).starts_with("Create a.docx from Markdown"));
    }
}
