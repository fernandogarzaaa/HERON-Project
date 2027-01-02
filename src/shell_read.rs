//! Which shell commands only read, and what they read.
//!
//! [`only_reads`] is the proof that a command writes nothing and starts no other program. It reads
//! the command as the shell will: quotes are taken off first, so `"--pre=x"` is the option `--pre`.
//! Each program has a list of the options known to be harmless. An option that is not on the list, a
//! shortened one included, ends the proof, and the command is asked about like any other.
//!
//! [`reach`] then looks at where the files are. A read of the working folder is silent, as it is for
//! `read_file`; a read elsewhere, or of a file that looks like a secret, is asked about.

use crate::permissions::{classify_path, is_secret_path, resolve_path, stricter, Effect};
use crate::tools::ToolCtx;
use std::path::{Path, PathBuf};

/// Entries looked at under one folder before a search of it counts as unknown.
const MAX_ENTRIES: usize = 50_000;

/// One word as the program receives it.
#[derive(Debug, Clone, Default)]
pub(crate) struct Word {
    pub(crate) text: String,
    /// It has a `*`, `?` or `[` that the shell replaces with file names.
    glob: bool,
    /// Part of it stood in quotes.
    quoted: bool,
}

/// White space that a shell takes for a letter, and control characters. Where the words end is not
/// what it seems then.
pub(crate) fn odd_characters(cmd: &str) -> bool {
    cmd.chars().any(|c| (c.is_whitespace() || c.is_control()) && !matches!(c, ' ' | '\t' | '\n'))
}

/// The commands of a pipeline, each as its words. None when it cannot be read with certainty: a
/// backslash, an open quote, or quotes on Windows, where each shell has its own rules for them.
pub(crate) fn pipeline(cmd: &str) -> Option<Vec<Vec<Word>>> {
    if odd_characters(cmd) || cmd.contains('\\') || (cfg!(windows) && cmd.contains(['"', '\'', '^', ','])) {
        return None;
    }
    let mut commands = vec![vec![]];
    let mut word: Option<Word> = None;
    let mut chars = cmd.chars();
    while let Some(c) = chars.next() {
        match c {
            '\'' | '"' => {
                let word = word.get_or_insert_with(Word::default);
                word.quoted = true;
                loop {
                    match chars.next()? {
                        end if end == c => break,
                        inner => word.text.push(inner),
                    }
                }
            }
            '|' => {
                commands.last_mut()?.extend(word.take());
                commands.push(vec![]);
            }
            c if c.is_whitespace() => commands.last_mut()?.extend(word.take()),
            c => {
                let word = word.get_or_insert_with(Word::default);
                word.glob |= matches!(c, '*' | '?' | '[');
                word.text.push(c);
            }
        }
    }
    commands.last_mut()?.extend(word);
    commands.iter().all(|c| !c.is_empty()).then_some(commands)
}

/// What the words that are not options are.
#[derive(Clone, Copy, PartialEq)]
enum Operands {
    /// Files whose content is printed.
    Files,
    /// Files and folders whose names or sizes are printed.
    Names,
    /// Text, or names of other things.
    Text,
    /// A search pattern, then files.
    Pattern,
    /// One file: a second one would be written.
    OneFile,
    /// `+FORMAT` only: anything else sets the clock.
    Format,
    /// Revisions and paths of a repository.
    Repository,
}

#[derive(Clone, Copy)]
struct Rules {
    /// One-letter options without a value. `*` stands for every letter and digit.
    flags: &'static str,
    /// One-letter options whose value, always plain text, may follow in the same word.
    valued: &'static str,
    long: &'static [&'static str],
    operands: Operands,
}

const fn rules(flags: &'static str, valued: &'static str, long: &'static [&'static str], operands: Operands) -> Option<Rules> {
    Some(Rules { flags, valued, long, operands })
}

const GREP: &[&str] = &[
    "ignore-case", "line-number", "count", "files-with-matches", "files-without-match", "recursive", "invert-match", "word-regexp", "line-regexp", "only-matching", "quiet", "silent", "no-messages",
    "with-filename", "no-filename", "extended-regexp", "fixed-strings", "perl-regexp", "basic-regexp", "regexp", "after-context", "before-context", "context", "max-count", "include", "exclude",
    "exclude-dir", "color", "colour", "null", "text", "byte-offset", "initial-tab", "binary-files",
];
const RG: &[&str] = &[
    "ignore-case", "smart-case", "case-sensitive", "line-number", "no-line-number", "count", "count-matches", "files", "files-with-matches", "files-without-match", "hidden", "no-ignore", "no-ignore-vcs",
    "glob", "iglob", "type", "type-not", "type-list", "after-context", "before-context", "context", "max-count", "max-depth", "max-columns", "max-columns-preview", "word-regexp", "line-regexp",
    "only-matching", "fixed-strings", "pcre2", "multiline", "multiline-dotall", "invert-match", "quiet", "no-heading", "heading", "with-filename", "no-filename", "color", "colors", "sort", "sortr",
    "stats", "trim", "json", "vimgrep", "column", "no-column", "null", "regexp", "replace", "unrestricted", "no-messages", "no-config", "passthru", "threads", "encoding", "crlf", "pretty", "text",
];
const SORT: &[&str] = &[
    "reverse", "numeric-sort", "unique", "ignore-case", "key", "field-separator", "human-numeric-sort", "version-sort", "general-numeric-sort", "month-sort", "random-sort", "stable", "check",
    "zero-terminated", "dictionary-order", "ignore-leading-blanks", "ignore-nonprinting",
];
const LS: &[&str] = &["all", "almost-all", "color", "human-readable", "recursive", "reverse", "sort", "time", "size", "directory", "classify", "group-directories-first", "inode", "full-time", "time-style", "format"];
const DIFF: &[&str] = &[
    "brief", "unified", "context", "side-by-side", "ignore-case", "ignore-all-space", "ignore-space-change", "ignore-blank-lines", "ignore-trailing-space", "ignore-tab-expansion", "color", "new-file",
    "text", "strip-trailing-cr", "width", "report-identical-files", "suppress-common-lines", "minimal", "normal", "label",
];
const GIT_DIFF: &[&str] = &[
    "oneline", "stat", "shortstat", "numstat", "name-only", "name-status", "patch", "no-patch", "graph", "all", "branches", "tags", "remotes", "decorate", "no-decorate", "pretty", "format",
    "abbrev-commit", "no-abbrev-commit", "abbrev", "author", "committer", "grep", "since", "until", "after", "before", "date", "max-count", "skip", "reverse", "first-parent", "merges", "no-merges",
    "follow", "cached", "staged", "word-diff", "word-diff-regex", "color", "no-color", "color-words", "unified", "minimal", "patience", "histogram", "diff-algorithm", "ignore-all-space",
    "ignore-space-change", "ignore-space-at-eol", "ignore-blank-lines", "ignore-cr-at-eol", "function-context", "find-renames", "find-copies", "no-renames", "diff-filter", "summary", "relative",
    "no-prefix", "check", "exit-code", "quiet", "raw", "full-index", "binary", "no-ext-diff", "no-textconv", "compact-summary", "dirstat", "topo-order", "date-order", "author-date-order", "left-right",
    "cherry", "cherry-pick", "cherry-mark", "merge-base", "not", "no-walk", "regexp-ignore-case", "all-match", "invert-grep", "extended-regexp", "fixed-strings", "perl-regexp", "no-notes", "source",
    "color-moved", "no-color-moved", "left-only", "right-only", "boundary", "parents", "children", "walk-reflogs",
];

