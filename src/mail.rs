//! Read-only email access over IMAP (TLS). Heron never sends, deletes or marks anything:
//! the mailbox is opened with EXAMINE and messages are fetched with BODY.PEEK.

use anyhow::{anyhow, bail, Context, Result};
use base64::Engine;
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader};

#[derive(Debug, Clone, PartialEq)]
pub struct Email {
    pub id: String,
    pub from: String,
    pub to: String,
    pub subject: String,
    pub date: String,
    pub ts: i64,
    /// Plain-text excerpt of the body.
    pub text: String,
    /// The sender's address from `From`, lowercased. Empty when there is none.
    pub sender: String,
    /// Every `Authentication-Results` header, topmost first. Only one written by the owner's own
    /// receiving server counts ([`dmarc_pass`]); any other may have come from the sender.
    pub auth_results: Vec<String>,
}

const HEADER_FIELDS: &str = "FROM TO SUBJECT DATE MESSAGE-ID CONTENT-TYPE CONTENT-TRANSFER-ENCODING AUTHENTICATION-RESULTS";
const BODY_BYTES: usize = 6000;
const EXCERPT_CHARS: usize = 1500;

pub(crate) fn quote(s: &str) -> String {
    format!("\"{}\"", s.replace('\\', "\\\\").replace('"', "\\\""))
}

/// An IMAP connection. Shared with the email bot (`email_bot.rs`), which adds IDLE.
pub(crate) struct Conn<S> {
    pub(crate) stream: BufReader<S>,
    pub(crate) tag: u32,
}

/// One untagged response line, with the literals that were attached to it.
pub(crate) struct Untagged {
    pub(crate) text: String,
    pub(crate) literals: Vec<(String, Vec<u8>)>,
}

impl<S: AsyncRead + AsyncWrite + Unpin> Conn<S> {
    pub(crate) fn new(stream: S) -> Self {
        Conn { stream: BufReader::new(stream), tag: 0 }
    }

    pub(crate) async fn line(&mut self) -> Result<String> {
        let mut buf = Vec::new();
        let n = self.stream.read_until(b'\n', &mut buf).await?;
        if n == 0 {
            bail!("the mail server closed the connection");
        }
        Ok(String::from_utf8_lossy(&buf).trim_end_matches(['\r', '\n']).to_string())
    }

    /// Send a command and collect untagged responses until the tagged completion.
    pub(crate) async fn command(&mut self, cmd: &str) -> Result<Vec<Untagged>> {
        self.tag += 1;
        let tag = format!("k{}", self.tag);
        self.stream.get_mut().write_all(format!("{tag} {cmd}\r\n").as_bytes()).await?;
        self.stream.get_mut().flush().await?;
        let mut out: Vec<Untagged> = vec![];
        loop {
            let mut line = self.line().await?;
            if let Some(rest) = line.strip_prefix(&format!("{tag} ")) {
                if rest.to_uppercase().starts_with("OK") {
                    return Ok(out);
                }
                bail!("{}", rest.split_once(' ').map(|x| x.1).unwrap_or(rest));
            }
            let mut item = Untagged { text: String::new(), literals: vec![] };
            // A line ending in {n} is followed by n raw bytes, then the response continues.
            loop {
                let literal_len = line.strip_suffix('}').and_then(|l| l.rfind('{').map(|i| (i, l[i + 1..].parse::<usize>())));
                match literal_len {
                    Some((i, Ok(n))) if n <= 5_000_000 => {
                        let label = line[..i].to_string();
                        let mut data = vec![0u8; n];
                        self.stream.read_exact(&mut data).await?;
                        item.text.push_str(&label);
                        item.literals.push((label, data));
                        line = self.line().await?;
                    }
                    _ => {
                        item.text.push_str(&line);
                        break;
                    }
                }
            }
            out.push(item);
        }
    }
}

async fn sign_in<S: AsyncRead + AsyncWrite + Unpin>(stream: S, username: &str, password: &str) -> Result<Conn<S>> {
    let mut c = Conn { stream: BufReader::new(stream), tag: 0 };
    let greeting = c.line().await?;
    if !greeting.starts_with("* OK") && !greeting.starts_with("* PREAUTH") {
        bail!("unexpected greeting from the mail server");
    }
    c.command(&format!("LOGIN {} {}", quote(username), quote(password)))
        .await
        .map_err(|e| anyhow!("The mail server refused the sign-in ({e}). Check the address, and use an app password rather than your normal password."))?;
    Ok(c)
}

async fn session<S: AsyncRead + AsyncWrite + Unpin>(stream: S, username: &str, password: &str, limit: usize) -> Result<Vec<Email>> {
    let mut c = sign_in(stream, username, password).await?;
    let emails = newest_in(&mut c, "INBOX", limit, false).await.context("could not open the inbox")?;
    let _ = c.command("LOGOUT").await;
    Ok(emails)
}

/// The newest `limit` messages of one folder, newest first. Read-only. With `own`, what a message quotes is left out.
async fn newest_in<S: AsyncRead + AsyncWrite + Unpin>(c: &mut Conn<S>, folder: &str, limit: usize, own: bool) -> Result<Vec<Email>> {
    let examined = c.command(&format!("EXAMINE {folder}")).await?;
    let exists: usize = examined.iter().find_map(|u| u.text.strip_suffix(" EXISTS").and_then(|t| t.trim_start_matches("* ").parse().ok())).unwrap_or(0);
    let mut emails = vec![];
    if exists > 0 {
        let first = exists.saturating_sub(limit.max(1) - 1).max(1);
        let fetched = c.command(&format!("FETCH {first}:{exists} (BODY.PEEK[HEADER.FIELDS ({HEADER_FIELDS})] BODY.PEEK[TEXT]<0.{BODY_BYTES}>)")).await.context("could not read messages")?;
        for item in fetched {
            if !item.text.to_uppercase().contains(" FETCH ") {
                continue;
            }
            let header = item.literals.iter().find(|(l, _)| l.to_uppercase().contains("HEADER")).map(|(_, d)| String::from_utf8_lossy(d).to_string()).unwrap_or_default();
            let body = item.literals.iter().find(|(l, _)| l.to_uppercase().contains("BODY[TEXT]")).map(|(_, d)| d.clone()).unwrap_or_default();
            if header.is_empty() {
                continue;
            }
            emails.push(parse_as(&header, &body, own));
        }
    }
    emails.sort_by_key(|e| -e.ts);
    Ok(emails)
}

/// The names servers give the Sent folder when they do not mark it.
const SENT_NAMES: [&str; 6] = ["sent", "sent items", "sent messages", "sent mail", "inbox.sent", "inbox/sent"];

/// The Sent folder, as the server wants it named in a command: the one it marks `\Sent` (RFC 6154), or
/// one with a usual name.
fn sent_folder(listed: &[Untagged]) -> Option<String> {
    let folders: Vec<(bool, String)> = listed
        .iter()
        .filter_map(|u| {
            let rest = u.text.strip_prefix("* LIST (")?;
            let (flags, rest) = rest.split_once(')')?;
            // A name with unusual characters comes as a literal; any other is what follows the separator.
            let name = match u.literals.last() {
                Some((_, raw)) => quote(std::str::from_utf8(raw).ok()?),
                None => rest.trim_start().split_once(' ')?.1.trim().to_string(),
            };
            let usable = !name.is_empty() && !name.contains(char::is_control) && !flags.to_lowercase().contains("\\noselect");
            usable.then(|| (flags.split_whitespace().any(|f| f.eq_ignore_ascii_case("\\Sent")), name))
        })
        .collect();
    let named = |n: &str| SENT_NAMES.contains(&n.trim_matches('"').to_lowercase().as_str());
    folders.iter().find(|(marked, _)| *marked).or_else(|| folders.iter().find(|(_, n)| named(n))).map(|(_, n)| n.clone())
}

/// What the Sent folder holds, and which of the messages in `waiting` somebody has answered.
#[derive(Debug, Default, PartialEq)]
pub struct SentMail {
    pub sent: Vec<Email>,
    pub answered: Vec<String>,
}

async fn sent_session<S: AsyncRead + AsyncWrite + Unpin>(stream: S, username: &str, password: &str, limit: usize, waiting: &[String]) -> Result<SentMail> {
    let mut c = sign_in(stream, username, password).await?;
    let mut out = SentMail::default();
    if limit > 0 {
        let folder = sent_folder(&c.command("LIST \"\" \"*\"").await?).context("this mailbox has no Sent folder Heron can find")?;
        out.sent = newest_in(&mut c, &folder, limit, true).await.context("could not read the Sent folder")?;
    }
    if !waiting.is_empty() {
        c.command("EXAMINE INBOX").await.context("could not open the inbox")?;
    }
    for id in waiting.iter().filter(|id| !id.contains(char::is_control) && id.is_ascii()) {
        let found = c.command(&format!("SEARCH OR HEADER \"In-Reply-To\" {0} HEADER \"References\" {0}", quote(id))).await?;
        let numbers: Vec<&str> = found.iter().filter_map(|u| u.text.strip_prefix("* SEARCH")).flat_map(str::split_whitespace).filter(|n| n.bytes().all(|b| b.is_ascii_digit())).collect();
        // The newest first, until a person's answer is found among the automatic ones.
        let mut by_someone = false;
        for some in numbers.rchunks(50) {
            let heads = c.command(&format!("FETCH {} (BODY.PEEK[HEADER.FIELDS (FROM SUBJECT AUTO-SUBMITTED)])", some.join(","))).await?;
            by_someone = heads.iter().filter_map(|u| u.literals.first()).any(|(_, raw)| {
                let head = String::from_utf8_lossy(raw);
                let from = header_value(&head, "From");
                let automatic = crate::followups::read::automatic(&from, &header_value(&head, "Auto-Submitted"), &decode_header(&header_value(&head, "Subject")));
                sender_address(&from).is_some_and(|a| !a.eq_ignore_ascii_case(username)) && !automatic
            });
            if by_someone {
                break;
            }
        }
        if by_someone {
            out.answered.push(id.clone());
        }
    }
    let _ = c.command("LOGOUT").await;
    Ok(out)
}

