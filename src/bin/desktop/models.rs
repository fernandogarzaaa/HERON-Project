//! UI-thread chat sync: the ChatView state machine and the window's message list.
//! Everything here runs on the UI thread only, inside a
//! `Weak::upgrade_in_event_loop` closure. Background tasks never call these.
//!
//! `ChatView` (`heron::ui::chat`) is the live Rust state machine. The
//! window's `messages` model is a render of its thread: one `ChatMsg` row
//! per `ThreadItem`. Each row conversion is cheap while a reply streams
//! (plain text) and parses markdown once, when the turn completes. The
//! sync is incremental: a streamed event re-renders only its own turn's
//! row. A full rebuild happens only when the thread itself is replaced
//! (open history, new conversation).
//!
//! The originating turn id is the identity. `start_send` returns a
//! monotonic id; every streamed event is applied with
//! `apply_event_for_turn(id, event)`, so a late `Learned` lands on the
//! turn that learned it even after `Done`, and events from a cleared
//! conversation are ignored instead of landing in the new one.

use super::bridge::{ChatEvent, SessionDetail};
use crate::{ApprovalRow, ChatMsg, MainWindow, ToolStep};
use heron::llm::Message as LlmMessage;
use heron::ui::chat as view;
use slint::{Model, ModelRc, SharedString, StyledText, VecModel};

/// The window's message list. The model is installed from Rust at startup
/// (see `main`), so the downcast in `vec_model` always succeeds.
///
/// Returned by value on purpose: the caller holds the `ModelRc`, and the
/// downcast borrows from that local. The old shape returned a reference
/// borrowed from the temporary `ModelRc`, which the compiler rejected
/// (E0515: cannot return a value referencing a temporary).
pub fn message_model(window: &MainWindow) -> ModelRc<ChatMsg> {
    window.get_messages()
}

/// The message list as its concrete `VecModel`. The caller must hold the
/// `ModelRc` from `message_model` for as long as this reference is used.
fn vec_model(messages: &ModelRc<ChatMsg>) -> &VecModel<ChatMsg> {
    messages
        .as_any()
        .downcast_ref::<VecModel<ChatMsg>>()
        .expect("the messages model is a VecModel")
}

/// The bridge's event carries `Learned` items as JSON values; the view's
/// state machine carries them as strings. A string item stays itself;
/// any other JSON value becomes its JSON text.
fn convert_event(event: ChatEvent) -> view::ChatEvent {
    match event {
        ChatEvent::Session { id } => view::ChatEvent::Session { id },
        ChatEvent::Text { text } => view::ChatEvent::Text { text },
        ChatEvent::ToolStart {
            id,
            name,
            summary,
            risk,
        } => view::ChatEvent::ToolStart {
            id,
            name,
            summary,
            risk,
        },
        ChatEvent::ToolEnd {
            id,
            name,
            ok,
            preview,
        } => view::ChatEvent::ToolEnd {
            id,
            name,
            ok,
            preview,
        },
        ChatEvent::Notice { text } => view::ChatEvent::Notice { text },
        ChatEvent::Usage { prompt, completion } => view::ChatEvent::Usage { prompt, completion },
        ChatEvent::Model { name, why } => view::ChatEvent::Model { name, why },
        ChatEvent::Approval {
            id,
            tool,
            summary,
            risk,
            detail,
            always_rule,
            can_always,
            can_session,
            tainted,
        } => view::ChatEvent::Approval {
            id,
            tool,
            summary,
            risk,
            detail,
            always_rule,
            can_always,
            can_session,
            tainted,
        },
        ChatEvent::Done { text, title } => view::ChatEvent::Done { text, title },
        ChatEvent::Learned { items } => view::ChatEvent::Learned {
            items: items
                .into_iter()
                .map(|v| match v {
                    serde_json::Value::String(s) => s,
                    other => other.to_string(),
                })
                .collect(),
        },
        ChatEvent::Error { message } => view::ChatEvent::Error { message },
        ChatEvent::Cancelled => view::ChatEvent::Cancelled,
    }
}