/// Long options of `grep` and `rg` whose value may be the next word.
const LONG_VALUED: &[&str] = &[
    "regexp", "after-context", "before-context", "context", "max-count", "include", "exclude", "exclude-dir", "binary-files", "glob", "iglob", "type", "type-not", "max-depth", "max-columns", "colors",
    "sort", "sortr", "replace", "threads", "encoding",
];

fn of_program(name: &str) -> Option<Rules> {
    use Operands::*;
    match name {
        "ls" | "dir" | "Get-ChildItem" | "Get-Item" | "Test-Path" | "Resolve-Path" => rules("*", "", LS, Names),
        "cat" | "type" | "Get-Content" => rules("*", "", &["number", "number-nonblank", "show-all", "show-ends", "show-tabs", "show-nonprinting", "squeeze-blank"], Files),
        "head" => rules("*", "", &["lines", "bytes", "quiet", "silent", "verbose", "zero-terminated"], Files),
        "tail" => rules("*", "", &["lines", "bytes", "quiet", "silent", "verbose", "zero-terminated", "follow", "retry", "pid", "sleep-interval"], Files),
        "wc" => rules("*", "", &["bytes", "chars", "lines", "words", "max-line-length"], Names),
        "du" => rules("*", "", &["human-readable", "max-depth", "summarize", "total", "all", "apparent-size", "exclude", "threshold", "time"], Names),
        "df" => rules("*", "", &["human-readable", "type", "all", "total", "local", "inodes", "portability", "print-type"], Names),
        "stat" => rules("*", "", &["format", "printf", "terse", "dereference", "file-system"], Names),
        "file" => rules("bhiIkLNnr", "", &["brief", "mime", "mime-type", "mime-encoding", "dereference", "no-dereference"], Names),
        // `-o` and `-R` write files.
        // It reads on after `L`, `P` and `I`, whose values are the next words.
        "tree" => rules("adfilpsugDFQNSnCAxhrtUcvXJqLPI0123456789", "", &["dirsfirst", "filesfirst", "noreport", "du", "si", "prune", "filelimit", "gitignore", "inodes", "device", "sort", "matchdirs", "ignore-case", "charset"], Names),
        // `-f` reads patterns from a file, `-R` follows links out of the folder.
        "grep" => rules("aEFGHIhiLlnoPqrsvwxzcbUTyZ0123456789", "ABCme", GREP, Pattern),
        // `--pre` and `-z` start programs, `-f` reads patterns from a file, `-L` follows links.
        "rg" => rules("acFHiIlnNopPqsSuUvwx0.", "ABCeEgjmMrtTd", RG, Pattern),
        // Its options can put the file before the pattern, so every word counts as a file.
        "Select-String" => rules("*", "", &[], Files),
        // `-o` and `-T` write files, `--compress-program` starts a program.
        "sort" => rules("bcCdfghiMmnRrsuVz", "kt", SORT, Files),
        "uniq" => rules("cdDiuz", "fsw", &["count", "repeated", "unique", "ignore-case", "skip-fields", "skip-chars", "check-chars", "all-repeated", "group", "zero-terminated"], OneFile),
        "cut" => rules("nsz", "bcdf", &["delimiter", "fields", "characters", "bytes", "only-delimited", "output-delimiter", "complement", "zero-terminated"], Files),
        // `-l` starts `pr`, `-r` follows links.
        "diff" => rules("aBbcdeEiNnpqstTuwyZ0123456789", "CUWIF", DIFF, Files),
        "date" => rules("uR", "I", &["utc", "universal", "rfc-email", "iso-8601", "rfc-3339"], Format),
        "tr" => rules("*", "", &["delete", "squeeze-repeats", "complement", "truncate-set1"], Text),
        "echo" | "pwd" | "whoami" | "uname" | "which" | "basename" | "dirname" | "uptime" | "id" | "cal" | "true" | "Get-Location" | "Get-Date" | "Measure-Object" => {
            rules("*", "", &["all", "kernel-name", "kernel-release", "machine", "operating-system", "pretty", "since", "suffix", "multiple", "zero", "user", "group", "groups", "name"], Text)
        }
        "realpath" => rules("*", "", &["relative-to", "relative-base", "canonicalize-existing", "canonicalize-missing", "no-symlinks", "zero", "quiet"], Names),
        // With a name, this renames the computer.
        "hostname" => rules("fsiIdA", "", &["fqdn", "short", "ip-address", "all-ip-addresses", "domain", "long"], Format),
        _ => None,
    }
}

/// Options before the subcommand (`-c`, `-C`, `--exec-path`) can change what git runs, so the
/// subcommand comes first.
fn of_git(sub: &str) -> Option<Rules> {
    use Operands::Repository;
    match sub {
        "status" => rules("sbvz", "uM", &["short", "branch", "porcelain", "long", "untracked-files", "ignored", "show-stash", "ahead-behind", "no-ahead-behind", "renames", "no-renames", "column", "null", "verbose"], Repository),
        // `-O` reads an order file, `--ext-diff`, `--textconv` and `--show-signature` start programs.
        "log" | "diff" | "show" => rules("pusqzcmrtwbRaiEFPgW0123456789", "nUSGLMCBlDX", GIT_DIFF, Repository),
        "blame" => rules("bcefklnpstw", "LMC", &["porcelain", "line-porcelain", "incremental", "root", "show-stats", "date", "abbrev", "reverse", "first-parent", "show-name", "show-number", "show-email"], Repository),
        "ls-files" => rules("cdmosituvzkf", "x", &["cached", "deleted", "modified", "others", "stage", "unmerged", "exclude-standard", "full-name", "error-unmatch", "eol", "directory", "no-empty-directory", "exclude"], Repository),
        "rev-parse" => rules("q", "", &["abbrev-ref", "short", "verify", "show-toplevel", "git-dir", "is-inside-work-tree", "is-inside-git-dir", "show-prefix", "show-cdup", "all", "branches", "tags", "remotes", "symbolic-full-name", "absolute-git-dir", "git-common-dir", "quiet", "is-bare-repository"], Repository),
        "describe" => rules("", "", &["tags", "always", "dirty", "long", "abbrev", "all", "match", "exclude", "first-parent", "contains", "exact-match", "candidates"], Repository),
        // With a name these create, move or delete; only plain listing is read-only.
        "branch" => rules("arvl", "", &["list", "all", "remotes", "show-current", "verbose"], Repository),
        "tag" => rules("ln", "", &["list"], Repository),
        "remote" => rules("v", "", &["verbose"], Repository),
        _ => None,
    }
}