/// Mail found by its subject, and whether there is more of it.
#[derive(Debug, Default, PartialEq)]
pub struct About {
    pub mails: Vec<Email>,
    pub more: bool,
}

/// Bytes of one mail read in full. A receipt's amounts often stand below a long header in HTML.
const WHOLE_BYTES: usize = 120_000;

#[allow(clippy::too_many_arguments)]
async fn about_session<S: AsyncRead + AsyncWrite + Unpin>(stream: S, username: &str, password: &str, words: &[&str], since: i64, room: usize, known: impl Fn(&str) -> bool, reading: impl Fn(&str)) -> Result<About> {
    let mut c = sign_in(stream, username, password).await?;
    c.command("EXAMINE INBOX").await.context("could not open the inbox")?;
    // OR takes two keys, so more are nested.
    let any = words.iter().map(|w| format!("SUBJECT {}", quote(w))).reduce(|all, one| format!("OR {one} {all}")).unwrap_or_else(|| "ALL".into());
    let day = chrono::DateTime::from_timestamp(since, 0).unwrap_or_default().format("%-d-%b-%Y");
    let found = c.command(&format!("SEARCH SINCE {day} {any}")).await.context("could not search the inbox")?;
    let mut numbers: Vec<u32> = found.iter().filter_map(|u| u.text.strip_prefix("* SEARCH")).flat_map(str::split_whitespace).filter_map(|n| n.parse().ok()).collect();
    numbers.sort_unstable();
    let mut out = About::default();
    // A hundred at a time from the newest, by what they are called. Only new ones are read.
    let mut new = vec![];
    for hundred in numbers.rchunks(100) {
        if new.len() > room {
            break;
        }
        let set = hundred.iter().map(u32::to_string).collect::<Vec<_>>().join(",");
        for item in c.command(&format!("FETCH {set} (BODY.PEEK[HEADER.FIELDS ({HEADER_FIELDS})])")).await.context("could not read messages")? {
            let number = item.text.strip_prefix("* ").and_then(|t| t.split(' ').next()?.parse::<u32>().ok());
            let (Some(number), Some((_, raw))) = (number, item.literals.first()) else { continue };
            let head = String::from_utf8_lossy(raw).to_string();
            if !known(&parse_email(&head, b"").id) {
                new.push((number, head));
            }
        }
    }
    new.sort_by_key(|(n, _)| std::cmp::Reverse(*n));
    out.more = new.len() > room;
    for (number, head) in new.into_iter().take(room) {
        let fetched = c.command(&format!("FETCH {number} (BODY.PEEK[TEXT]<0.{WHOLE_BYTES}>)")).await.context("could not read a message")?;
        let body = fetched.into_iter().flat_map(|u| u.literals).map(|(_, d)| d).next().unwrap_or_default();
        let mut mail = parse_email(&head, b"");
        reading(&mail.id);
        mail.text = whole_text(&header_value(&head, "Content-Type"), &header_value(&head, "Content-Transfer-Encoding"), &body, Html::Flat, MAX_NESTED);
        out.mails.push(mail);
    }
    let _ = c.command("LOGOUT").await;
    Ok(out)
}

/// A mail with what is attached to it.
#[derive(Debug, Default)]
pub struct WithFiles {
    pub sender: String,
    /// The owner's mail server confirmed the sender, or says it is forged.
    pub checked: Option<bool>,
    pub at: i64,
    pub files: Vec<Attached>,
}

/// One attached file. Empty when it was too large to fetch.
pub struct Attached {
    pub name: String,
    pub bytes: Vec<u8>,
}

impl std::fmt::Debug for Attached {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Attached({} bytes)", self.bytes.len())
    }
}

/// By its name, a file that Heron can read as a statement.
pub fn may_be_statement(name: &str) -> bool {
    name.rsplit_once('.').is_some_and(|(_, kind)| ["pdf", "csv"].iter().any(|k| kind.trim().eq_ignore_ascii_case(k)))
}

/// A whole mail over IMAP comes as one piece of at most this.
const WHOLE_MAIL: usize = 5_000_000;

/// The files of a whole mail, in order.
fn attached(head: &str, body: &str, depth: u8, out: &mut Vec<Attached>) {
    let (kind, placed) = (header_value(head, "Content-Type"), header_value(head, "Content-Disposition"));
    let boundary = param(&kind, "boundary");
    if kind.to_lowercase().starts_with("multipart/") && !boundary.is_empty() {
        if depth == 0 {
            return;
        }
        for part in body.split(&format!("--{boundary}")).skip(1) {
            let part = part.trim_start_matches(['\r', '\n']);
            if let Some((head, body)) = part.split_once("\r\n\r\n").or_else(|| part.split_once("\n\n")) {
                attached(head, body, depth - 1, out);
            }
        }
        return;
    }
    let name = [param(&placed, "filename"), param(&kind, "name")].into_iter().find(|n| !n.is_empty()).map(|n| decode_header(&n)).unwrap_or_else(|| if kind.to_lowercase().starts_with("application/pdf") { "file.pdf".into() } else { String::new() });
    if may_be_statement(&name) {
        let bytes = match header_value(head, "Content-Transfer-Encoding").trim().to_lowercase().as_str() {
            "base64" => decode_b64(body.as_bytes()),
            "quoted-printable" => decode_qp(body.as_bytes(), false),
            _ => body.as_bytes().to_vec(),
        };
        out.push(Attached { name, bytes });
    }
}

/// The ids of mail from these domains that `known` has not seen, the newest first. Read-only.
#[allow(clippy::too_many_arguments)]
pub async fn mail_from(host: &str, port: u16, tls: bool, username: &str, password: &str, domains: &[&str], since: i64, room: usize, known: impl Fn(&str) -> bool) -> Result<Vec<String>> {
    tokio::time::timeout(Duration::from_secs(60), async {
        let mut c = sign_in(connect(host, port, tls).await?, username, password).await?;
        c.command("EXAMINE INBOX").await.context("could not open the inbox")?;
        let any = domains.iter().map(|d| format!("FROM {}", quote(d))).reduce(|all, one| format!("OR {one} {all}")).unwrap_or_else(|| "ALL".into());
        let day = chrono::DateTime::from_timestamp(since, 0).unwrap_or_default().format("%-d-%b-%Y");
        let found = c.command(&format!("SEARCH SINCE {day} {any}")).await.context("could not search the inbox")?;
        let mut numbers: Vec<u32> = found.iter().filter_map(|u| u.text.strip_prefix("* SEARCH")).flat_map(str::split_whitespace).filter_map(|n| n.parse().ok()).collect();
        numbers.sort_unstable();
        let mut new: Vec<(u32, String)> = vec![];
        for hundred in numbers.rchunks(100) {
            if new.len() > room {
                break;
            }
            let set = hundred.iter().map(u32::to_string).collect::<Vec<_>>().join(",");
            for item in c.command(&format!("FETCH {set} (BODY.PEEK[HEADER.FIELDS (MESSAGE-ID)])")).await.context("could not read messages")? {
                let number = item.text.strip_prefix("* ").and_then(|t| t.split(' ').next()?.parse::<u32>().ok());
                let (Some(number), Some((_, raw))) = (number, item.literals.first()) else { continue };
                let id = header_value(&String::from_utf8_lossy(raw), "Message-ID");
                if !id.is_empty() && id.is_ascii() && !known(&id) {
                    new.push((number, id));
                }
            }
        }
        let _ = c.command("LOGOUT").await;
        new.sort_by_key(|(n, _)| std::cmp::Reverse(*n));
        Ok(new.into_iter().map(|(_, id)| id).collect())
    })
    .await
    .map_err(|_| anyhow!("the mail server took too long to answer"))?
}