/// One thread item as the one `ChatMsg` row the view renders for it.
/// A live turn renders plain text; a completed turn renders markdown
/// parsed once. An answered approval card is replaced by its decision
/// note, as the web UI does: the card leaves the row and the note joins
/// the turn's notes.
fn chat_msg_from_item(item: &view::ThreadItem) -> ChatMsg {
    match item {
        view::ThreadItem::User(text) => ChatMsg {
            role: SharedString::from("user"),
            text: SharedString::from(text.as_str()),
            body: StyledText::from_plain_text(text),
            steps: ModelRc::new(VecModel::<ToolStep>::default()),
            approvals: ModelRc::new(VecModel::<ApprovalRow>::default()),
            notes: ModelRc::new(VecModel::<SharedString>::default()),
            failure: SharedString::default(),
            complete: true,
            live: false,
        },
        view::ThreadItem::Note(text) => ChatMsg {
            role: SharedString::from("note"),
            text: SharedString::from(text.as_str()),
            body: StyledText::from_plain_text(text),
            steps: ModelRc::new(VecModel::<ToolStep>::default()),
            approvals: ModelRc::new(VecModel::<ApprovalRow>::default()),
            notes: ModelRc::new(VecModel::<SharedString>::default()),
            failure: SharedString::default(),
            complete: true,
            live: false,
        },
        view::ThreadItem::Turn(turn) => {
            let body = if turn.live {
                StyledText::from_plain_text(&turn.raw_text)
            } else {
                StyledText::from_markdown(&turn.raw_text)
                    .unwrap_or_else(|_| StyledText::from_plain_text(&turn.raw_text))
            };
            let steps: Vec<ToolStep> = turn
                .steps
                .iter()
                .map(|step| ToolStep {
                    id: SharedString::from(step.id.as_str()),
                    name: SharedString::from(step.name.as_str()),
                    label: SharedString::from(step.label.as_str()),
                    summary: SharedString::from(step.summary.as_str()),
                    risk: SharedString::from(step.risk.as_str()),
                    state: SharedString::from(step.status.clone().wire()),
                    preview: SharedString::from(step.preview.as_str()),
                    expanded: step.expanded,
                })
                .collect();
            let mut notes: Vec<SharedString> = turn
                .notes
                .iter()
                .map(|n| SharedString::from(n.as_str()))
                .collect();
            let approvals: Vec<ApprovalRow> = turn
                .approvals
                .iter()
                .filter_map(|card| match &card.decision_note {
                    Some(note) => {
                        notes.push(SharedString::from(note.as_str()));
                        None
                    }
                    None => Some(ApprovalRow {
                        id: SharedString::from(card.id.as_str()),
                        tool: SharedString::from(card.tool.as_str()),
                        title: SharedString::from(card.title.as_str()),
                        warning: SharedString::from(card.warning.as_str()),
                        detail: SharedString::from(card.detail.as_str()),
                        danger: card.danger,
                        can_session: card.can_session,
                        can_always: card.can_always,
                        session_label: SharedString::from(card.session_label.as_str()),
                        always_label: SharedString::from(card.always_label.as_str()),
                        outside: card.outside,
                    }),
                })
                .collect();
            ChatMsg {
                role: SharedString::from("assistant"),
                text: SharedString::from(turn.raw_text.as_str()),
                body,
                steps: ModelRc::new(VecModel::from_slice(&steps)),
                approvals: ModelRc::new(VecModel::from_slice(&approvals)),
                notes: ModelRc::new(VecModel::from_slice(&notes)),
                failure: SharedString::from(turn.failure.as_deref().unwrap_or("")),
                complete: turn.complete,
                live: turn.live,
            }
        }
    }
}

/// The row index of the turn with this id, if the thread still holds it.
/// A cleared thread never holds it: that is how stale events are ignored.
fn turn_index(chat: &view::ChatView, turn_id: u64) -> Option<usize> {
    chat.thread.iter().position(|item| match item {
        view::ThreadItem::Turn(turn) => turn.turn_id == turn_id,
        _ => false,
    })
}