/// A command whose options are all on its program's list.
struct Reader<'a> {
    name: &'a str,
    sub: &'a str,
    operands: Vec<&'a Word>,
    options: Vec<&'a str>,
    /// Words that are the value of the option before them.
    values: Vec<&'a Word>,
    /// A pattern that begins with `*`, `?` or `[` stands before any `--`. The shell could put a
    /// file name that begins with `-` in its place, and the program would read that as an option.
    open_pattern: bool,
    rules: Rules,
}

/// An unquoted pattern that begins with `*`, `?` or `[`: the shell can put a name that begins with `-` in its place.
fn open_glob(word: &Word) -> bool {
    word.glob && word.text.starts_with(['*', '?', '['])
}

/// Whether the folder a command runs in holds a name that begins with `-`. True when that cannot be told.
fn has_option_like_names(folder: &Path) -> bool {
    let Ok(entries) = std::fs::read_dir(resolve_path(folder, ".")) else { return true };
    for (n, entry) in entries.enumerate() {
        match entry {
            Ok(entry) if n < MAX_ENTRIES && !entry.file_name().to_string_lossy().starts_with('-') => {}
            _ => return true,
        }
    }
    false
}

impl<'a> Reader<'a> {
    fn of(words: &'a [Word]) -> Option<Reader<'a>> {
        let (first, mut args) = words.split_first()?;
        if first.glob {
            return None;
        }
        let name = first.text.as_str();
        let mut sub = "";
        let rules = if name == "git" {
            let (word, rest) = args.split_first()?;
            (sub, args) = (word.text.as_str(), rest);
            of_git(sub)?
        } else {
            of_program(name)?
        };
        let (mut operands, mut options, mut values) = (vec![], vec![], vec![]);
        let mut open_pattern = false;
        let mut words = args.iter();
        while let Some(word) = words.next() {
            let text = word.text.as_str();
            if text == "--" {
                operands.extend(words);
                break;
            }
            if text == "-" || !text.starts_with('-') {
                open_pattern |= open_glob(word);
                operands.push(word);
                continue;
            }
            // A file name can take the place of a pattern in an option.
            if word.glob || !rules.permits(text) {
                return None;
            }
            options.push(text);
            // Which word is the pattern, and whether a folder follows it, depends on this.
            // An unquoted wildcard here is expanded the same way as a pattern operand.
            if rules.operands == Operands::Pattern && rules.takes_next(name, text) {
                if let Some(value) = words.next() {
                    // Not every grep takes the next word here, and then this one is an option.
                    if value.text.starts_with('-') && !text.ends_with('e') && text != "--regexp" {
                        return None;
                    }
                    open_pattern |= open_glob(value);
                    values.push(value);
                }
            }
        }
        let reader = Reader { name, sub, operands, options, values, open_pattern, rules };
        reader.writes_nothing().then_some(reader)
    }

    /// Programs whose words are not read by [`Rules`]: `find`, `sed -n` that prints lines by number, and
    /// `echo` of text that looks like an option. Only for [`line_reads`].
    fn in_a_line(words: &'a [Word]) -> Option<Reader<'a>> {
        use Operands::*;
        let (first, args) = words.split_first()?;
        if first.glob {
            return None;
        }
        let (operands, kind): (Vec<&Word>, Operands) = match first.text.as_str() {
            "echo" => (args.iter().all(|w| !w.glob).then(|| args.iter().collect())?, Text),
            "sed" => {
                let [n, script, files @ ..] = args else { return None };
                let by_number = |part: &str| {
                    let Some(lines) = part.trim().strip_suffix('p') else { return false };
                    let line = |l: &str| l == "$" || (!l.is_empty() && l.bytes().all(|b| b.is_ascii_digit()));
                    lines.split_once(',').map_or_else(|| line(lines), |(from, to)| line(from) && line(to))
                };
                if n.text != "-n" || script.glob || !script.text.split(';').all(by_number) || files.iter().any(|w| w.text.starts_with('-')) {
                    return None;
                }
                (files.iter().collect(), Files)
            }
            "find" => {
                let at = args.iter().position(|w| w.text.starts_with('-') || w.text == "!").unwrap_or(args.len());
                let (folders, tests) = args.split_at(at);
                let mut tests = tests.iter();
                while let Some(test) = tests.next() {
                    match test.text.as_str() {
                        "-o" | "-or" | "-a" | "-and" | "-not" | "!" | "-print" | "-empty" | "-prune" => {}
                        "-name" | "-iname" | "-path" | "-ipath" | "-type" | "-maxdepth" | "-mindepth" | "-size" | "-mtime" | "-mmin" => {
                            tests.next().filter(|value| !value.glob)?;
                        }
                        _ => return None,
                    }
                    if test.glob {
                        return None;
                    }
                }
                (folders.iter().collect(), Names)
            }
            _ => return None,
        };
        let open_pattern = operands.iter().any(|w| open_glob(w));
        Some(Reader { name: &first.text, sub: "", operands, options: vec![], values: vec![], open_pattern, rules: rules("", "", &[], kind)? })
    }

    /// What an operand can do besides being read.
    fn writes_nothing(&self) -> bool {
        match self.rules.operands {
            Operands::OneFile => self.operands.len() <= 1 && !self.operands.iter().any(|w| w.glob),
            Operands::Format => self.operands.iter().all(|w| self.name == "date" && !w.glob && w.text.starts_with('+')),
            Operands::Repository => match self.sub {
                "branch" | "tag" => self.operands.is_empty() || self.options.iter().any(|o| *o == "-l" || *o == "--list"),
                "remote" => self.operands.first().is_none_or(|w| w.text == "get-url"),
                _ => true,
            },
            _ => true,
        }
    }

    fn has(&self, letters: &[char], long: &[&str]) -> bool {
        self.options.iter().any(|o| match o.strip_prefix("--") {
            Some(name) => long.contains(&name.split('=').next().unwrap_or("")),
            None => {
                // Up to a letter that takes the rest of the word as its value.
                let end = o.find(|c| self.rules.valued.contains(c)).map_or(o.len(), |i| i + 1);
                o[1..end].contains(letters)
            }
        })
    }

    /// The operands that name files.
    fn files(&self) -> &[&'a Word] {
        let all = self.operands.as_slice();
        match self.rules.operands {
            Operands::Text | Operands::Format | Operands::Repository => &[],
            // An unquoted pattern with a `*` can turn into file names itself.
            Operands::Pattern if !self.has(&['e'], &["regexp", "files", "type-list"]) && all.first().is_some_and(|w| !w.glob) => &all[1..],
            _ => all,
        }
    }

    /// Whether it opens every file under a folder it is given.
    fn walks(&self) -> bool {
        match self.name {
            "rg" => !self.has(&[], &["files", "type-list"]),
            "grep" => self.has(&['r'], &["recursive"]),
            _ => false,
        }
    }
}

impl Rules {
    /// Whether an option's value is the next word.
    fn takes_next(&self, name: &str, option: &str) -> bool {
        match option.strip_prefix("--") {
            Some(long) => LONG_VALUED.contains(&long) || (name == "rg" && long == "color"),
            None => option.find(|c| self.valued.contains(c)).is_some_and(|at| at + 1 == option.len()),
        }
    }

    /// Whether an option is on the list, spelled in full.
    fn permits(&self, option: &str) -> bool {
        if let Some(long) = option.strip_prefix("--") {
            return self.long.contains(&long.split('=').next().unwrap_or(""));
        }
        let letters = &option[1..];
        if self.flags == "*" {
            return letters.chars().all(|c| c.is_ascii_alphanumeric());
        }
        for c in letters.chars() {
            if self.valued.contains(c) {
                return true;
            }
            if !self.flags.contains(c) {
                return false;
            }
        }
        true
    }
}

/// Whether every command of a pipeline can only read and print. Anything unsure is not.
pub(crate) fn only_reads(commands: &[Vec<Word>]) -> bool {
    commands.iter().all(|c| Reader::of(c).is_some())
}

/// Where a command runs, and the folders outside the working folder that are open to it.
struct Place<'a> {
    folder: PathBuf,
    open: &'a [PathBuf],
    ctx: &'a ToolCtx,
}

impl Place<'_> {
    fn classify(&self, path: &Path) -> Effect {
        let effect = classify_path(path, &self.ctx.workspace, &self.ctx.cfg, false);
        if effect == Effect::OutsideRead && self.open.iter().any(|open| path.starts_with(open)) {
            return Effect::LocalRead;
        }
        effect
    }