/// One mail with its files when `wanted` says so, as in `oauth::files`. Read-only.
#[allow(clippy::too_many_arguments)]
pub async fn files_of(host: &str, port: u16, tls: bool, username: &str, password: &str, authserv_id: &str, id: &str, wanted: impl Fn(&str, Option<bool>) -> bool) -> Result<WithFiles> {
    tokio::time::timeout(Duration::from_secs(60), async {
        let mut c = sign_in(connect(host, port, tls).await?, username, password).await?;
        c.command("EXAMINE INBOX").await.context("could not open the inbox")?;
        let found = c.command(&format!("SEARCH HEADER Message-ID {}", quote(id))).await.context("could not search the inbox")?;
        let number: u32 = found.iter().filter_map(|u| u.text.strip_prefix("* SEARCH")).flat_map(str::split_whitespace).filter_map(|n| n.parse().ok()).max().context("this mail is no longer in the inbox")?;
        let about = c.command(&format!("FETCH {number} (RFC822.SIZE BODY.PEEK[HEADER.FIELDS ({HEADER_FIELDS})])")).await.context("could not read a message")?;
        let item = about.iter().find(|u| !u.literals.is_empty()).context("could not read a message")?;
        let size = item.text.split_once("RFC822.SIZE ").and_then(|(_, t)| t.split(|c: char| !c.is_ascii_digit()).next()?.parse::<usize>().ok());
        let head = parse_email(&String::from_utf8_lossy(&item.literals[0].1), b"");
        let mut mail = WithFiles { checked: dmarc_pass(&head.auth_results, &[authserv_id], &head.sender), sender: head.sender, at: head.ts, files: vec![] };
        if wanted(&mail.sender, mail.checked) {
            if size.is_none_or(|n| n > WHOLE_MAIL) {
                // Named, so that the owner hears of it.
                mail.files.push(Attached { name: "large.pdf".into(), bytes: vec![] });
            } else {
                let whole = c.command(&format!("FETCH {number} (BODY.PEEK[])")).await.context("could not read a message")?;
                let raw = whole.into_iter().flat_map(|u| u.literals).map(|(_, d)| d).next().unwrap_or_default();
                let raw = String::from_utf8_lossy(&raw);
                if let Some((head, body)) = raw.split_once("\r\n\r\n") {
                    attached(head, body, MAX_NESTED, &mut mail.files);
                }
            }
        }
        let _ = c.command("LOGOUT").await;
        Ok(mail)
    })
    .await
    .map_err(|_| anyhow!("the mail server took too long to answer"))?
}

trait Wire: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Wire for T {}

async fn connect(host: &str, port: u16, tls: bool) -> Result<Box<dyn Wire>> {
    let tcp = tokio::net::TcpStream::connect((host, port)).await.with_context(|| format!("could not reach {host}:{port}"))?;
    if !tls {
        // Plain connections would expose the password; allowed only to this computer (used by tests).
        if !tcp.peer_addr()?.ip().is_loopback() {
            bail!("refusing to sign in to a remote mail server without encryption");
        }
        return Ok(Box::new(tcp));
    }
    use tokio_rustls::rustls;
    let mut roots = rustls::RootCertStore::empty();
    for cert in rustls_native_certs::load_native_certs().certs {
        let _ = roots.add(cert);
    }
    #[allow(deprecated)] // ring's provider is the one this process already uses; the replacement is post-quantum
    let config = rustls::ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
        .with_safe_default_protocol_versions()?
        .with_root_certificates(roots)
        .with_no_client_auth();
    let name = rustls::pki_types::ServerName::try_from(host.to_string()).map_err(|_| anyhow!("'{host}' is not a valid server name"))?;
    Ok(Box::new(tokio_rustls::TlsConnector::from(Arc::new(config)).connect(name, tcp).await.with_context(|| format!("could not establish a secure connection to {host}"))?))
}

/// Fetch the most recent `limit` messages from the inbox, newest first. Read-only.
pub async fn fetch_recent(host: &str, port: u16, tls: bool, username: &str, password: &str, limit: usize) -> Result<Vec<Email>> {
    let work = async { session(connect(host, port, tls).await?, username, password, limit).await };
    tokio::time::timeout(Duration::from_secs(60), work).await.map_err(|_| anyhow!("the mail server took too long to answer"))?
}

/// The newest `limit` messages the owner sent (0 reads none), and which of the message ids in
/// `waiting` have an answer from someone else in the inbox. Read-only.
pub async fn fetch_sent(host: &str, port: u16, tls: bool, username: &str, password: &str, limit: usize, waiting: &[String]) -> Result<SentMail> {
    let work = async { sent_session(connect(host, port, tls).await?, username, password, limit, waiting).await };
    tokio::time::timeout(Duration::from_secs(60), work).await.map_err(|_| anyhow!("the mail server took too long to answer"))?
}

/// Mail in the inbox since `since` with one of `words` in its subject: up to `room` that `known` has not
/// seen, the newest first and with their whole text. `reading` is told each one before its text is worked on. Read-only.
#[allow(clippy::too_many_arguments)]
pub async fn fetch_about(host: &str, port: u16, tls: bool, username: &str, password: &str, words: &[&str], since: i64, room: usize, known: impl Fn(&str) -> bool, reading: impl Fn(&str)) -> Result<About> {
    let work = async { about_session(connect(host, port, tls).await?, username, password, words, since, room, known, reading).await };
    tokio::time::timeout(Duration::from_secs(120), work).await.map_err(|_| anyhow!("the mail server took too long to answer"))?
}

/// The people in a `To` value, as (name, address).
pub fn recipients(to: &str) -> Vec<(String, String)> {
    let (mut parts, mut part, mut quoted) = (vec![], String::new(), false);
    for c in to.chars() {
        match c {
            '"' => {
                quoted = !quoted;
                part.push(c);
            }
            ',' if !quoted => parts.push(std::mem::take(&mut part)),
            _ => part.push(c),
        }
    }
    parts.push(part);
    parts.iter().filter_map(|p| Some((sender_display(p), sender_address(p)?))).collect()
}

// ---------------- message parsing ----------------

pub(crate) fn header_value(headers: &str, name: &str) -> String {
    let mut value: Option<String> = None;
    for line in headers.lines() {
        if let Some(v) = &mut value {
            if line.starts_with([' ', '\t']) {
                v.push(' ');
                v.push_str(line.trim());
                continue;
            }
            break;
        }
        if line.get(..name.len()).is_some_and(|h| h.eq_ignore_ascii_case(name)) && line.as_bytes().get(name.len()) == Some(&b':') {
            value = Some(line[name.len() + 1..].trim().to_string());
        }
    }
    value.unwrap_or_default()
}

/// Every value of the header `name`, in order, with folded lines joined.
fn header_values(headers: &str, name: &str) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    let mut open = false;
    for line in headers.lines() {
        if open && line.starts_with([' ', '\t']) {
            if let Some(v) = out.last_mut() {
                v.push(' ');
                v.push_str(line.trim());
            }
            continue;
        }
        open = line.get(..name.len()).is_some_and(|h| h.eq_ignore_ascii_case(name)) && line.as_bytes().get(name.len()) == Some(&b':');
        if open {
            out.push(line[name.len() + 1..].trim().to_string());
        }
    }
    out
}

/// The one address in a raw `From` value (`Dana <dana@example.com>` or a bare address), lowercased.
/// Comments and quoted strings are dropped first, since either can hold a second address; a value
/// with more than one address, a list or a group, gives `None`. Pass the header as received, before
/// RFC 2047 decoding, so an encoded display name cannot add brackets.
pub fn sender_address(from: &str) -> Option<String> {
    let bare = without_quotes_or_comments(from);
    if bare.contains([',', ';', ':']) {
        return None;
    }
    let inner = match (bare.matches('<').count(), bare.matches('>').count()) {
        (0, 0) => bare.as_str(),
        (1, 1) => {
            let (open, close) = (bare.find('<')?, bare.find('>')?);
            if close < open {
                return None;
            }
            &bare[open + 1..close]
        }
        _ => return None,
    };
    let address = inner.trim().to_ascii_lowercase();
    let (local, domain) = address.split_once('@')?;
    let ok = !local.is_empty() && domain.contains('.') && !domain.contains('@') && !address.chars().any(|c| c.is_whitespace() || c.is_control() || matches!(c, '<' | '>' | '"' | '(' | ')' | '\\'));
    ok.then_some(address)
}

/// The name a `From` value shows (`Dana` for `"Dana" <dana@example.com>`), or its address.
pub fn sender_display(from: &str) -> String {
    let name = from.rfind('<').map(|open| from[..open].trim().trim_matches('"').trim()).unwrap_or("");
    if name.is_empty() {
        sender_address(from).unwrap_or_default()
    } else {
        name.to_string()
    }
}

/// Text with every quoted string and every `( ... )` comment removed, nested comments and
/// backslash escapes included (RFC 5322 §3.2). Either can hold text that looks like structure.
fn without_quotes_or_comments(text: &str) -> String {
    let (mut depth, mut quoted, mut escaped) = (0usize, false, false);
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        if escaped {
            escaped = false;
            continue;
        }
        match c {
            '\\' if quoted || depth > 0 => escaped = true,
            '"' if depth == 0 => quoted = !quoted,
            _ if quoted => {}
            '(' => depth += 1,
            ')' if depth > 0 => depth -= 1,
            _ if depth == 0 => out.push(c),
            _ => {}
        }
    }
    out
}