/// One change to a list that is on screen.
#[derive(Debug, PartialEq)]
enum Change<T> {
    Update(usize, T),
    Insert(usize, T),
    Remove(usize),
}

/// The changes that turn `shown` into `rows`. Two rows are the same row only when `id` says so, and
/// a row is never rewritten into a different one: the part of the window built for it, and a press
/// under way on it, would then belong to the other row. A row that is gone is removed, and the ones
/// after it move up as themselves.
fn changes<T: Clone + PartialEq, K: PartialEq>(shown: &[T], rows: &[T], id: impl Fn(&T) -> K) -> Vec<Change<T>> {
    let mut now = shown.to_vec();
    let mut out = Vec::new();
    for (index, row) in rows.iter().enumerate() {
        while index < now.len() && id(&now[index]) != id(row) && now[index + 1..].iter().any(|later| id(later) == id(row)) {
            now.remove(index);
            out.push(Change::Remove(index));
        }
        if index < now.len() && id(&now[index]) == id(row) {
            if now[index] != *row {
                now[index] = row.clone();
                out.push(Change::Update(index, row.clone()));
            }
        } else {
            now.insert(index, row.clone());
            out.push(Change::Insert(index, row.clone()));
        }
    }
    for index in (rows.len()..now.len()).rev() {
        out.push(Change::Remove(index));
    }
    out
}

/// Make `model` hold exactly `rows` without replacing it, by the `changes` between them. False when
/// the model is not a `VecModel`.
fn update_in_place<T: Clone + PartialEq + 'static, K: PartialEq>(model: &ModelRc<T>, rows: &[T], id: impl Fn(&T) -> K) -> bool {
    let Some(shown) = model.as_any().downcast_ref::<VecModel<T>>() else {
        return false;
    };
    let on_screen: Vec<T> = shown.iter().collect();
    for change in changes(&on_screen, rows, id) {
        match change {
            Change::Update(index, row) => shown.set_row_data(index, row),
            Change::Insert(index, row) => shown.insert(index, row),
            Change::Remove(index) => {
                shown.remove(index);
            }
        }
    }
    true
}

/// Re-render one turn's row. A no-op when the turn is gone.
fn sync_turn(window: &MainWindow, chat: &view::ChatView, turn_id: u64) {
    if let Some(index) = turn_index(chat, turn_id) {
        let messages = message_model(window);
        let model = vec_model(&messages);
        if index < model.row_count() {
            let mut row = chat_msg_from_item(&chat.thread[index]);
            // Slint rebuilds every row of a list whose model is replaced. A rebuilt step or approval
            // card starts its fade again, and a card loses a button press that is under way. Keep the
            // row's own models and change them in place, row for row by id, so what is on screen
            // stays what it was and only a new step or card arrives.
            if let Some(shown) = model.row_data(index) {
                let steps: Vec<ToolStep> = row.steps.iter().collect();
                if update_in_place(&shown.steps, &steps, |step| step.id.clone()) {
                    row.steps = shown.steps;
                }
                let approvals: Vec<ApprovalRow> = row.approvals.iter().collect();
                if update_in_place(&shown.approvals, &approvals, |card| card.id.clone()) {
                    row.approvals = shown.approvals;
                }
            }
            model.set_row_data(index, row);
            bump_thread_version(window);
        }
    }
}

/// Rebuild the whole message list from the thread. Used only when the
/// thread itself is replaced: open history, new conversation.
fn sync_thread(window: &MainWindow, chat: &view::ChatView) {
    let rows: Vec<ChatMsg> = chat.thread.iter().map(chat_msg_from_item).collect();
    window.set_messages(ModelRc::new(VecModel::from_slice(&rows)));
    bump_thread_version(window);
}