    /// Whether the file a word names may be another than the one [`resolve_path`] finds. The system
    /// follows a link before it takes a `..`, a pattern may match a link, and the shell knows patterns
    /// (`[[:alpha:]]`) that are not looked up here.
    fn leads_elsewhere(&self, word: &Word) -> bool {
        let raw = word.text.as_str();
        // What stands in quotes is no pattern to the shell, and is one to the look-up here.
        if word.glob && word.quoted {
            return true;
        }
        if word.glob && ["[:", "[.", "[="].iter().any(|class| raw.rfind(class) > raw.find('[')) {
            return true;
        }
        let parts: Vec<&str> = raw.split('/').collect();
        let Some(up) = parts.iter().rposition(|part| *part == "..") else { return false };
        if word.glob && parts[..up].iter().any(|part| part.contains(['*', '?', '['])) {
            return true;
        }
        let whole = resolve_path(&self.folder, raw);
        let (mut at, rest) = match raw.strip_prefix("~/") {
            Some(rest) => (dirs::home_dir().unwrap_or_default(), rest),
            None if raw.starts_with('/') => (PathBuf::from("/"), raw),
            None => (self.folder.clone(), raw),
        };
        for part in rest.split('/').filter(|part| !matches!(*part, "" | ".")) {
            if part == ".." {
                at = resolve_path(&at, ".");
                at.pop();
            } else {
                at.push(part);
            }
        }
        resolve_path(&at, ".") != whole
    }

    fn read_of(&self, raw: &str) -> Effect {
        // `~name` is another user's home folder.
        if raw.starts_with('~') && raw != "~" && !raw.starts_with("~/") {
            return Effect::SensitiveRead;
        }
        self.classify(&resolve_path(&self.folder, raw))
    }
}

/// The strictest effect of what a command proved to only read does read, given where its files are.
/// `cmd` is one that [`crate::permissions::classify_shell`] calls a local read.
pub(crate) fn reach(cmd: &str, ctx: &ToolCtx) -> Effect {
    let Some(commands) = pipeline(cmd) else { return Effect::ProcessExec };
    reach_from(&commands, &Place { folder: ctx.workspace.clone(), open: &[], ctx })
}

fn reach_from(commands: &[Vec<Word>], place: &Place) -> Effect {
    let unsure = Effect::SensitiveRead;
    let mut effect = Effect::LocalRead;
    for words in commands {
        let Some(reader) = Reader::of(words).or_else(|| Reader::in_a_line(words)) else { return Effect::ProcessExec };
        // Such a name would arrive as an option that nothing here looked at.
        if reader.open_pattern && has_option_like_names(&place.folder) {
            return Effect::ProcessExec;
        }
        // A name with a space at its end is looked up without it.
        let named = if reader.name == "git" { reader.operands.as_slice() } else { reader.files() };
        if reader.operands.iter().chain(&reader.values).any(|word| place.leads_elsewhere(word)) || named.iter().any(|word| word.text.trim() != word.text) {
            return Effect::ProcessExec;
        }
        if reader.name == "git" {
            if repository_runs_programs(&place.folder) {
                return Effect::ProcessExec;
            }
            // Two paths outside a repository make `git diff` an ordinary comparison.
            for word in &reader.operands {
                if word.glob {
                    effect = stricter(effect, matches_of(&word.text, false, place).unwrap_or(unsure));
                } else if word.text.starts_with(['/', '~']) || word.text.split('/').any(|part| part == "..") || place.folder.join(&word.text).symlink_metadata().is_ok() {
                    effect = stricter(effect, place.read_of(&word.text));
                }
            }
            continue;
        }
        let names_only = reader.rules.operands == Operands::Names;
        let files = reader.files();
        for word in files.iter().chain(&reader.values).filter(|w| w.text != "-") {
            effect = stricter(effect, if word.glob { matches_of(&word.text, names_only, place).unwrap_or(unsure) } else { place.read_of(&word.text) });
        }
        if reader.walks() {
            let hidden = reader.name != "rg" || reader.has(&['u', '.', 'g'], &["hidden", "no-ignore", "no-ignore-vcs", "unrestricted", "glob", "iglob"]) || reader.options.iter().any(|o| o.starts_with("-g"));
            let here = Word { text: ".".into(), ..Default::default() };
            let folders = if files.is_empty() { vec![&here] } else { files.to_vec() };
            for word in folders {
                // A pattern's matches can be folders too, so its whole folder counts.
                let folder = if word.glob { before_glob(&word.text) } else { &word.text };
                effect = stricter(effect, tree_of(&resolve_path(&place.folder, folder), hidden, place).unwrap_or(unsure));
            }
        }
    }
    effect
}

// ---------- several commands on one line ----------

/// What joins a command to the one before it.
#[derive(Clone, Copy, PartialEq, Debug)]
enum Link {
    /// `;` or a new line: it runs in any case.
    Then,
    /// `&&`
    And,
    /// `||`
    Or,
}

struct Step {
    link: Link,
    /// A pipeline.
    commands: Vec<Vec<Word>>,
}

impl Step {
    fn is_empty(&self) -> bool {
        self.commands.iter().all(Vec::is_empty)
    }
}