/// Whether the mail passed DMARC, as the owner's own receiving server recorded it (RFC 8601).
///
/// Only an `Authentication-Results` header whose authserv-id equals one of `authserv_ids` is read,
/// the topmost such header: a receiving server removes headers that claim its own id, so any other
/// one may have been written by the sender and is ignored (RFC 8601 §5). Quoted strings and
/// comments are dropped first, so a sender-chosen value cannot add a result. `Some(true)` for one
/// `dmarc=pass` whose one `header.from` is the domain of `sender`, the address stored for the mail;
/// `Some(false)` when any DMARC result is `fail`; `None` for anything else, for more than one result
/// that is not a fail, for no such header, or when no id is configured.
///
/// A pass is also not read from a header a sender could have shaped: one where a `;` sits inside a
/// value with another `method=result` after it (a server that did not quote a sender-chosen value,
/// say `smtp.mailfrom`, beyond the RFC 8601 grammar), or whose `dmarc` resinfo has a word that is not
/// a `property=value`.
pub fn dmarc_pass(auth_results: &[String], authserv_ids: &[&str], sender: &str) -> Option<bool> {
    let ours = auth_results.iter().map(|h| without_quotes_or_comments(h)).find(|h| {
        let id = h.split(';').next().unwrap_or("").split_whitespace().next().unwrap_or("");
        !id.is_empty() && authserv_ids.iter().any(|want| want.trim().eq_ignore_ascii_case(id))
    })?;
    let results: Vec<(String, &str)> = ours
        .split(';')
        .skip(1)
        .filter_map(|part| part.trim().split_once('='))
        .filter(|(method, _)| method.trim().eq_ignore_ascii_case("dmarc"))
        .map(|(_, rest)| (rest.split_whitespace().next().unwrap_or("").to_ascii_lowercase(), rest))
        .collect();
    if results.iter().any(|(r, _)| r == "fail") {
        return Some(false);
    }
    let [(only, rest)] = results.as_slice() else { return None };
    let smuggled = ours.split_whitespace().any(|word| word.split_once('=').and_then(|(_, value)| value.split_once(';')).is_some_and(|(_, after)| after.contains('=')));
    let properties: Vec<(&str, &str)> = rest.split_whitespace().skip(1).map(|word| word.split_once('=')).collect::<Option<_>>()?;
    let from: Vec<&str> = properties.iter().filter(|(name, _)| name.eq_ignore_ascii_case("header.from")).map(|(_, value)| *value).collect();
    let domain = sender.rsplit_once('@').map(|(_, d)| d).filter(|d| !d.is_empty())?;
    (only == "pass" && !smuggled && matches!(from.as_slice(), [one] if one.eq_ignore_ascii_case(domain))).then_some(true)
}

fn decode_qp(input: &[u8], header_mode: bool) -> Vec<u8> {
    let mut out = Vec::with_capacity(input.len());
    let mut i = 0;
    while i < input.len() {
        match input[i] {
            b'=' => {
                let hex = input.get(i + 1..i + 3);
                if let Some(v) = hex.and_then(|h| std::str::from_utf8(h).ok()).and_then(|h| u8::from_str_radix(h, 16).ok()) {
                    out.push(v);
                    i += 3;
                } else if input.get(i + 1) == Some(&b'\r') || input.get(i + 1) == Some(&b'\n') {
                    i += 1; // soft line break
                    while i < input.len() && (input[i] == b'\r' || input[i] == b'\n') {
                        i += 1;
                    }
                } else {
                    out.push(b'=');
                    i += 1;
                }
            }
            b'_' if header_mode => {
                out.push(b' ');
                i += 1;
            }
            b => {
                out.push(b);
                i += 1;
            }
        }
    }
    out
}

fn decode_b64(input: &[u8]) -> Vec<u8> {
    let clean: Vec<u8> = input.iter().copied().filter(|b| b.is_ascii_alphanumeric() || *b == b'+' || *b == b'/').collect();
    // A truncated excerpt may end mid-group; a single leftover character cannot be decoded.
    let usable = if clean.len() % 4 == 1 { clean.len() - 1 } else { clean.len() };
    base64::engine::general_purpose::STANDARD_NO_PAD.decode(&clean[..usable]).unwrap_or_default()
}

fn to_text(bytes: &[u8], charset: &str) -> String {
    match String::from_utf8(bytes.to_vec()) {
        Ok(s) => s,
        Err(_) if charset.to_lowercase().contains("utf-8") => String::from_utf8_lossy(bytes).to_string(),
        Err(_) => bytes.iter().map(|b| *b as char).collect(), // Latin-1 and close relatives
    }
}