/// The window properties the ChatView owns: session id, session title,
/// busy. Called after every mutation that can change them.
fn sync_window_state(window: &MainWindow, chat: &view::ChatView) {
    window.set_session_id(SharedString::from(chat.session_id.as_deref().unwrap_or("")));
    window.set_session_title(SharedString::from(chat.title.as_str()));
    window.set_busy(chat.busy);
}

/// The ChatView watches `thread-version` to follow-scroll: row mutations
/// do not fire a model's changed handler, so the counter is the trigger.
fn bump_thread_version(window: &MainWindow) {
    window.set_thread_version(window.get_thread_version() + 1);
}

/// Start a reply turn: the user bubble and the empty live turn. Returns
/// the monotonic turn id the forwarder must capture for every event.
pub fn begin_send(window: &MainWindow, chat: &mut view::ChatView, text: &str) -> u64 {
    let turn_id = chat.start_send(text);
    let messages = message_model(window);
    let model = vec_model(&messages);
    let len = chat.thread.len();
    for item in &chat.thread[len - 2..] {
        model.push(chat_msg_from_item(item));
    }
    sync_window_state(window, chat);
    bump_thread_version(window);
    turn_id
}

/// One streamed chat event, applied on the UI thread to the originating
/// turn. A stale turn (cleared by New conversation) is ignored.
pub fn apply_chat_event(
    window: &MainWindow,
    chat: &mut view::ChatView,
    turn_id: u64,
    event: ChatEvent,
) {
    let event = convert_event(event);
    chat.apply_event_for_turn(turn_id, event);
    sync_turn(window, chat, turn_id);
    sync_window_state(window, chat);
}

/// The stream ended with no terminal event. Closes the live turn with the
/// connection note, as the ChatView specifies.
pub fn stream_closed_early(window: &MainWindow, chat: &mut view::ChatView, turn_id: u64) {
    // A closed stream from a previous conversation must never stop a newer
    // live reply. The forwarder always carries its originating turn id.
    let is_live_origin = chat.thread.iter().any(|item| matches!(item,
        view::ThreadItem::Turn(turn) if turn.turn_id == turn_id && turn.live
    ));
    if !is_live_origin {
        return;
    }
    chat.stream_closed_early();
    sync_turn(window, chat, turn_id);
    sync_window_state(window, chat);
}

/// A request failure before the first event. The failure block carries
/// the server's error text.
pub fn request_failed(window: &MainWindow, chat: &mut view::ChatView, message: &str) {
    let live = chat.thread.iter().rev().find_map(|item| match item {
        view::ThreadItem::Turn(turn) if turn.live => Some(turn.turn_id),
        _ => None,
    });
    chat.request_failed(message);
    if let Some(turn_id) = live {
        sync_turn(window, chat, turn_id);
    }
    sync_window_state(window, chat);
}

/// Replay a stored session into the thread, mirroring the web
/// `renderHistory`: user messages become user rows, assistant messages
/// become turns, tool messages fold into the turn's steps, system-notice
/// user messages are skipped, and an interrupted turn gains its note.
pub fn open_history(window: &MainWindow, chat: &mut view::ChatView, detail: &SessionDetail) {
    let messages: Vec<view::HistoryMessage> = detail
        .messages
        .iter()
        .map(|m: &LlmMessage| view::HistoryMessage {
            role: m.role.clone(),
            content: m.content.clone(),
            tool_calls: m
                .tool_calls
                .iter()
                .map(|c| view::HistoryToolCall {
                    id: c.id.clone(),
                    name: c.function.name.clone(),
                    arguments: c.function.arguments.clone(),
                })
                .collect(),
            tool_call_id: m.tool_call_id.clone(),
        })
        .collect();
    chat.open_history(messages, detail.interrupted);
    chat.session_id = Some(detail.id.clone());
    if !detail.title.is_empty() {
        chat.title = detail.title.clone();
    }
    // open_history leaves busy false: this client is not streaming the
    // session's run, so it does not claim to be. A send into a session
    // whose reply is still running fails with 409 and says so.
    sync_thread(window, chat);
    sync_window_state(window, chat);
}