/// The pipelines of a line joined by `;`, `&&`, `||` and new lines, as bash and its relatives read it.
/// None when it holds anything that could run, write or hide something else: a substitution, a
/// variable, a subshell, a file it writes to or reads from, a background job, a comment, or a
/// backslash outside single quotes.
fn steps(cmd: &str) -> Option<Vec<Step>> {
    if odd_characters(cmd) {
        return None;
    }
    let chars: Vec<char> = cmd.trim().chars().collect();
    let mut steps = vec![Step { link: Link::Then, commands: vec![vec![]] }];
    let mut word: Option<Word> = None;
    let mut i = 0;
    while i < chars.len() {
        let (c, next) = (chars[i], chars.get(i + 1).copied());
        i += 1;
        let ends = c.is_whitespace() || matches!(c, ';' | '&' | '|');
        if ends {
            if let Some(word) = word.take() {
                // In quotes the shell leaves `~` alone.
                if word.quoted && word.text.starts_with('~') {
                    return None;
                }
                steps.last_mut()?.commands.last_mut()?.push(word);
            }
        }
        match c {
            '\'' | '"' => {
                let word = word.get_or_insert_with(Word::default);
                word.quoted = true;
                loop {
                    let inner = *chars.get(i)?;
                    i += 1;
                    match inner {
                        end if end == c => break,
                        '$' | '`' | '\\' if c == '"' => return None,
                        inner => word.text.push(inner),
                    }
                }
            }
            '\n' if steps.last()?.is_empty() => {}
            '\n' | ';' => {
                if steps.last()?.is_empty() {
                    return None;
                }
                steps.push(Step { link: Link::Then, commands: vec![vec![]] });
            }
            '&' | '|' if next == Some(c) => {
                if steps.last()?.is_empty() {
                    return None;
                }
                i += 1;
                steps.push(Step { link: if c == '&' { Link::And } else { Link::Or }, commands: vec![vec![]] });
            }
            '|' if next != Some('&') => steps.last_mut()?.commands.push(vec![]),
            '>' => {
                // Only `2>&1` and a throw-away to /dev/null write nothing.
                if word.take().is_some_and(|w| w.quoted || !matches!(w.text.as_str(), "1" | "2")) {
                    return None;
                }
                let rest = &chars[i..];
                let target = ["&1", "&2", "/dev/null", " /dev/null"].into_iter().map(|t| t.chars().collect::<Vec<_>>()).find(|t| rest.starts_with(t) && rest.get(t.len()).is_none_or(|n| n.is_whitespace() || matches!(n, ';' | '|' | '&')))?;
                i += target.len();
            }
            '&' | '|' | '\\' | '$' | '`' | '(' | ')' | '{' | '}' | '<' | '#' | '\r' => return None,
            c if c.is_whitespace() => {}
            c => {
                let word = word.get_or_insert_with(Word::default);
                word.glob |= matches!(c, '*' | '?' | '[');
                word.text.push(c);
            }
        }
    }
    if let Some(word) = word {
        if word.quoted && word.text.starts_with('~') {
            return None;
        }
        steps.last_mut()?.commands.last_mut()?.push(word);
    }
    // `a;` is `a`.
    if steps.len() > 1 && steps.last().is_some_and(|s| s.link == Link::Then && s.is_empty() && s.commands.len() == 1) {
        steps.pop();
    }
    steps.iter().all(|s| s.commands.iter().all(|c| !c.is_empty())).then_some(steps)
}

fn is_cd(step: &Step) -> bool {
    matches!(step.commands.as_slice(), [words] if words[0].text == "cd")
}

/// Whether a line of commands can only read, print and change folder. Where its files are is not
/// looked at.
pub(crate) fn line_only_reads(cmd: &str) -> bool {
    !cfg!(windows) && steps(cmd).is_some_and(|steps| steps.iter().all(|s| is_cd(s) || s.commands.iter().all(|c| Reader::of(c).or_else(|| Reader::in_a_line(c)).is_some())))
}

/// The strictest effect of a line of commands that can only read, by what it reads. Each `cd` counts:
/// what follows is looked at from the folder it leads to, and that folder is read too. `open` are
/// folders outside the working folder that this command may read. None when the line is not proved to
/// only read.
pub(crate) fn line_reads(cmd: &str, open: &[PathBuf], ctx: &ToolCtx) -> Option<Effect> {
    if !line_only_reads(cmd) {
        return None;
    }
    let mut place = Place { folder: dunce::canonicalize(&ctx.workspace).unwrap_or_else(|_| ctx.workspace.clone()), open, ctx };
    let mut effect = Effect::LocalRead;
    // Whether the last `cd` ran for certain, and whether the next one may be skipped because a command
    // before it failed or did not.
    let (mut sure, mut may_skip) = (true, false);
    let mut through_a_link = false;
    // After `a || cd b` the rest runs in one folder or the other, whatever joins it.
    let mut lost = false;
    for step in steps(cmd)? {
        if lost || (step.link != Link::And && !sure) {
            return None;
        }
        may_skip = match step.link {
            Link::Then => false,
            Link::And => may_skip,
            Link::Or => true,
        };
        if !is_cd(&step) {
            may_skip = true;
            match reach_from(&step.commands, &place) {
                Effect::ProcessExec => return None,
                read => effect = stricter(effect, read),
            }
            continue;
        }
        let [_, to] = step.commands[0].as_slice() else { return None };
        let raw = to.text.as_str();
        if to.glob || raw.is_empty() || raw.trim() != raw || raw.starts_with('-') || (raw.starts_with('~') && raw != "~" && !raw.starts_with("~/")) {
            return None;
        }
        // The shell takes `..` from the name it went in by, which is not where a link leads.
        if through_a_link && !raw.starts_with(['/', '~']) && raw.split('/').any(|part| part == "..") {
            return None;
        }
        let to = resolve_path(&place.folder, raw);
        if !to.is_dir() {
            return None;
        }
        through_a_link |= to != crate::permissions::written_from(&place.folder, raw);
        place.folder = to;
        effect = stricter(effect, place.read_of("."));
        sure &= !may_skip;
        lost = step.link == Link::Or;
    }
    Some(effect)
}

/// The folder in front of the first part that has a pattern.
fn before_glob(raw: &str) -> &str {
    let first = raw.find(['*', '?', '[']).unwrap_or(raw.len());
    match raw[..first].rfind('/') {
        Some(0) => "/",
        Some(at) => &raw[..at],
        None => ".",
    }
}

/// The strictest read among the files a pattern stands for. None when that cannot be told.
fn matches_of(raw: &str, names_only: bool, place: &Place) -> Option<Effect> {
    let folder = before_glob(raw);
    let effect = place.read_of(folder);
    if names_only || effect == Effect::Refused {
        return Some(effect);
    }
    let dir = resolve_path(&place.folder, folder);
    let pattern = raw.rsplit('/').next().unwrap_or(raw);
    if raw[..raw.len() - pattern.len()].contains(['*', '?', '[']) {
        // The pattern may go through a link, which a walk does not.
        let links = ignore::WalkBuilder::new(&dir).standard_filters(false).follow_links(false).build().take(MAX_ENTRIES).flatten().any(|e| e.path_is_symlink());
        return if links { None } else { tree_of(&dir, true, place).map(|tree| stricter(effect, tree)) };
    }
    let glob = globset::GlobBuilder::new(pattern).literal_separator(true).backslash_escape(false).build().ok()?.compile_matcher();
    let mut strictest = effect;
    let Ok(entries) = std::fs::read_dir(&dir) else { return Some(effect) };
    for (n, entry) in entries.flatten().enumerate() {
        if n >= MAX_ENTRIES {
            return None;
        }
        let name = entry.file_name();
        // The shell leaves hidden files out of a pattern that does not start with a dot.
        let hidden = name.to_string_lossy().starts_with('.') && !pattern.starts_with(['.', '[']);
        if !hidden && glob.is_match(&name) {
            strictest = stricter(strictest, place.classify(&resolve_path(&dir, &name.to_string_lossy())));
        }
    }
    Some(strictest)
}