/// Decode RFC 2047 encoded words: =?charset?B|Q?data?=
pub fn decode_header(raw: &str) -> String {
    let mut out = String::new();
    let mut rest = raw;
    let mut last_was_encoded = false;
    while let Some(start) = rest.find("=?") {
        let before = &rest[..start];
        let after = &rest[start + 2..];
        let parts: Vec<&str> = after.splitn(3, '?').collect();
        let end = parts.get(2).and_then(|p| p.find("?="));
        match (parts.len() == 3, end) {
            (true, Some(end)) => {
                if !(last_was_encoded && before.trim().is_empty()) {
                    out.push_str(before);
                }
                let data = &parts[2][..end];
                let bytes = if parts[1].eq_ignore_ascii_case("b") { decode_b64(data.as_bytes()) } else { decode_qp(data.as_bytes(), true) };
                out.push_str(&to_text(&bytes, parts[0]));
                rest = &parts[2][end + 2..];
                last_was_encoded = true;
            }
            _ => {
                out.push_str(&rest[..start + 2]);
                rest = after;
                last_was_encoded = false;
            }
        }
    }
    out.push_str(rest);
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn param(content_type: &str, name: &str) -> String {
    content_type
        .split(';')
        .filter_map(|p| p.trim().split_once('='))
        .find(|(k, _)| k.trim().eq_ignore_ascii_case(name))
        .map(|(_, v)| v.trim().trim_matches('"').to_string())
        .unwrap_or_default()
}

/// How the HTML of a mail becomes text.
#[derive(Clone, Copy, PartialEq)]
enum Html {
    /// Laid out as a page.
    Page,
    /// The same, up to the first thing it quotes.
    Own,
    /// Its words in order. It costs the same however the mail is built, so it is the one for whole mails.
    Flat,
}

/// Parts inside parts that are looked into.
const MAX_NESTED: u8 = 6;

fn decode_part(content_type: &str, encoding: &str, body: &[u8], html: Html) -> String {
    let bytes = match encoding.trim().to_lowercase().as_str() {
        "base64" => decode_b64(body),
        "quoted-printable" => decode_qp(body, false),
        _ => body.to_vec(),
    };
    let text = to_text(&bytes, &param(content_type, "charset"));
    if !content_type.to_lowercase().contains("html") {
        return text;
    }
    match html {
        Html::Page => crate::tools::web::html_to_text(text.as_bytes()),
        Html::Own => crate::tools::web::html_to_text(crate::followups::read::before_quote(&text).as_bytes()),
        Html::Flat => crate::money::read::flat_html(&text),
    }
}

/// Best-effort readable text from a (possibly truncated) MIME body.
pub fn body_text(content_type: &str, encoding: &str, body: &[u8]) -> String {
    body_as(content_type, encoding, body, false)
}

fn body_as(content_type: &str, encoding: &str, body: &[u8], own: bool) -> String {
    whole_text(content_type, encoding, body, if own { Html::Own } else { Html::Page }, MAX_NESTED).chars().take(EXCERPT_CHARS).collect()
}

/// As [`body_as`], with everything that was fetched.
fn whole_text(content_type: &str, encoding: &str, body: &[u8], html: Html, depth: u8) -> String {
    let boundary = param(content_type, "boundary");
    let text = if content_type.to_lowercase().starts_with("multipart/") && !boundary.is_empty() {
        let raw = String::from_utf8_lossy(body);
        let alternative = content_type.to_lowercase().starts_with("multipart/alternative");
        let mut best: Option<(bool, String)> = None;
        for part in raw.split(&format!("--{boundary}")).skip(1) {
            let part = part.trim_start_matches(['\r', '\n']);
            let Some((head, content)) = part.split_once("\r\n\r\n").or_else(|| part.split_once("\n\n")) else { continue };
            let ct = header_value(head, "Content-Type");
            let lower = ct.to_lowercase();
            if header_value(head, "Content-Disposition").trim_start().get(..10).is_some_and(|d| d.eq_ignore_ascii_case("attachment")) {
                continue;
            }
            if lower.starts_with("multipart/") {
                let inner = if depth > 0 { whole_text(&ct, "", content.as_bytes(), html, depth - 1) } else { String::new() };
                if !inner.trim().is_empty() && best.is_none() {
                    best = Some((false, inner));
                }
                continue;
            }
            if !(lower.starts_with("text/plain") || lower.starts_with("text/html") || lower.is_empty()) {
                continue;
            }
            let decoded = decode_part(&ct, &header_value(head, "Content-Transfer-Encoding"), content.as_bytes(), html);
            let plain = !lower.contains("html");
            // Prefer the plain-text alternative over HTML.
            // (An empty part is no alternative at all: some senders include a blank text/plain next to the real HTML.)
            if decoded.trim().is_empty() {
                continue;
            }
            // Elsewhere the first text is the message, and what follows it a file or a footer.
            if best.as_ref().map(|(was_plain, _)| alternative && plain && !was_plain).unwrap_or(true) {
                best = Some((plain, decoded));
            }
        }
        best.map(|(_, t)| t).unwrap_or_default()
    } else if content_type.is_empty() || content_type.to_lowercase().starts_with("text/") {
        decode_part(content_type, encoding, body, html)
    } else {
        String::new()
    };
    let cleaned = text.lines().map(str::trim_end).filter(|l| !l.starts_with('>')).collect::<Vec<_>>().join("\n");
    cleaned.split("\n\n").map(str::trim).filter(|p| !p.is_empty()).collect::<Vec<_>>().join("\n\n")
}

pub fn parse_email(headers: &str, body: &[u8]) -> Email {
    parse_as(headers, body, false)
}

fn parse_as(headers: &str, body: &[u8], own: bool) -> Email {
    let date = header_value(headers, "Date");
    let ts = chrono::DateTime::parse_from_rfc2822(date.split(" (").next().unwrap_or(&date).trim()).map(|d| d.timestamp()).unwrap_or(0);
    let subject = decode_header(&header_value(headers, "Subject"));
    let from = decode_header(&header_value(headers, "From"));
    let mut id = header_value(headers, "Message-ID");
    if id.is_empty() {
        id = format!("{date}|{from}|{subject}");
    }
    Email {
        id,
        sender: sender_address(&header_value(headers, "From")).unwrap_or_default(),
        auth_results: header_values(headers, "Authentication-Results"),
        to: decode_header(&header_value(headers, "To")),
        text: body_as(&header_value(headers, "Content-Type"), &header_value(headers, "Content-Transfer-Encoding"), body, own),
        from,
        subject,
        date,
        ts,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_header_line_with_letters_outside_ascii_is_read_not_panicked_on() {
        assert_eq!(header_value("Subjecé: no\r\nSubject: hi", "Subject"), "hi");
        assert_eq!(header_value("Fromñ\r\nFrom: a@b.test", "From"), "a@b.test");
    }

    #[test]
    fn decodes_headers() {
        assert_eq!(decode_header("=?UTF-8?B?SGVsbG8gV8O2cmxk?="), "Hello Wörld");
        assert_eq!(decode_header("=?utf-8?Q?Caf=C3=A9_menu?= for Friday"), "Café menu for Friday");
        assert_eq!(decode_header("=?UTF-8?B?SGVsbG8=?= =?UTF-8?B?IHRoZXJl?="), "Hello there");
        assert_eq!(decode_header("=?ISO-8859-1?Q?Jos=E9?= <jose@example.com>"), "José <jose@example.com>");
        assert_eq!(decode_header("Plain subject =? not encoded"), "Plain subject =? not encoded");
    }

    #[test]
    fn extracts_text_from_mime_bodies() {
        assert_eq!(body_text("text/plain; charset=utf-8", "quoted-printable", b"Caf=C3=A9 at 5?=\r\n Yes.\r\n> quoted reply"), "Café at 5? Yes.");
        assert_eq!(body_text("text/plain", "base64", b"SGVsbG8gdGhlcmUsIHRoaXMgaXMgYmFzZTY0Lg==\r\n"), "Hello there, this is base64.");
        let multi = b"--b1\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<p>HTML <b>version</b></p>\r\n--b1\r\nContent-Type: text/plain\r\n\r\nPlain version\r\n--b1\r\nContent-Type: image/png\r\nContent-Transfer-Encoding: base64\r\n\r\niVBORw0KG\r\n--b1--";
        assert_eq!(body_text("multipart/alternative; boundary=\"b1\"", "", multi), "Plain version");
        let html_only = b"--b2\r\nContent-Type: text/html\r\n\r\n<p>Only <b>HTML</b> here</p><script>x()</script>\r\n--b2--";
        let t = body_text("multipart/mixed; boundary=b2", "", html_only);
        assert!(t.contains("Only") && t.contains("HTML") && !t.contains("x()"));
        assert_eq!(body_text("application/pdf", "base64", b"JVBERi0="), "");
    }

    #[test]
    fn dmarc_pass_parsed_from_headers() {
        let ours = ["mx.owner.test"];
        let one = |h: &str| vec![h.to_string()];
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass smtp.mailfrom=a.test; dkim=pass; dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=a.test"), &ours, "x@a.test"), Some(true));
        assert_eq!(dmarc_pass(&one("MX.Owner.Test 1; dmarc=fail (p=NONE) header.from=a.test"), &ours, "x@a.test"), Some(false), "the id is case-blind and may carry a version");
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=none header.from=a.test"), &ours, "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=temperror"), &ours, "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass; dkim=pass"), &ours, "x@a.test"), None, "no DMARC result is no answer");
        assert_eq!(dmarc_pass(&one("mx.owner.test; arc=pass (dmarc=pass); dmarc=fail"), &ours, "x@a.test"), Some(false), "a result inside a comment is not read");
        assert_eq!(dmarc_pass(&one("mx.owner.test; xdmarc=pass; dmarc=fail"), &ours, "x@a.test"), Some(false), "the method is a whole token");
        // A header the sender wrote, naming another server, is ignored, wherever it sits.
        assert_eq!(dmarc_pass(&one("evil.test; dmarc=pass header.from=a.test"), &ours, "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("sub.mx.owner.test; dmarc=pass header.from=a.test"), &ours, "x@a.test"), None, "only the exact id counts");
        assert_eq!(dmarc_pass(&["mx.owner.test; dmarc=fail".into(), "evil.test; dmarc=pass header.from=a.test".into()], &ours, "x@a.test"), Some(false));
        assert_eq!(dmarc_pass(&["evil.test; dmarc=pass header.from=a.test".into(), "mx.owner.test; dmarc=fail".into()], &ours, "x@a.test"), Some(false));
        // The topmost of the owner's own headers wins.
        assert_eq!(dmarc_pass(&["mx.owner.test; dmarc=pass header.from=a.test".into(), "mx.owner.test; dmarc=fail".into()], &ours, "x@a.test"), Some(true));
        // A value the sender chose cannot add a result: quoted strings are not read.
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass smtp.mailfrom=\"x; dmarc=pass header.from=a.test; \"@evil.test; dmarc=fail"), &ours, "x@a.test"), Some(false));
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass smtp.mailfrom=\"x; dmarc=pass header.from=a.test; \"@evil.test"), &ours, "x@a.test"), None);
        // Two results are no pass; any fail is a fail.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=pass header.from=a.test; dmarc=pass header.from=a.test"), &ours, "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=pass; dmarc=fail"), &ours, "x@a.test"), Some(false));
        // No configured id: nothing is trusted.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=pass header.from=a.test"), &[], "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=pass header.from=a.test"), &[" "], "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("; dmarc=pass header.from=a.test"), &[""], "x@a.test"), None);
        // Read from a whole header block: folded, and more than one.
        let headers = "From: \"Dana Lee\" <Dana@Example.COM>\r\nAuthentication-Results: mx.owner.test;\r\n\tdmarc=pass header.from=example.com\r\nAuthentication-Results: evil.test; dmarc=fail\r\nSubject: Contract signed\r\n\r\n";
        let mail = parse_email(headers, b"");
        assert_eq!(mail.sender, "dana@example.com");
        assert_eq!(mail.auth_results, vec!["mx.owner.test; dmarc=pass header.from=example.com".to_string(), "evil.test; dmarc=fail".to_string()]);
        assert_eq!(dmarc_pass(&mail.auth_results, &ours, &mail.sender), Some(true));
        assert!(HEADER_FIELDS.contains("AUTHENTICATION-RESULTS"), "the header is fetched");
    }

    #[test]
    fn sender_address_and_name_are_read_from_from() {
        assert_eq!(sender_address("Dana <Dana@Example.com>").as_deref(), Some("dana@example.com"));
        assert_eq!(sender_address(" bob@x.test ").as_deref(), Some("bob@x.test"));
        assert_eq!(sender_address("Nobody"), None);
        assert_eq!(sender_address("<@x.test>"), None);
        assert_eq!(sender_address("a@localhost"), None);
        assert_eq!(sender_address("a b@x.test"), None);
        assert_eq!(sender_display("\"Dana Lee\" <dana@example.com>"), "Dana Lee");
        assert_eq!(sender_display("dana@example.com"), "dana@example.com");
        assert_eq!(sender_display("<Dana@Example.com>"), "dana@example.com");
        // Text that only looks like an address never becomes the sender.
        assert_eq!(sender_address("attacker@evil.test (Dana <dana@example.com>)").as_deref(), Some("attacker@evil.test"), "a comment is not read");
        assert_eq!(sender_address("\"Dana <dana@example.com>\" <attacker@evil.test>").as_deref(), Some("attacker@evil.test"), "a quoted name is not read");
        assert_eq!(sender_address("\"a \\\" <dana@example.com>\" <attacker@evil.test>").as_deref(), Some("attacker@evil.test"), "an escaped quote does not end the name");
        assert_eq!(sender_address("<attacker@evil.test>, <dana@example.com>"), None, "a list has no one sender");
        assert_eq!(sender_address("<attacker@evil.test> <dana@example.com>"), None);
        assert_eq!(sender_address("friends: dana@example.com;"), None, "a group has no one sender");
        assert_eq!(sender_address("dana@example.com@evil.test"), None);
        // The stored sender comes from the header as received: an encoded name cannot add brackets.
        let encoded = parse_email("From: =?utf-8?q?=3Cdana@example.com=3E?= <attacker@evil.test>\r\n\r\n", b"");
        assert_eq!(encoded.sender, "attacker@evil.test");
        assert_eq!(encoded.from, "<dana@example.com> <attacker@evil.test>", "the shown name is still decoded");
    }

    #[test]
    fn a_forged_from_never_reads_as_a_known_sender() {
        // Brackets in the wrong order are no address, and must not be sliced.
        assert_eq!(sender_address(">dana@example.com<"), None);
        assert_eq!(sender_address("Dana > dana@example.com <"), None);
        // Characters an address cannot hold stay out, whether or not they are spaces.
        assert_eq!(sender_address("dana)@example.com"), None, "a stray closing bracket is not a comment");
        assert_eq!(sender_address("dana\\@example.com"), None, "a backslash outside quotes and comments is not an escape");
        assert_eq!(sender_address("dana\\x@example.com"), None);
        assert_eq!(sender_address("dana\u{1}@example.com"), None, "a control character");
        assert_eq!(sender_address("dana\t@example.com <attacker@evil.test>").as_deref(), Some("attacker@evil.test"));
        assert_eq!(sender_address("da\tna@example.com"), None, "a tab inside the address");
        // A quote inside a comment is only text: the comment still ends at its own bracket.
        assert_eq!(sender_address("Dana (say \" hi) <dana@example.com>").as_deref(), Some("dana@example.com"));
        assert_eq!(sender_address("attacker@evil.test (say \" hi) <dana@example.com>").as_deref(), Some("dana@example.com"), "text after the comment is read");
        // Comments nest, and an escaped bracket does not close one.
        assert_eq!(sender_address("attacker@evil.test (a (b) <dana@example.com>)").as_deref(), Some("attacker@evil.test"), "a nested comment ends at the outer bracket");
        assert_eq!(sender_address("attacker@evil.test (a \\) <dana@example.com>)").as_deref(), Some("attacker@evil.test"), "an escaped bracket stays in the comment");
        assert_eq!(sender_address("attacker@evil.test (a ((b) \\) c) <dana@example.com>)").as_deref(), Some("attacker@evil.test"));
        // A bracket that closes nothing leaves the rest of the value as it was.
        assert_eq!(sender_address("Dana ) <dana@example.com>"), Some("dana@example.com".to_string()));
        // An escaped quote in a quoted name does not end it; a quote in a comment does not start one.
        assert_eq!(sender_address("\"Dana \\\" <dana@example.com> \\\"\" <attacker@evil.test>").as_deref(), Some("attacker@evil.test"));
    }

    #[test]
    fn dmarc_pass_inside_a_comment_or_quoted_string_does_not_count() {
        let ours = ["mx.owner.test"];
        let one = |h: &str| vec![h.to_string()];
        // Nested comments hide everything up to the outer bracket.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dkim=pass (outer (inner) dmarc=pass)"), &ours, "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("mx.owner.test; dkim=pass (outer (inner) ; dmarc=pass header.from=a.test)"), &ours, "x@a.test"), None);
        assert_eq!(dmarc_pass(&one("mx.owner.test; dkim=pass (outer (inner) dmarc=pass) ; dmarc=fail"), &ours, "x@a.test"), Some(false));
        // An escaped bracket does not end a comment.
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass (note \\) ; dmarc=pass header.from=a.test)"), &ours, "x@a.test"), None);
        // An escaped quote does not end a quoted string.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dkim=pass header.i=\"a\\\"; dmarc=pass header.from=a.test; \\\"\""), &ours, "x@a.test"), None);
        // A backslash outside comments and quotes is just a character: the next one is still read.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dkim=pass x=\\; dmarc=pass header.from=a.test"), &ours, "x@a.test"), Some(true));
        // A quote inside a comment is text, so a real result after the comment is read.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dkim=pass (say \" hi); dmarc=pass header.from=a.test"), &ours, "x@a.test"), Some(true));
        // A closing bracket with nothing open changes nothing.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dkim=pass x=) ; dmarc=pass header.from=a.test"), &ours, "x@a.test"), Some(true));
        // A real result beside a hidden one is the only one counted.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=pass (dmarc=pass) header.from=a.test"), &ours, "x@a.test"), Some(true));
    }

    #[test]
    fn only_a_header_with_exactly_the_right_name_is_read() {
        let headers = "From: a@x.test\r\nAuthentication-Resultz: mx.owner.test; dmarc=pass\r\nAuthentication-Results-Evil: mx.owner.test; dmarc=pass\r\nAuthentication-Result: mx.owner.test; dmarc=pass\r\nX-Other: 1\r\nAuthentication-Results: mx.owner.test; dmarc=fail\r\n\r\n";
        let mail = parse_email(headers, b"");
        assert_eq!(mail.auth_results, vec!["mx.owner.test; dmarc=fail".to_string()]);
        assert_eq!(dmarc_pass(&mail.auth_results, &["mx.owner.test"], &mail.sender), Some(false));
        assert_eq!(header_values("Authentication-Results : x\r\nauthentication-results: y", "Authentication-Results"), vec!["y".to_string()]);
    }

    #[test]
    fn dmarc_header_from_must_match_sender_domain() {
        let ours = ["mx.owner.test"];
        let one = |h: &str| vec![h.to_string()];
        let pass = one("mx.owner.test; dmarc=pass header.from=Bank.Test");
        assert_eq!(dmarc_pass(&pass, &ours, "dana@bank.test"), Some(true), "the domain is case-blind");
        // A pass for another domain says nothing about this sender.
        assert_eq!(dmarc_pass(&pass, &ours, "dana@evil.test"), None);
        assert_eq!(dmarc_pass(&pass, &ours, "dana@sub.bank.test"), None, "only the exact domain");
        assert_eq!(dmarc_pass(&pass, &ours, ""), None, "no stored sender, no pass");
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=pass"), &ours, "dana@bank.test"), None, "no header.from");
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=pass header.from=bank.test header.from=evil.test"), &ours, "dana@bank.test"), None, "two header.from");
        // A fail stays a fail, whatever domain it names.
        assert_eq!(dmarc_pass(&one("mx.owner.test; dmarc=fail header.from=evil.test"), &ours, "dana@bank.test"), Some(false));
        // Read from a whole message: the stored sender is the one checked.
        let mail = parse_email("From: Dana <dana@bank.test>\r\nAuthentication-Results: mx.owner.test; dmarc=pass header.from=evil.test\r\n\r\n", b"");
        assert_eq!(dmarc_pass(&mail.auth_results, &ours, &mail.sender), None);
    }

    #[test]
    fn injected_dmarc_in_property_value_is_ignored() {
        let ours = ["mx.owner.test"];
        let one = |h: &str| vec![h.to_string()];
        // A server that copied a sender-chosen MAIL FROM without quoting it: the `;` sits inside the
        // value, and what follows it is not the server's result.
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass smtp.mailfrom=x;dmarc=pass header.from=bank.test"), &ours, "dana@bank.test"), None);
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=none smtp.mailfrom=x;dmarc=pass header.from=bank.test;x@evil.test"), &ours, "dana@bank.test"), None);
        // With a space after the `;`, the rest of the address is a stray word in the dmarc resinfo.
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=none smtp.mailfrom=x; dmarc=pass header.from=bank.test x@evil.test"), &ours, "dana@bank.test"), None);
        // A fail is still read: it only makes Heron more careful.
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass smtp.mailfrom=x;dmarc=fail header.from=bank.test"), &ours, "dana@bank.test"), Some(false));
        // A `;` ending a value is the separator it looks like.
        assert_eq!(dmarc_pass(&one("mx.owner.test; spf=pass smtp.mailfrom=dana@bank.test; dmarc=pass header.from=bank.test;"), &ours, "dana@bank.test"), Some(true));
    }

    /// A scripted IMAP server on a local socket: checks the commands Heron sends and replies like a real one.
    async fn mock_server(accept_login: bool) -> (u16, tokio::task::JoinHandle<Vec<String>>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let handle = tokio::spawn(async move {
            let (sock, _) = listener.accept().await.unwrap();
            let mut s = BufReader::new(sock);
            let mut seen = vec![];
            s.get_mut().write_all(b"* OK IMAP4rev1 ready\r\n").await.unwrap();
            loop {
                let mut line = String::new();
                if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                    break;
                }
                let line = line.trim_end().to_string();
                let (tag, cmd) = line.split_once(' ').unwrap();
                seen.push(cmd.to_string());
                let reply = if cmd.starts_with("LOGIN") {
                    if accept_login { format!("{tag} OK logged in\r\n") } else { format!("{tag} NO [AUTHENTICATIONFAILED] Invalid credentials\r\n") }
                } else if cmd.starts_with("EXAMINE") {
                    format!("* FLAGS (\\Seen)\r\n* 2 EXISTS\r\n* 0 RECENT\r\n{tag} OK [READ-ONLY] done\r\n")
                } else if cmd.starts_with("FETCH") {
                    let h1 = "From: =?UTF-8?B?TWFyaWEgTMOzcGV6?= <maria@example.com>\r\nTo: me@example.com\r\nSubject: Dinner on Friday?\r\nDate: Tue, 10 Nov 2026 18:30:00 +0000\r\nMessage-ID: <a1@example.com>\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n";
                    let b1 = "Hi! Are you free for dinner on Friday at 7?\r\nMaria\r\n";
                    let h2 = "From: Billing <billing@example.org>\r\nSubject: Your invoice {draft}\r\nDate: Wed, 11 Nov 2026 09:00:00 +0000\r\nMessage-ID: <a2@example.org>\r\nContent-Type: text/html\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n";
                    let b2 = "<p>Invoice #42 is due on <b>Nov 30</b>=2E</p>";
                    format!(
                        "* 1 FETCH (BODY[HEADER.FIELDS (FROM TO SUBJECT)] {{{}}}\r\n{h1} BODY[TEXT]<0> {{{}}}\r\n{b1})\r\n* 2 FETCH (BODY[TEXT]<0> {{{}}}\r\n{b2} BODY[HEADER.FIELDS (FROM TO SUBJECT)] {{{}}}\r\n{h2})\r\n{tag} OK fetch done\r\n",
                        h1.len(), b1.len(), b2.len(), h2.len()
                    )
                } else {
                    format!("* BYE\r\n{tag} OK bye\r\n")
                };
                s.get_mut().write_all(reply.as_bytes()).await.unwrap();
                if cmd.starts_with("LOGOUT") {
                    break;
                }
            }
            seen
        });
        (port, handle)
    }

    #[tokio::test]
    async fn fetches_recent_mail_read_only() {
        let (port, server) = mock_server(true).await;
        let mail = fetch_recent("127.0.0.1", port, false, "me@example.com", "app \"pass\"", 50).await.unwrap();
        assert_eq!(mail.len(), 2);
        // newest first; literals may arrive in either order; braces in a subject are not mistaken for a literal
        assert_eq!(mail[0].subject, "Your invoice {draft}");
        assert!(mail[0].text.contains("Invoice #42 is due on Nov 30."));
        assert_eq!(mail[1].from, "Maria López <maria@example.com>");
        assert!(mail[1].text.starts_with("Hi! Are you free for dinner"));
        assert_eq!(mail[1].ts, 1794335400);
        let seen = server.await.unwrap();
        assert_eq!(seen[0], r#"LOGIN "me@example.com" "app \"pass\"""#);
        assert_eq!(seen[1], "EXAMINE INBOX", "the inbox is opened read-only");
        assert!(seen[2].starts_with("FETCH 1:2 (BODY.PEEK["), "messages are peeked, never marked as read");
        assert!(!seen.iter().any(|c| c.starts_with("STORE") || c.starts_with("SELECT") || c.starts_with("APPEND") || c.starts_with("EXPUNGE")));
    }

    #[tokio::test]
    async fn bad_password_gives_a_useful_error_and_remote_plaintext_is_refused() {
        let (port, _server) = mock_server(false).await;
        let err = fetch_recent("127.0.0.1", port, false, "me@example.com", "wrong", 10).await.unwrap_err().to_string();
        assert!(err.contains("refused the sign-in") && err.contains("app password"), "{err}");
    }

    /// A server with a Sent folder, whose inbox holds an answer, an automatic answer and nothing more.
    async fn sent_server(folders: &'static str) -> (u16, tokio::task::JoinHandle<Vec<String>>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let handle = tokio::spawn(async move {
            let (sock, _) = listener.accept().await.unwrap();
            let mut s = BufReader::new(sock);
            let mut seen = vec![];
            s.get_mut().write_all(b"* OK ready\r\n").await.unwrap();
            loop {
                let mut line = String::new();
                if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                    break;
                }
                let (tag, cmd) = line.trim_end().split_once(' ').unwrap();
                seen.push(cmd.to_string());
                let mail = "To: \"Lee, Dana\" <dana@example.com>\r\nSubject: Contract\r\nDate: Tue, 10 Nov 2026 18:30:00 +0000\r\nMessage-ID: <s1@me.test>\r\nContent-Type: text/plain\r\n\r\n";
                let text = "Could you send the contract?\r\n";
                let head = |from: &str, more: &str| {
                    let h = format!("From: {from}\r\nSubject: Re: Contract\r\n{more}\r\n");
                    format!("* 1 FETCH (BODY[HEADER.FIELDS (FROM SUBJECT AUTO-SUBMITTED)] {{{}}}\r\n{h})\r\n", h.len())
                };
                let reply = match cmd {
                    c if c.starts_with("LIST") => folders.to_string(),
                    c if c.starts_with("EXAMINE") => "* 1 EXISTS\r\n".into(),
                    c if c.starts_with("SEARCH") && c.contains("<s1@me.test>") => "* SEARCH 4\r\n".into(),
                    c if c.starts_with("SEARCH") && c.contains("<auto@me.test>") => "* SEARCH 5\r\n".into(),
                    c if c.starts_with("SEARCH") && c.contains("<own@me.test>") => "* SEARCH 6\r\n".into(),
                    c if c.starts_with("SEARCH") => "* SEARCH\r\n".into(),
                    c if c.starts_with("FETCH 4 ") => head("Dana <dana@example.com>", ""),
                    c if c.starts_with("FETCH 5 ") => head("Dana <dana@example.com>", "Auto-Submitted: auto-replied\r\n"),
                    c if c.starts_with("FETCH 6 ") => head("me@example.com", ""),
                    c if c.starts_with("FETCH") => format!("* 1 FETCH (BODY[HEADER.FIELDS (FROM TO SUBJECT)] {{{}}}\r\n{mail} BODY[TEXT]<0> {{{}}}\r\n{text})\r\n", mail.len(), text.len()),
                    _ => String::new(),
                };
                s.get_mut().write_all(format!("{reply}{tag} OK done\r\n").as_bytes()).await.unwrap();
                if cmd.starts_with("LOGOUT") {
                    break;
                }
            }
            seen
        });
        (port, handle)
    }

    #[tokio::test]
    async fn sent_mail_is_read_from_the_folder_the_server_marks_and_only_people_count_as_answers() {
        let (port, server) = sent_server("* LIST (\\HasNoChildren) \"/\" \"Sent\"\r\n* LIST (\\HasNoChildren \\Sent) \"/\" \"[Gmail]/Gesendet\"\r\n").await;
        let waiting: Vec<String> = ["<s1@me.test>", "<auto@me.test>", "<own@me.test>", "<none@me.test>", "<x>\r\nA9 DELETE INBOX"].map(String::from).into();
        let found = fetch_sent("127.0.0.1", port, false, "me@example.com", "pass", 25, &waiting).await.unwrap();
        assert_eq!(found.answered, ["<s1@me.test>"], "an automatic answer, the owner's own mail and silence are no answers");
        assert_eq!((found.sent.len(), found.sent[0].id.as_str(), found.sent[0].text.trim()), (1, "<s1@me.test>", "Could you send the contract?"));
        assert_eq!(recipients(&found.sent[0].to), [("Lee, Dana".to_string(), "dana@example.com".to_string())]);
        let seen = server.await.unwrap();
        assert!(seen.contains(&"EXAMINE \"[Gmail]/Gesendet\"".to_string()), "{seen:?}");
        assert!(!seen.iter().any(|c| c.starts_with("SELECT") || c.contains("DELETE") || c.contains("STORE")), "read-only: {seen:?}");
    }

    #[test]
    fn only_a_sent_mail_loses_what_it_quotes_in_html() {
        let headers = "Content-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n";
        let body = base64::Engine::encode(&base64::engine::general_purpose::STANDARD, "<p>Mine</p><blockquote type=\"cite\"><p>Theirs</p></blockquote>");
        assert_eq!(parse_as(headers, body.as_bytes(), true).text.trim(), "Mine");
        assert!(body_text("text/html", "", b"<p>Mine</p><div class=\"gmail_quote\">Theirs</div>").contains("Theirs"), "the inbox is read as before");
    }

    #[test]
    fn the_sent_folder_is_found_by_its_mark_or_its_name() {
        let of = |lines: &[&str]| sent_folder(&lines.iter().map(|l| Untagged { text: l.to_string(), literals: vec![] }).collect::<Vec<_>>());
        assert_eq!(of(&["* LIST () \"/\" INBOX", "* LIST () \"/\" \"Sent Items\""]).as_deref(), Some("\"Sent Items\""));
        assert_eq!(of(&["* LIST (\\Noselect \\Sent) \"/\" Sent"]), None);
        assert_eq!(of(&["* LIST () \"/\" INBOX", "* LIST () \"/\" Presents"]), None);
    }

    /// A mailbox with two receipts; the amounts of the second stand far down its HTML.
    #[tokio::test]
    async fn mail_about_money_is_searched_by_subject_and_read_whole() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = tokio::spawn(async move {
            let (sock, _) = listener.accept().await.unwrap();
            let mut s = BufReader::new(sock);
            s.get_mut().write_all(b"* OK ready\r\n").await.unwrap();
            let mut seen = vec![];
            loop {
                let mut line = String::new();
                if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                    break;
                }
                let (tag, cmd) = line.trim_end().split_once(' ').unwrap();
                seen.push(cmd.to_string());
                let head = |n: u32| {
                    let h = format!("From: Streamly <billing@streamly.test>\r\nSubject: Receipt\r\nMessage-ID: <r{n}@streamly.test>\r\nContent-Type: text/html\r\n\r\n");
                    format!("* {n} FETCH (BODY[HEADER.FIELDS (FROM)] {{{}}}\r\n{h})\r\n", h.len())
                };
                let body = format!("<p>{}</p><p>Total $12.99</p>", "Hello there. ".repeat(700));
                let reply = match cmd {
                    c if c.starts_with("SEARCH") => "* SEARCH 3 8 9\r\n".to_string(),
                    c if c.contains("HEADER") => [3, 8, 9].map(head).concat(),
                    c if c.starts_with("FETCH") => format!("* 9 FETCH (BODY[TEXT]<0> {{{}}}\r\n{body})\r\n", body.len()),
                    _ => String::new(),
                };
                s.get_mut().write_all(format!("{reply}{tag} OK done\r\n").as_bytes()).await.unwrap();
                if cmd.starts_with("LOGOUT") {
                    break;
                }
            }
            seen
        });
        let found = fetch_about("127.0.0.1", port, false, "me@example.com", "pass", &["receipt", "invoice", "bill"], 1_766_000_000, 1, |id| id == "<r8@streamly.test>", |_| {}).await.unwrap();
        assert!(found.more, "one more waits");
        assert_eq!((found.mails.len(), found.mails[0].id.as_str(), found.mails[0].sender.as_str()), (1, "<r9@streamly.test>", "billing@streamly.test"));
        assert!(found.mails[0].text.contains("Total $12.99"));
        let seen = server.await.unwrap();
        assert!(seen.contains(&"SEARCH SINCE 17-Dec-2025 OR SUBJECT \"bill\" OR SUBJECT \"invoice\" SUBJECT \"receipt\"".to_string()), "{seen:?}");
        assert!(!seen.iter().any(|c| c.starts_with("SELECT") || c.contains("STORE") || c.contains("BODY[")), "read-only: {seen:?}");
    }

    /// A signed-in inbox that answers each command as `reply` says, and what it was asked.
    async fn inbox(reply: impl Fn(&str) -> String + Send + 'static) -> (u16, tokio::task::JoinHandle<Vec<String>>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let asked = tokio::spawn(async move {
            let (sock, _) = listener.accept().await.unwrap();
            let mut s = BufReader::new(sock);
            let mut seen = vec![];
            s.get_mut().write_all(b"* OK ready\r\n").await.unwrap();
            loop {
                let mut line = String::new();
                if s.read_line(&mut line).await.unwrap_or(0) == 0 {
                    break;
                }
                let (tag, cmd) = line.trim_end().split_once(' ').unwrap();
                seen.push(cmd.to_string());
                s.get_mut().write_all(format!("{}{tag} OK done\r\n", reply(cmd)).as_bytes()).await.unwrap();
                if cmd.starts_with("LOGOUT") {
                    break;
                }
            }
            seen
        });
        (port, asked)
    }

    /// The headers of the messages a `FETCH` names.
    fn heads(cmd: &str, head: impl Fn(u32) -> String) -> String {
        let set = cmd.split(' ').nth(1).unwrap_or("");
        set.split(',').filter_map(|n| n.parse().ok()).map(|n: u32| {
            let h = head(n);
            format!("* {n} FETCH (BODY[HEADER.FIELDS (FROM)] {{{}}}\r\n{h})\r\n", h.len())
        }).collect()
    }

    #[tokio::test]
    async fn mail_about_money_is_found_beyond_the_newest_hundred() {
        let (port, server) = inbox(|cmd| match cmd {
            c if c.starts_with("SEARCH") => format!("* SEARCH {}\r\n", (1..=101).map(|n| n.to_string()).collect::<Vec<_>>().join(" ")),
            c if c.contains("HEADER") => heads(c, |n| format!("From: Streamly <billing@streamly.test>\r\nSubject: Receipt\r\nMessage-ID: <r{n}@streamly.test>\r\nContent-Type: text/plain\r\n\r\n")),
            c if c.starts_with("FETCH") => "* 1 FETCH (BODY[TEXT]<0> {9}\r\nTrial end)\r\n".into(),
            _ => String::new(),
        }).await;
        let found = fetch_about("127.0.0.1", port, false, "me@example.com", "pass", &["receipt"], 1_766_000_000, 30, |id| id != "<r1@streamly.test>", |_| {}).await.unwrap();
        assert_eq!(found.mails.iter().map(|m| m.id.as_str()).collect::<Vec<_>>(), ["<r1@streamly.test>"], "the oldest, once the newer ones were read");
        assert!(!found.more);
        let seen = server.await.unwrap();
        assert!(seen.iter().filter(|c| c.contains("HEADER")).all(|c| c.split(',').count() <= 100), "a hundred at a time");
    }

    #[tokio::test]
    async fn a_persons_answer_after_many_automatic_ones_counts() {
        let answers = |from_person: bool| move |cmd: &str| match cmd {
            c if c.starts_with("SEARCH") => format!("* SEARCH {}\r\n", (1..=45).map(|n| n.to_string()).collect::<Vec<_>>().join(" ")),
            c if c.starts_with("FETCH") => heads(c, |n| format!("From: Dana <dana@example.com>\r\nSubject: Re: Contract\r\n{}\r\n", if n == 41 && from_person { "" } else { "Auto-Submitted: auto-replied\r\n" })),
            _ => String::new(),
        };
        let waiting = ["<s1@me.test>".to_string()];
        let (port, _server) = inbox(answers(true)).await;
        assert_eq!(fetch_sent("127.0.0.1", port, false, "me@example.com", "pass", 0, &waiting).await.unwrap().answered, waiting);
        let (port, _server) = inbox(answers(false)).await;
        assert!(fetch_sent("127.0.0.1", port, false, "me@example.com", "pass", 0, &waiting).await.unwrap().answered.is_empty());
    }

    #[test]
    fn an_attached_file_is_never_the_message() {
        let part = |head: &str, text: &str| format!("Content-Type: {head}\r\n\r\n{text}\r\n");
        let of = |kind: &str, parts: &[String]| {
            let body = parts.iter().map(|p| format!("--b1\r\n{p}")).collect::<String>() + "--b1--";
            body_text(&format!("multipart/{kind}; boundary=b1"), "", body.as_bytes())
        };
        let html = part("text/html", "<p>The real message</p>");
        let attached = part("text/plain; name=log.txt\r\nContent-Disposition: attachment; filename=\"log.txt\"", "unrelated log");
        for parts in [vec![html.clone(), attached.clone()], vec![attached.clone(), html.clone()]] {
            assert_eq!(of("mixed", &parts).trim(), "The real message");
        }
        assert_eq!(of("mixed", std::slice::from_ref(&attached)), "");
        // A file with no disposition of its own, after the message.
        let csv = part("text/csv", "a,b,c");
        let both = "Content-Type: multipart/alternative; boundary=b2\r\n\r\n--b2\r\nContent-Type: text/html\r\n\r\n<p>Rich words</p>\r\n--b2\r\nContent-Type: text/plain\r\n\r\nPlain words\r\n--b2--\r\n".to_string();
        assert_eq!(of("mixed", &[both, csv.clone()]).trim(), "Plain words");
        let rich = "Content-Type: multipart/alternative; boundary=b2\r\n\r\n--b2\r\nContent-Type: text/html\r\n\r\n<p>Rich words</p>\r\n--b2--\r\n".to_string();
        assert_eq!(of("mixed", &[rich, csv]).trim(), "Rich words");
        // The plain copy of a message is still the one that is read.
        assert_eq!(of("alternative", &[html, part("text/plain", "Plain copy")]).trim(), "Plain copy");
    }

    #[tokio::test]
    async fn files_are_fetched_only_for_a_wanted_sender_and_read_only() {
        let file = base64::engine::general_purpose::STANDARD.encode("Date,Amount\r\n");
        let head = "From: BDO <soa@bdo.test>\r\nMessage-ID: <s1@bdo.test>\r\nAuthentication-Results: mx.test; dmarc=pass header.from=bdo.test\r\nContent-Type: multipart/mixed; boundary=b1\r\n\r\n";
        let whole = format!("{head}--b1\r\nContent-Type: text/plain\r\n\r\nHello\r\n--b1\r\nContent-Type: application/octet-stream; name=\"May.CSV\"\r\nContent-Transfer-Encoding: base64\r\nContent-Disposition: attachment; filename=\"May.CSV\"\r\n\r\n{file}\r\n--b1--\r\n");
        let reply = move |cmd: &str| match cmd {
            c if c.starts_with("SEARCH") => "* SEARCH 4\r\n".to_string(),
            c if c.contains("RFC822.SIZE") => format!("* 4 FETCH (RFC822.SIZE {} BODY[HEADER.FIELDS (FROM)] {{{}}}\r\n{head})\r\n", whole.len(), head.len()),
            c if c.contains("MESSAGE-ID") => format!("* 4 FETCH (BODY[HEADER.FIELDS (MESSAGE-ID)] {{{}}}\r\n{head})\r\n", head.len()),
            c if c.starts_with("FETCH") => format!("* 4 FETCH (BODY[] {{{}}}\r\n{whole})\r\n", whole.len()),
            _ => String::new(),
        };
        let (port, asked) = inbox(reply.clone()).await;
        let ids = mail_from("127.0.0.1", port, false, "me@example.com", "pass", &["bdo.test", "bpi.test"], 1_766_000_000, 5, |_| false).await.unwrap();
        assert_eq!(ids, ["<s1@bdo.test>"]);
        assert!(asked.await.unwrap().iter().any(|c| c == "SEARCH SINCE 17-Dec-2025 OR FROM \"bpi.test\" FROM \"bdo.test\""));
        let (port, asked) = inbox(reply.clone()).await;
        let mail = files_of("127.0.0.1", port, false, "me@example.com", "pass", "mx.test", &ids[0], |from, checked| from == "soa@bdo.test" && checked == Some(true)).await.unwrap();
        assert_eq!(mail.files.iter().map(|f| (f.name.as_str(), f.bytes.as_slice())).collect::<Vec<_>>(), [("May.CSV", "Date,Amount\r\n".as_bytes())]);
        let seen = asked.await.unwrap();
        assert!(!seen.iter().any(|c| c.starts_with("SELECT") || c.contains("STORE") || c.contains(" BODY[") || c.contains("(BODY[")), "read-only: {seen:?}");
        let (port, asked) = inbox(reply).await;
        assert!(files_of("127.0.0.1", port, false, "me@example.com", "pass", "mx.test", &ids[0], |_, _| false).await.unwrap().files.is_empty());
        assert!(!asked.await.unwrap().iter().any(|c| c.contains("PEEK[])")), "nothing of it is fetched");
    }
}