/// Start a new conversation: clear the thread and the session id. The
/// server creates the next session lazily, on the first message sent.
pub fn start_new(window: &MainWindow, chat: &mut view::ChatView) {
    chat.start_new();
    sync_thread(window, chat);
    sync_window_state(window, chat);
}

/// Append a plain note row: undo outcomes and other Rust-side notes.
pub fn push_note(window: &MainWindow, chat: &mut view::ChatView, text: &str) {
    chat.thread.push(view::ThreadItem::Note(text.to_string()));
    let messages = message_model(window);
    vec_model(&messages).push(chat_msg_from_item(chat.thread.last().unwrap()));
    bump_thread_version(window);
}

/// The words on screen, in order, for the owner's own clipboard.
/// An empty row is left out. A note is not labelled as Heron.
pub fn transcript(messages: &ModelRc<ChatMsg>) -> String {
    let mut out = String::new();
    for row in messages.iter() {
        if row.text.is_empty() {
            continue;
        }
        let who = match row.role.as_str() {
            "user" => "You",
            "note" => "Note",
            _ => "Heron",
        };
        if !out.is_empty() {
            out.push_str("\n\n");
        }
        out.push_str(who);
        out.push('\n');
        out.push_str(row.text.as_str());
        for step in row.steps.iter() {
            if step.label.is_empty() {
                continue;
            }
            out.push_str("\n- ");
            out.push_str(step.label.as_str());
        }
        for note in row.notes.iter() {
            if note.is_empty() {
                continue;
            }
            out.push('\n');
            out.push_str(note.as_str());
        }
        if !row.failure.is_empty() {
            out.push('\n');
            out.push_str(row.failure.as_str());
        }
    }
    out
}

#[cfg(test)]
mod transcript_tests {
    use super::*;

    fn row(role: &str, text: &str, step: Option<&str>) -> ChatMsg {
        let steps = match step {
            Some(label) => VecModel::from(vec![ToolStep {
                id: "s".into(),
                name: "read_file".into(),
                label: label.into(),
                summary: SharedString::default(),
                risk: "low".into(),
                state: "ok".into(),
                preview: SharedString::default(),
                expanded: false,
            }]),
            None => VecModel::default(),
        };
        ChatMsg {
            role: role.into(),
            text: text.into(),
            body: StyledText::from_plain_text(text),
            steps: ModelRc::new(steps),
            approvals: ModelRc::new(VecModel::default()),
            notes: ModelRc::new(VecModel::default()),
            failure: SharedString::default(),
            complete: true,
            live: false,
        }
    }

    #[test]
    fn a_transcript_names_each_speaker_and_skips_an_empty_row() {
        let mut failed = row("assistant", "I stopped", None);
        failed.notes = ModelRc::new(VecModel::from(vec![SharedString::from("Allowed once")]));
        failed.failure = "The folder was missing".into();
        let messages = ModelRc::new(VecModel::from(vec![
            row("user", "Hello", None),
            row("assistant", "Hi", Some("Read the notes")),
            row("note", "Saved", None),
            row("assistant", "", None),
            failed,
        ]));
        assert_eq!(
            transcript(&messages),
            "You\nHello\n\nHeron\nHi\n- Read the notes\n\nNote\nSaved\n\nHeron\nI stopped\nAllowed once\nThe folder was missing"
        );
    }
}

/// Flip a tool result row open or closed. View state only, no server call.
pub fn toggle_step(window: &MainWindow, chat: &mut view::ChatView, id: &str) {
    chat.toggle_step(id);
    let found = chat.thread.iter().find_map(|item| match item {
        view::ThreadItem::Turn(turn) if turn.steps.iter().any(|step| step.id == id) => {
            Some(turn.turn_id)
        }
        _ => None,
    });
    if let Some(turn_id) = found {
        sync_turn(window, chat, turn_id);
    }
}