/// The strictest read of a search through a folder. `all` counts the hidden and ignored files, which
/// `rg` skips by itself. None when the folder is too large to look through.
fn tree_of(folder: &Path, all: bool, place: &Place) -> Option<Effect> {
    if !folder.is_dir() {
        return Some(Effect::LocalRead);
    }
    let walk = ignore::WalkBuilder::new(folder).standard_filters(!all).follow_links(false).build();
    let mut effect = Effect::LocalRead;
    for (n, entry) in walk.enumerate() {
        if n >= MAX_ENTRIES {
            return None;
        }
        let Ok(entry) = entry else { continue };
        if is_secret_path(entry.path()) {
            effect = stricter(effect, place.classify(entry.path()));
        }
    }
    Some(effect)
}

/// Settings of a repository that make a plain `git status`, `log` or `diff` start a program, or that
/// bring in settings from another file.
const RUNNING_SETTINGS: &[&str] = &["fsmonitor", "external", "textconv", "clean", "smudge", "process", "program", "pager", "command", "sshcommand", "askpass", "editor", "promisor", "partialclone", "uploadpack", "vcs"];

/// Whether the repository around `workspace` has a setting of its own that starts a program. The
/// owner's settings, in the home folder, are the owner's choice; these come with the folder.
fn repository_runs_programs(workspace: &Path) -> bool {
    let mut dot_git = None;
    for dir in workspace.ancestors() {
        let found = dir.join(".git");
        if found.symlink_metadata().is_ok() {
            dot_git = Some(found);
            break;
        }
        // A folder can itself be a bare repository, also one inside another repository.
        let has = |name: &str| dir.join(name).symlink_metadata().is_ok();
        if (has("objects") && has("config")) || (has("HEAD") && (has("objects") || has("commondir"))) {
            return true;
        }
    }
    let Some(dot_git) = dot_git else { return false };
    let by_name = !dot_git.is_dir();
    let git_dir = if !by_name {
        // Git passes over a `.git` that is no repository, and takes one further up.
        if !dot_git.join("objects").is_dir() || !dot_git.join("refs").is_dir() || !std::fs::read_to_string(dot_git.join("HEAD")).is_ok_and(|head| names_a_commit(&head)) {
            return true;
        }
        dot_git
    } else {
        // A worktree's `.git` file names its folder, which names the shared one.
        let named = std::fs::read_to_string(&dot_git).ok().and_then(|t| t.trim_end_matches(['\n', '\r']).strip_prefix("gitdir: ").map(str::to_string));
        let Some(named) = named else { return true };
        dot_git.parent().unwrap_or(workspace).join(named)
    };
    // Git takes both names as they stand, but for the end of the line.
    let shared = std::fs::read_to_string(git_dir.join("commondir")).map_or_else(|_| git_dir.clone(), |p| git_dir.join(p.trim_end_matches(['\n', '\r'])));
    if by_name && !(git_dir.is_dir() && shared.join("config").is_file()) {
        return true;
    }
    let files: [PathBuf; 3] = [shared.join("config"), git_dir.join("config"), git_dir.join("config.worktree")];
    files.iter().any(|file| match std::fs::read(file) {
        Ok(text) => sets_a_program(&String::from_utf8_lossy(&text)),
        Err(e) => e.kind() != std::io::ErrorKind::NotFound,
    })
}

fn names_a_commit(head: &str) -> bool {
    let head = head.trim();
    head.strip_prefix("ref:").is_some_and(|name| name.trim().starts_with("refs/")) || (matches!(head.len(), 40 | 64) && head.bytes().all(|b| b.is_ascii_hexdigit()))
}

fn sets_a_program(config: &str) -> bool {
    config.lines().any(|line| {
        let line = line.trim().to_lowercase();
        if line.starts_with(['#', ';']) {
            return false;
        }
        // Several sections may stand on one line.
        if line.split('[').skip(1).any(|section| section.trim_start().starts_with("include")) {
            return true;
        }
        // A setting may stand on its section's line, and the section's own name may hold a bracket.
        line.split(']').any(|part| RUNNING_SETTINGS.contains(&part.split('=').next().unwrap_or("").trim()))
    })
}