/// Record an approval answer. The card is replaced by its decision note
/// on the next sync of its turn. A failed approve call passes its error
/// as the note instead.
pub fn answer_approval(
    window: &MainWindow,
    chat: &mut view::ChatView,
    id: &str,
    decision: &str,
    err: Option<&str>,
) {
    let decision = match decision {
        "once" => view::ApprovalDecision::Once,
        "session" => view::ApprovalDecision::Session,
        "always" => view::ApprovalDecision::Always,
        _ => view::ApprovalDecision::Deny,
    };
    chat.answer_approval(id, decision, err);
    let found = chat.thread.iter().find_map(|item| match item {
        view::ThreadItem::Turn(turn) if turn.approvals.iter().any(|card| card.id == id) => {
            Some(turn.turn_id)
        }
        _ => None,
    });
    if let Some(turn_id) = found {
        sync_turn(window, chat, turn_id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use slint::platform::software_renderer::{MinimalSoftwareWindow, PremultipliedRgbaColor, RepaintBufferType};
    use slint::platform::{Platform, WindowAdapter};
    use slint::{ComponentHandle, PhysicalSize, PlatformError};
    use std::cell::Cell;
    use std::rc::Rc;
    use std::time::Duration;

    const WIDTH: u32 = 1100;
    const HEIGHT: u32 = 700;

    thread_local!(static NOW: Cell<Duration> = const { Cell::new(Duration::ZERO) });

    /// A headless window whose clock moves only when the test moves it, so a fade is at a known point.
    struct Clocked(Rc<MinimalSoftwareWindow>);

    impl Platform for Clocked {
        fn create_window_adapter(&self) -> Result<Rc<dyn WindowAdapter>, PlatformError> {
            Ok(self.0.clone())
        }

        fn duration_since_start(&self) -> Duration {
            NOW.with(Cell::get)
        }
    }

    fn wait(ms: u64) {
        NOW.with(|now| now.set(now.get() + Duration::from_millis(ms)));
        slint::platform::update_timers_and_animations();
    }

    fn frame(window: &MinimalSoftwareWindow) -> Vec<PremultipliedRgbaColor> {
        window.request_redraw();
        let mut pixels = vec![PremultipliedRgbaColor::default(); (WIDTH * HEIGHT) as usize];
        window.draw_if_needed(|renderer| {
            renderer.render(&mut pixels, WIDTH as usize);
        });
        pixels
    }

    fn changed(before: &[PremultipliedRgbaColor], after: &[PremultipliedRgbaColor]) -> usize {
        before.iter().zip(after).filter(|(a, b)| (a.red, a.green, a.blue, a.alpha) != (b.red, b.green, b.blue, b.alpha)).count()
    }

    #[test]
    fn steps_on_screen_stay_there_when_a_later_event_changes_nothing() {
        let window = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
        slint::platform::set_platform(Box::new(Clocked(window.clone()))).expect("headless platform installs");
        let ui = MainWindow::new().expect("main window builds");
        ui.show().expect("main window shows");
        window.set_size(PhysicalSize::new(WIDTH, HEIGHT));
        ui.set_reduce_motion(false);
        ui.set_current_view("chat".into());
        ui.set_messages(ModelRc::new(VecModel::<ChatMsg>::default()));

        let mut chat = view::ChatView::new();
        let turn = begin_send(&ui, &mut chat, "Summarise yesterday's notes.");
        for id in ["a", "b"] {
            apply_chat_event(&ui, &mut chat, turn, ChatEvent::ToolStart { id: id.into(), name: "read_file".into(), summary: "notes/yesterday.md".into(), risk: "low".into() });
            apply_chat_event(&ui, &mut chat, turn, ChatEvent::ToolEnd { id: id.into(), name: "read_file".into(), ok: true, preview: "Met Maya about the launch.".into() });
        }
        frame(&window);
        wait(2_000);
        let settled = frame(&window);

        // The steps are drawn at all: without them the frame is a different one.
        let steps = vec_model(&message_model(&ui)).row_data(1).expect("the reply row").steps;
        assert_eq!(steps.row_count(), 2);

        // Token counts arrive mid-turn and show nowhere in the thread. No time passes before the
        // next frame, so a step that started its fade again would be drawn fainter here.
        apply_chat_event(&ui, &mut chat, turn, ChatEvent::Usage { prompt: 120, completion: 8 });
        let after_event = frame(&window);
        assert_eq!(changed(&settled, &after_event), 0, "an event that changes nothing redrew the thread differently");

        // The same holds for an approval card: it fades in once, then stays while events arrive.
        apply_chat_event(
            &ui,
            &mut chat,
            turn,
            ChatEvent::Approval {
                id: "ask".into(),
                tool: "write_file".into(),
                summary: "notes/yesterday.md".into(),
                risk: "medium".into(),
                detail: "notes/yesterday.md".into(),
                always_rule: None,
                can_always: false,
                can_session: true,
                tainted: false,
            },
        );
        frame(&window);
        wait(2_000);
        let with_card = frame(&window);
        assert!(changed(&settled, &with_card) > 0, "the approval card is drawn");
        apply_chat_event(&ui, &mut chat, turn, ChatEvent::Usage { prompt: 140, completion: 9 });
        assert_eq!(changed(&with_card, &frame(&window)), 0, "an event that changes nothing redrew the approval card");

        // A third step joins the two that are there. They keep their rows; only the new one arrives.
        apply_chat_event(&ui, &mut chat, turn, ChatEvent::ToolStart { id: "c".into(), name: "read_file".into(), summary: "notes/plan.md".into(), risk: "low".into() });
        let shown = vec_model(&message_model(&ui)).row_data(1).expect("the reply row").steps;
        assert!(shown == steps, "the reply's steps were replaced, which rebuilds every step row");
        assert_eq!(shown.row_count(), 3);
    }

    #[test]
    fn a_row_that_stays_is_never_rewritten_into_another_row() {
        let same = |row: &(&'static str, u8)| row.0;
        let (a, b, c) = (("a", 1), ("b", 1), ("c", 1));
        // The first approval was answered while a second waits: the second moves up as itself.
        // Writing its data over the first card would hand it a press that began on the first.
        assert_eq!(changes(&[a, b], &[b], same), vec![Change::Remove(0)]);
        assert_eq!(changes(&[a, b, c], &[a, c], same), vec![Change::Remove(1)]);
        assert_eq!(changes(&[a, b, c], &[c], same), vec![Change::Remove(0), Change::Remove(0)]);
        // The same row with new data is updated where it is.
        assert_eq!(changes(&[a, b], &[a, ("b", 2)], same), vec![Change::Update(1, ("b", 2))]);
        // A new row arrives at the end, or where it belongs.
        assert_eq!(changes(&[a], &[a, b], same), vec![Change::Insert(1, b)]);
        assert_eq!(changes(&[b], &[a, b], same), vec![Change::Insert(0, a)]);
        // A different row in the same place replaces it: the old one goes, it is not renamed.
        assert_eq!(changes(&[a], &[b], same), vec![Change::Insert(0, b), Change::Remove(1)]);
        assert_eq!(changes(&[a, b], &[a, b], same), vec![]);
        assert_eq!(changes(&[a, b], &[], same), vec![Change::Remove(1), Change::Remove(0)]);
    }

    #[test]
    fn update_in_place_leaves_the_model_holding_the_new_rows() {
        let same = |n: &i32| *n;
        let model: ModelRc<i32> = ModelRc::new(VecModel::from(vec![1, 2, 3]));
        for rows in [vec![1, 5], vec![1, 5, 8, 9], vec![9, 1], vec![3], vec![]] {
            assert!(update_in_place(&model, &rows, same));
            assert_eq!(model.iter().collect::<Vec<_>>(), rows);
        }
        // A model Rust did not build cannot be changed in place; the caller replaces it instead.
        let mapped: ModelRc<i32> = ModelRc::new(slint::MapModel::new(VecModel::from(vec![1]), |n| n + 1));
        assert!(!update_in_place(&mapped, &[2], same));
    }
}