/// Settings for a git that only reads: it starts no monitor and no hook, and does not look into the
/// submodules, which have settings of their own. Nor does it take a folder without a `.git` for a
/// repository, since such a one can come inside another.
pub(crate) const GIT_SETTINGS: [(&str, &str); 9] = [
    ("GIT_CONFIG_COUNT", "4"),
    ("GIT_CONFIG_KEY_3", "safe.bareRepository"),
    ("GIT_CONFIG_VALUE_3", "explicit"),
    ("GIT_CONFIG_KEY_0", "core.fsmonitor"),
    ("GIT_CONFIG_VALUE_0", "false"),
    ("GIT_CONFIG_KEY_1", "core.hooksPath"),
    ("GIT_CONFIG_VALUE_1", "/dev/null"),
    ("GIT_CONFIG_KEY_2", "diff.ignoreSubmodules"),
    ("GIT_CONFIG_VALUE_2", "dirty"),
];

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;
    use crate::memory::Memory;
    use crate::permissions::classify_shell;
    use crate::store::Store;
    use std::sync::Arc;

    fn ctx(ws: &Path) -> ToolCtx {
        let store = Store::in_memory().unwrap();
        let cfg = Arc::new(Config { home: ws.join(".heron-home"), ..Default::default() });
        ToolCtx { workspace: dunce::canonicalize(ws).unwrap(), memory: Memory::new(store.clone(), None), store, session_id: "t".into(), cfg, tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None }
    }

    #[cfg(unix)]
    #[test]
    fn options_are_read_as_the_program_reads_them() {
        for c in [
            "rg \"--pre=sh\" . page.txt", "rg --pre sh . page.txt", "rg -z x", "sort --compress-prog=sh -S 1k big.txt", "sort a \"-o\" b", "sort a \\-o b", "sort --o=b a", "sort -uo b a", "sort a -'o' b",
            "git diff \"--output=x\"", "git log --outp=x", "git diff --ext-diff", "git -c core.pager=sh log", "tree \"-o\" z", "tree -Ro z", "tree -Lo 2 z", "tree -aPo x z", "tree -Io x z", "grep --context -r KEY .", "grep -C -r KEY .", "uniq a b", "uniq a *", "date 010100002030", "hostname other",
            "git branch new", "git tag v1", "git remote add a b", "sort *.txt -*", "cat 'open", "find . -name x",
        ] {
            assert_ne!(classify_shell(c), Effect::LocalRead, "{c}");
        }
        for c in [
            "rg -n 'fn main' src", "rg -A3 \"two words\" src", "sort -t, -k2 names.csv", "grep -rn --include='*.rs' TODO src", "git log --oneline -5 --author='Sam Lee'", "git log -5 --format='%h'", "git diff --stat HEAD~1",
            "git show HEAD -- src/lib.rs", "tree -L 2 src", "tree -aI target -L 3", "grep -C 2 KEY a.txt", "grep -e -x a.txt", "ls -la src/*.rs", "cut -d, -f1 names.csv", "head -n 5 a.txt", "wc -l < /dev/null",
        ] {
            let expect = if c.contains('%') || c.contains('<') { Effect::ProcessExec } else { Effect::LocalRead };
            assert_eq!(classify_shell(c), expect, "{c}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn a_pattern_is_no_plain_read_where_a_file_name_could_pass_as_an_option() {
        let dir = tempfile::tempdir().unwrap();
        let ws = dir.path();
        std::fs::create_dir(ws.join("src")).unwrap();
        for name in ["a.txt", "b.txt", "src/c.txt"] {
            std::fs::write(ws.join(name), "x").unwrap();
        }
        let ctx = ctx(ws);
        for c in ["sort *.txt", "cat *", "rg x *.txt", "git log *.txt", "wc -l ?.txt", "ls [ab].txt"] {
            assert_eq!(reach(c, &ctx), Effect::LocalRead, "{c}");
        }
        std::fs::write(ws.join("-o.txt"), "x").unwrap();
        for c in ["sort *.txt", "cat *", "rg x *.txt", "git log *.txt", "wc -l ?.txt", "ls [ab].txt", "sort */c.txt"] {
            assert_eq!(reach(c, &ctx), Effect::ProcessExec, "{c}");
        }
        // The name cannot stand first in these, so they stay a read.
        for c in ["sort src/*.txt", "cat ./*.txt", "sort -- *.txt", "cat a.txt"] {
            assert_eq!(reach(c, &ctx), Effect::LocalRead, "{c}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn an_option_value_pattern_is_no_plain_read_where_a_file_name_could_pass_as_an_option() {
        let dir = tempfile::tempdir().unwrap();
        let ws = dir.path();
        std::fs::create_dir(ws.join("src")).unwrap();
        for name in ["a.txt", "b.txt", "src/c.txt"] {
            std::fs::write(ws.join(name), "x").unwrap();
        }
        let ctx = ctx(ws);
        for c in ["rg -e *", "grep --regexp *", "rg -g *", "rg -e foo", "rg -e '*.rs'", "grep --regexp '*.rs'", "rg -g '*.rs' foo"] {
            assert_eq!(reach(c, &ctx), Effect::LocalRead, "{c}");
        }
        // The whole word holds the wildcard, so this is not a plain read.
        assert_eq!(reach("rg --regexp=*", &ctx), Effect::ProcessExec);
        std::fs::write(ws.join("-o.txt"), "x").unwrap();
        for c in ["rg -e *", "grep --regexp *", "rg -g *", "rg --glob *", "grep -e *", "rg --regexp=*"] {
            assert_eq!(reach(c, &ctx), Effect::ProcessExec, "{c}");
        }
        // Quoted or plain values are not expanded by the shell.
        for c in ["rg -e foo", "rg -e '*.rs'", "grep --regexp '*.rs'", "rg -g '*.rs' foo"] {
            assert_eq!(reach(c, &ctx), Effect::LocalRead, "{c}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn a_read_counts_by_the_file_it_reaches() {
        let dir = tempfile::tempdir().unwrap();
        let ws = dir.path();
        for (name, text) in [("notes.md", "x"), ("src/main.rs", "x"), ("app/.env", "KEY=1"), ("clean/a.txt", "x")] {
            let file = ws.join(name);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, text).unwrap();
        }
        let ctx = ctx(ws);
        for c in ["cat notes.md", "cat *.md", "cat src/*", "grep -r KEY src", "grep -rn KEY clean", "grep -rn -A 3 KEY clean", "rg -A 3 KEY", "rg KEY", "ls -a app", "ls app/*", "sort notes.md | uniq -c", "cat app/*", "grep KEY notes.md"] {
            assert_eq!(reach(c, &ctx), Effect::LocalRead, "{c}");
        }
        for c in ["cat app/.en?", "cat app/.e*", "cat app/[.]env", "cat a*/.env*", "grep -r KEY .", "grep -rh KEY app", "grep -r KEY *", "rg --hidden KEY", "rg -uu KEY", "rg -g '.env' KEY", "rg -g .env KEY notes.md app", "grep -r -m 1 KEY", "grep -r -m 1 notes.md", "grep -r --max-count 1 KEY app", "cat ~root/x", "sort app/.en?"] {
            assert_eq!(reach(c, &ctx), Effect::SensitiveRead, "{c}");
        }
        // A link counts as what it leads to.
        std::os::unix::fs::symlink(ws.join("app/.env"), ws.join("plain.txt")).unwrap();
        assert_eq!(reach("cat plain.txt", &ctx), Effect::SensitiveRead);
        assert_eq!(reach("cat pl*", &ctx), Effect::SensitiveRead);
        // A read elsewhere is what `read_file` would call it.
        for file in ["~/Documents/tax.txt", "/etc/hosts", "../x"] {
            assert_eq!(reach(&format!("cat {file}"), &ctx), classify_path(&resolve_path(&ctx.workspace, file), &ctx.workspace, &ctx.cfg, false), "{file}");
        }
        assert_ne!(reach("cat ~/Documents/tax.txt", &ctx), Effect::LocalRead);
    }

    #[test]
    fn a_repository_that_names_programs_is_not_only_read() {
        for config in [
            "[core]\n\tfsmonitor = ./f.sh\n", "[core] fsMonitor=./f.sh", "[diff \"a]b\"] command = x", "[diff \"x\"]\ntextconv=./t", "[filter \"x\"]\n clean = ./c", "[include]\npath = other",
            "[core][include]\npath=o", "[ includeIf \"gitdir:x\"]\npath=o", "[diff]\nexternal=./d",
        ] {
            assert!(sets_a_program(config), "{config}");
        }
        assert!(!sets_a_program("[core]\n\tbare = false\n# fsmonitor = x\n[remote \"origin\"]\n\turl = https://example.com/a.git\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n[branch \"main\"]\n\tremote = origin\n"));

        let dir = tempfile::tempdir().unwrap();
        let ctx = ctx(dir.path());
        assert_eq!(reach("git status", &ctx), Effect::LocalRead);
        for dir_in in ["objects", "refs"] {
            std::fs::create_dir_all(dir.path().join(".git").join(dir_in)).unwrap();
        }
        std::fs::write(dir.path().join(".git/HEAD"), "ref: refs/heads/main").unwrap();
        std::fs::write(dir.path().join(".git/config"), "[core]\nbare = false\n").unwrap();
        assert_eq!(reach("git status", &ctx), Effect::LocalRead);
        std::fs::write(dir.path().join(".git/config"), "[core]\nfsmonitor = ./f.sh\n").unwrap();
        assert_eq!(reach("git status", &ctx), Effect::ProcessExec);
        // A worktree's settings are its repository's.
        let tree = dir.path().join("tree");
        std::fs::create_dir_all(dir.path().join(".git/worktrees/tree")).unwrap();
        std::fs::create_dir(&tree).unwrap();
        std::fs::write(dir.path().join(".git/worktrees/tree/commondir"), "../..\n").unwrap();
        std::fs::write(tree.join(".git"), format!("gitdir: {}\n", dir.path().join(".git/worktrees/tree").display())).unwrap();
        assert!(repository_runs_programs(&tree));
        // A bare repository inside a clean one, and a `.git` that git passes over.
        std::fs::write(dir.path().join(".git/config"), "[core]\nbare = false\n").unwrap();
        for folder in ["lib/objects", "lib/refs", "lib/src", "odd/.git", "fine"] {
            std::fs::create_dir_all(dir.path().join(folder)).unwrap();
        }
        std::fs::write(dir.path().join("lib/HEAD"), "ref: refs/heads/main").unwrap();
        for folder in ["thin", " ", "junk/.git/objects", "junk/.git/refs"] {
            std::fs::create_dir_all(dir.path().join(folder)).unwrap();
        }
        for (file, text) in [("thin/HEAD", "ref: refs/heads/main"), ("thin/commondir", "../lib"), ("junk/.git/HEAD", "junk")] {
            std::fs::write(dir.path().join(file), text).unwrap();
        }
        assert!(repository_runs_programs(&dir.path().join("thin")) && repository_runs_programs(&dir.path().join("junk")));
        assert_eq!(line_reads("cd ' ' && git diff", &[], &ctx), None);
        // A name with a space at its end is another folder, and one that is not there is not known.
        for (folder, text) in [("spaced", "gitdir: real \n"), ("lost", "gitdir: gone\n")] {
            std::fs::create_dir_all(dir.path().join(folder).join("real")).unwrap();
            std::fs::write(dir.path().join(folder).join(".git"), text).unwrap();
            assert!(repository_runs_programs(&dir.path().join(folder)), "{folder}");
        }
        for (folder, runs) in [("lib", true), ("lib/src", true), ("odd", true), ("fine", false)] {
            assert_eq!(repository_runs_programs(&dir.path().join(folder)), runs, "{folder}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn a_line_only_reads_when_each_part_does() {
        for c in [
            "cat a; cat b", "cd src && ls\ngit log -3", "ls && echo '---' && wc -l a 2>/dev/null", "grep 'x\\|$y' a || echo no", "sed -n '1,20p;30p' a", "sed -n '5,$p' a b", "find . -name '*.rs' ! -path './target/*' -type f | head", "cat a;", "ls 2>&1 | tail -3",
        ] {
            assert!(line_only_reads(c), "{c}");
        }
        for c in [
            "cat a > b", "cat a >b", "cat a 2>err", "cat a >/dev/nullx", "cat a & rm b", "ls; rm a", "ls && touch x", "echo $(rm a)", "echo \"$(rm a)\"", "echo `rm a`", "echo \"`rm a`\"", "cat <(rm a)", "cat < a", "(ls)", "{ ls; }", "ls # x", "ls \\; rm a", "echo \"a\\\"; rm b; \"",
            "ls |& cat", "ls ;; ls", "; ls", "ls && ", "ls | ", "ls || && ls", "x=1; ls", "for f in a; do ls; done", "cat 'a", "cat \"~/x\"", "{rm,-rf,x}", "sed -i 's/a/b/' a", "sed -n '1w x' a", "sed -n '1p' a -i", "sed -n '1e rm' a", "sed '1,2p' a", "sed -n 1,2p -i a",
            "find . -delete", "find . -exec rm x", "find . -execdir rm x", "find . -ok rm x", "find . -fprint x", "find . -fls x", "find -L . -name x", "find . -name *.rs", "find . -name x -delete", "ls | cd x", "echo a >& b", "ls &> x", "cat a 12>/dev/null x>b",
            "echo x >&1\u{a0}y", "echo\u{a0}/e.sh", "cat\u{b}a", "cat a\rb", "ls\u{2003}&& ls",
        ] {
            assert!(!line_only_reads(c), "{c}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn a_line_reads_from_the_folder_each_cd_leads_to() {
        let dir = tempfile::tempdir().unwrap();
        let ws = dunce::canonicalize(dir.path()).unwrap();
        for folder in ["in/deep", "app", "repo/.git"] {
            std::fs::create_dir_all(ws.join(folder)).unwrap();
        }
        std::fs::write(ws.join("app/.env"), "K=1").unwrap();
        std::fs::write(ws.join("repo/.git/config"), "[core]\nfsmonitor = ./f.sh\n").unwrap();
        std::os::unix::fs::symlink(ws.join("in/deep"), ws.join("link")).unwrap();
        let ctx = ctx(&ws);
        let read = |c: &str| line_reads(c, &[], &ctx);
        for c in ["cd in && cat a", "cd in/deep && cat ../a; ls", "cd in && cd deep && cat ../../b", "cd link && cat a", "ls && cd in && cat a", "true; cd in; ls"] {
            assert_eq!(read(c), Some(Effect::LocalRead), "{c}");
        }
        // Not where one may think, or not certain to have happened.
        for c in ["cd gone; cat a", "cd link && cd .. && cat a", "ls && cd in; cat ../a", "ls || cd in && cat ../a; ls", "ls || cd in; cat a", "ls || cd in && cat ../a", "echo x || cd in && git diff", "cat i*/../../a", "cat link/../../../b", "cat app/.en[[:alpha:]]", "cat app/.en['!'a-z]", "cat 'a '", "cd -", "cd", "cd in deep", "cd i*", "cd ~root && ls", "cd repo && git status"] {
            assert_eq!(read(c), None, "{c}");
        }
        assert_eq!(read("cd app && grep -r K ."), Some(Effect::SensitiveRead));
        assert_eq!(read("cd app && cat .e*"), Some(Effect::SensitiveRead));
        assert_eq!(read("git diff a app/.en?"), Some(Effect::SensitiveRead));
        assert_eq!(read("git diff a app/.env"), Some(Effect::SensitiveRead));
        assert_eq!(read("cat l*/a"), Some(Effect::SensitiveRead), "there is a link the pattern may go through");
        // The owner's own folders are asked about by where the files are, and open when this command may read them.
        let Some(home) = dirs::home_dir() else { return };
        let Ok(theirs) = tempfile::Builder::new().prefix("heron-line-").tempdir_in(&home) else { return };
        let theirs = dunce::canonicalize(theirs.path()).unwrap();
        if classify_path(&theirs, &ws, &ctx.cfg, false) != Effect::OutsideRead {
            return;
        }
        for c in [format!("cat {}/a", theirs.display()), format!("cd {} && ls", theirs.display()), format!("cd {} && cat /etc/hosts", theirs.display())] {
            assert_eq!(read(&c), Some(Effect::OutsideRead), "{c}");
            assert_eq!(line_reads(&c, std::slice::from_ref(&theirs), &ctx), Some(Effect::LocalRead), "{c}");
        }
        assert_eq!(line_reads(&format!("cd {} && cat ../b", theirs.display()), std::slice::from_ref(&theirs), &ctx), Some(Effect::OutsideRead));
    }
}
