#if os(iOS)
import SwiftUI
import WebKit

/// One page: read it, tick it off, fill it in, and tell Heron what to change.
struct PageView: View {
    let model: PhoneModel
    let page: OpenPage
    /// Shows a conversation in place of the pages.
    let read: (String) -> Void
    @State private var words = ""
    @State private var asking = false
    /// What was asked for, so the page can say so.
    @State private var asked: PageNotice?
    @State private var link: ArtifactLink?
    @State private var row: RowSheet.Row?
    @State private var schedules = false

    /// What the list says is newer than what was read with the page.
    private var info: LittlePage? { model.pages.all.first { $0.id == page.id } ?? page.reading?.artifact }

    var body: some View {
        Group {
            if let reading = page.reading {
                if reading.artifact.shape == .page { designed(reading) } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            head
                            drawn(reading)
                        }
                        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            } else if let problem = page.problem {
                ContentUnavailableView("This page can't be read", systemImage: "doc", description: Text(problem))
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(Look.window).foregroundStyle(Look.ink)
        .safeAreaInset(edge: .bottom, spacing: 0) { foot }
        .navigationTitle(info?.title ?? "Page").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { menu } }
        .task { await page.load() }
        .environment(\.openURL, OpenURLAction { url in
            link = ArtifactLink.from(held: url)
            return .handled
        })
        // A link opens a web page and nothing else, and only after the owner saw where it goes.
        .alert("Open this website?", isPresented: Binding { link != nil } set: { if !$0 { link = nil } }, presenting: link) { link in
            Button("Open \(link.host)") { UIApplication.shared.open(link.url) }
            Button("Cancel", role: .cancel) {}
        } message: { link in Text(link.shown.prefix(300)) }
        .sheet(item: $row) { row in RowSheet(page: page, row: row) }
        .confirmationDialog("When should \(model.mainName) look after it?", isPresented: $schedules, titleVisibility: .visible) {
            ForEach(PageWish.Often.allCases) { often in
                Button(often.rawValue) { send(.schedule) { await model.keepUpToDate(page.id, often) } }
            }
        } message: { Text("\(model.mainName) checks your calendar, mail and tasks for anything that belongs on this page, and keeps what you ticked.") }
    }

    // MARK: Around the page

    @ViewBuilder
    private var head: some View {
        if let ticks = page.table?.ticks ?? boxes {
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(ticks.done), total: Double(ticks.of)).tint(Look.ok).accessibilityHidden(true)
                Text(ticks.done == ticks.of ? "All \(ticks.of) done" : "\(ticks.done) of \(ticks.of) done").font(.subheadline).foregroundStyle(ticks.done == ticks.of ? Look.ok : Look.ink2).monospacedDigit()
            }
            .animation(.snappy, value: ticks)
        }
        marks
    }

    /// What the owner should know about where the words come from.
    @ViewBuilder
    private var marks: some View {
        if info?.outside == true {
            Label("Heron read something from outside before writing this", systemImage: "globe").font(.subheadline)
                .foregroundStyle(Look.outside).padding(.horizontal, 12).padding(.vertical, 8).background(Look.outsideSoft, in: .rect(cornerRadius: 12))
        }
        if info?.secret == true { Label("Heron read a password or a key before writing this", systemImage: "key").font(.subheadline).foregroundStyle(Look.ink2) }
    }

    private var boxes: LittlePage.Ticks? {
        guard page.reading?.artifact.shape == .document else { return nil }
        let all = ArtifactBlock.parse(page.content).compactMap { block -> Bool? in if case .item(.check(let on), _, _) = block { on } else { nil } }
        return all.isEmpty ? nil : LittlePage.Ticks(done: all.filter { $0 }.count, of: all.count)
    }

    @ViewBuilder
    private var menu: some View {
        if let info {
            Menu {
                Button { Task { await model.pages.keep(info, !info.pinned) } } label: { info.pinned ? Label("Take it off the lake", systemImage: "sailboat") : Label("Keep it on the lake", systemImage: "sailboat.fill") }
                Button { schedules = true } label: { Label("Keep it up to date", systemImage: "arrow.triangle.2.circlepath") }
                if model.conversations.contains(where: { $0.id == info.sessionId }) { Button { read(info.sessionId) } label: { Label("Read how it was made", systemImage: "bubble.left") } }
            } label: { Image(systemName: "ellipsis.circle") }
            .accessibilityLabel("More for this page")
            .disabled(model.status != .awake)
        }
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: 8) {
            if page.waits { note("Not saved yet. That happens when your computer answers again.", Look.ink2) }
            if page.reading != nil, let problem = page.problem {
                note(problem, Look.danger)
                if !page.edits.isEmpty {
                    HStack(spacing: 20) {
                        Button("Try again") { page.retry() }
                        if page.refused > 0 {
                            Button(page.refused == 1 ? "Leave my change out" : "Leave my \(page.refused) changes out", role: .destructive) { page.leaveOut() }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                }
            }
            if let edit = page.unsure { UnsureEdit(page: page, edit: edit) }
            if let problem = model.pages.problem { note(problem, Look.danger) }
            if let asked { note(model.pageNotice(asked), Look.ink2) }
            WishField(prompt: "Tell \(model.mainName) what to change", label: "Send", words: $words, busy: asking, off: model.status != .awake) {
                send(.change) {
                    let went = await model.changePage(page.id, words)
                    if went { words = "" }
                    return went
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10).background(Look.window)
        // What was asked for is there.
        .onChange(of: info?.version) { asked = nil }
    }

    private func note(_ text: String, _ color: Color) -> some View { Text(text).font(.footnote).foregroundStyle(color).padding(.horizontal, 6) }

    private func send(_ then: PageNotice, _ wish: @escaping () async -> Bool) {
        (asking, asked) = (true, nil)
        Buzz.tap()
        Task {
            if await wish() { asked = then }
            asking = false
        }
    }

    // MARK: What is on it

    @ViewBuilder
    private func drawn(_ reading: PageReading) -> some View {
        switch reading.artifact.shape {
        case .tracker:
            if let table = page.table { TrackerRows(table: table, change: change) { row = $0 } } else { Text("This table can't be read here. Open it at your computer.").foregroundStyle(Look.ink2) }
        case .document: DocumentLines(markdown: page.content, title: reading.artifact.title, change: change)
        case .page, .other: Text(reading.content).textSelection(.enabled)
        }
    }

    private func change(_ edit: PageEdit) {
        Buzz.tap()
        page.change(edit)
        let done = page.table?.ticks ?? boxes
        if let done, done.done == done.of { Buzz.joy() }
    }

    /// A designed page: HTML that runs no code and loads nothing.
    private func designed(_ reading: PageReading) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) { marks }.padding(.horizontal, 14).padding(.vertical, info?.outside == true || info?.secret == true ? 10 : 0)
            LockedPage(html: reading.content) { n in link = reading.links.indices.contains(n) ? ArtifactLink(reading.links[n]) : nil }.id(reading.artifact.version)
        }
    }
}

/// The locked view for a designed page, once its protection is there. Without that nothing is shown.
private struct LockedPage: View {
    let html: String
    let onLink: (Int) -> Void
    private enum Phase { case preparing, ready(WKContentRuleList), unprotected, stopped }
    @State private var phase = Phase.preparing
    @State private var attempt = 0

    var body: some View {
        Group {
            switch phase {
            case .preparing: Color.clear
            // Pages are written for a white sheet, at night too.
            case .ready(let rules): ArtifactWeb(html: html, rules: rules, onLink: onLink, onStopped: { phase = .stopped }).id(attempt).background(Color.white)
            case .unprotected: again("This page can't be shown", "The app could not set up the protection it shows pages under.")
            case .stopped: again("This page stopped", "It may be too heavy to draw.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) { phase = await ArtifactPageRules.load().map(Phase.ready) ?? .unprotected }
    }

    private func again(_ title: String, _ why: String) -> some View {
        ContentUnavailableView { Label(title, systemImage: "doc") } description: { Text(why) } actions: {
            Button("Show it again") {
                phase = .preparing
                attempt += 1
            }
        }
    }
}

// MARK: A change only the owner can place

private struct UnsureEdit: View {
    let page: OpenPage
    let edit: PageEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(why).font(.footnote).foregroundStyle(Look.ink2)
            HStack(spacing: 18) {
                if case .addAgain = edit { Button("Add it again") { page.addAgain() }.frame(minHeight: 44) } else if let table = page.choices, !table.rows.isEmpty {
                    Menu("Choose the line") {
                        ForEach(Array(table.rows.enumerated()), id: \.offset) { i, cells in Button(line(cells, i)) { page.means(i) } }
                    }
                    .frame(minHeight: 44)
                }
                Button("Leave my change out", role: .destructive) { page.leaveOut() }.frame(minHeight: 44)
            }
            .font(.subheadline)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Look.raised, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch edit {
        case .addAgain(let cells): "Is this line there already? \(said(cells))"
        case .change(let key, let cells): "Which line is this for? \(said(key.words)): \(said(cells, names: true))"
        case .remove(let key): "Which line should go? \(said(key.words))"
        case .add, .tick: "This change needs you"
        }
    }

    private var why: String {
        if case .addAgain = edit { return "Your computer didn't confirm it, and the page changed since. Look before you add it again." }
        return "The page changed meanwhile, and the line can't be told apart. Your later changes wait until you choose."
    }

    private func said(_ cells: [String: String], names: Bool = false) -> String {
        let columns = page.choices?.columns ?? []
        return columns.compactMap { column in
            guard let cell = cells[column.name], !cell.isEmpty, names || !column.isState else { return nil }
            let shown = column.type == "check" ? (cell == "true" ? "ticked" : "not ticked") : cell
            return names ? "\(column.name) \(shown)" : shown
        }
        .joined(separator: ", ")
    }

    private func line(_ cells: [String], _ i: Int) -> String {
        let all = zip(page.choices?.columns ?? [], cells).compactMap { column, cell -> String? in
            if column.type == "check" { return cell == "true" ? "\(column.name) ticked" : nil }
            return cell.isEmpty ? nil : cell
        }
        return "\(i + 1). " + all.joined(separator: ", ")
    }
}

// MARK: A tracker

private struct TrackerRows: View {
    let table: PageTable
    let change: (PageEdit) -> Void
    /// Opens a row to fill in, or a new one.
    let fill: (RowSheet.Row) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(table.rows.enumerated()), id: \.offset) { i, cells in row(i, cells) }
            Button { fill(RowSheet.Row(key: nil, columns: table.columns, cells: table.columns.map { $0.type == "check" ? "false" : "" })) } label: {
                Label("Add a line", systemImage: "plus").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 48)
            }
        }
    }

    private func row(_ i: Int, _ cells: [String]) -> some View {
        let done = table.check.map { cells[$0] == "true" } ?? false, name = table.name.map { cells[$0] } ?? "", said = name.isEmpty ? "Line \(i + 1)" : name
        return HStack(alignment: .top, spacing: 2) {
            if let check = table.check {
                Button { change(.set(table.key(i), column: table.columns[check].name, done ? "false" : "true")) } label: { TickMark(on: done) }
                    .buttonStyle(.plain).accessibilityLabel(said).accessibilityValue(done ? "Done" : "Not done").accessibilityHint(done ? "Clears it" : "Ticks it off")
            }
            Button { fill(RowSheet.Row(key: table.key(i), columns: table.columns, cells: cells)) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(said).fontWeight(.medium).strikethrough(done, color: Look.ink2).foregroundStyle(done ? Look.ink2 : Look.ink)
                    let more = details(cells)
                    if !more.isEmpty { Text(more).font(.subheadline).foregroundStyle(Look.ink2) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.leading, table.check == nil ? 14 : 4).padding(.trailing, 14)
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint("Opens this line to change it")
        }
        .padding(.vertical, 6).background(Look.raised, in: .rect(cornerRadius: 16))
    }

    /// The other cells that say something, in the order of the columns.
    private func details(_ cells: [String]) -> String {
        table.columns.indices.compactMap { i in
            guard i != table.name, i != table.check, !cells[i].isEmpty else { return nil }
            let column = table.columns[i]
            switch column.type {
            case "check": return cells[i] == "true" ? column.name : nil
            case "number": return "\(column.name) \(cells[i])"
            case "date": return PageDay.date(cells[i])?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) ?? cells[i]
            default: return cells[i]
            }
        }
        .joined(separator: "  ·  ")
    }
}

/// The box that is ticked off.
private struct TickMark: View {
    let on: Bool

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(on ? Look.ok : Look.ink2)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 48, height: 44).contentShape(.rect)
    }
}

/// Days as the computer writes them, 2026-12-24.
private enum PageDay {
    private static let form: DateFormatter = {
        let form = DateFormatter()
        form.locale = Locale(identifier: "en_US_POSIX")
        form.calendar = Calendar(identifier: .gregorian)
        form.dateFormat = "yyyy-MM-dd"
        return form
    }()
    static func date(_ text: String) -> Date? { form.date(from: text) }
    static func text(_ date: Date) -> String { form.string(from: date) }
}

/// One line of a tracker, to fill in.
struct RowSheet: View {
    struct Row: Identifiable {
        let id = UUID()
        /// Nil for a new line.
        let key: PageTable.Key?
        let columns: [PageTable.Column]
        let cells: [String]
    }

    let page: OpenPage
    let row: Row
    @State private var cells: [String]
    @Environment(\.dismiss) private var dismiss

    init(page: OpenPage, row: Row) {
        (self.page, self.row) = (page, row)
        _cells = State(initialValue: row.cells)
    }

    var body: some View {
        NavigationStack {
            Form {
                ForEach(Array(row.columns.enumerated()), id: \.offset) { i, column in field(column, $cells[i]) }
                if let key = row.key {
                    Section {
                        Button("Delete this line", role: .destructive) {
                            page.change(.remove(key))
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(row.key == nil ? "New line" : "Change this line").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(row.key == nil ? "Add" : "Save", action: save).disabled(cells == row.cells) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func field(_ column: PageTable.Column, _ cell: Binding<String>) -> some View {
        switch column.type {
        case "check": Toggle(column.name, isOn: Binding { cell.wrappedValue == "true" } set: { cell.wrappedValue = $0 ? "true" : "false" })
        case "choice":
            // What stands there stays pickable, also when it is none of the choices.
            let options = column.options ?? [], odd = cell.wrappedValue.isEmpty || options.contains(cell.wrappedValue) ? [] : [cell.wrappedValue]
            Picker(column.name, selection: cell) {
                Text("None").tag("")
                ForEach(odd + options, id: \.self) { Text($0).tag($0) }
            }
        case "date" where cell.wrappedValue.isEmpty: Button("Add \(column.name)") { cell.wrappedValue = PageDay.text(.now) }
        case "date" where PageDay.date(cell.wrappedValue) != nil:
            HStack {
                DatePicker(column.name, selection: Binding { PageDay.date(cell.wrappedValue) ?? .now } set: { cell.wrappedValue = PageDay.text($0) }, displayedComponents: .date)
                Button { cell.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Look.ink2).frame(minWidth: 44, minHeight: 44) }.buttonStyle(.plain).accessibilityLabel("Remove \(column.name)")
            }
        default:
            LabeledContent(column.name) { TextField(column.name, text: cell, axis: .vertical).multilineTextAlignment(.trailing).keyboardType(column.type == "number" ? .numbersAndPunctuation : .default) }
        }
    }

    private func save() {
        let said = zip(row.columns.map(\.name), cells)
        if let key = row.key {
            let new = zip(said, row.cells).filter { $0.1 != $1 }.map(\.0)
            page.change(.change(key, Dictionary(new) { first, _ in first }))
        } else { page.change(.add(Dictionary(said) { first, _ in first })) }
        dismiss()
    }
}

// MARK: A document

private struct DocumentLines: View {
    let markdown: String
    let title: String
    let change: (PageEdit) -> Void

    private struct Line { let block: ArtifactBlock; let edit: PageEdit? }

    /// Each part, and what a tap on its box means.
    private var lines: [Line] {
        var seen: [String: Int] = [:]
        var all = ArtifactBlock.parse(markdown).map { block -> Line in
            guard case .item(.check(let on), _, let text) = block else { return Line(block: block, edit: nil) }
            defer { seen[text, default: 0] += 1 }
            return Line(block: block, edit: .tick(text, nth: seen[text] ?? 0, !on))
        }
        // The title stands above already.
        if case .heading(1, let first)? = all.first?.block, first.caseInsensitiveCompare(title) == .orderedSame { all.removeFirst() }
        return all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in draw(line) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func words(_ text: String, _ font: Font = .body) -> some View { Text(ArtifactLink.words(text)).font(font).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder
    private func draw(_ line: Line) -> some View {
        switch line.block {
        case .heading(let level, let text): words(text, level == 1 ? Look.panelTitle : level == 2 ? .title3.weight(.semibold) : .headline).padding(.top, level < 3 ? 8 : 2).accessibilityAddTraits(.isHeader)
        case .paragraph(let text): words(text).textSelection(.enabled)
        case .quote(let text): words(text).foregroundStyle(Look.ink2).padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(Look.hairline).frame(width: 2) }
        case .code(let text): CodeBox(text: text)
        case .rule: Rectangle().fill(Look.hairline).frame(height: 1)
        case let .item(mark, depth, text): item(mark, text, line.edit).padding(.leading, CGFloat(depth) * 20)
        case let .table(header, rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow { ForEach(Array(header.enumerated()), id: \.offset) { _, cell in words(cell, .subheadline.weight(.semibold)) } }
                    Rectangle().fill(Look.hairline).frame(height: 1)
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow { ForEach(Array(row.enumerated()), id: \.offset) { _, cell in words(cell, .subheadline) } }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func item(_ mark: ArtifactBlock.Mark, _ text: String, _ edit: PageEdit?) -> some View {
        switch mark {
        case .check(let on):
            HStack(alignment: .top, spacing: 2) {
                Button { if let edit { change(edit) } } label: { TickMark(on: on) }
                    .buttonStyle(.plain).accessibilityLabel(String(ArtifactLink.words(text).characters)).accessibilityValue(on ? "Done" : "Not done").accessibilityHint(on ? "Clears it" : "Ticks it off")
                words(text).strikethrough(on, color: Look.ink2).foregroundStyle(on ? Look.ink2 : Look.ink).padding(.top, 11).padding(.trailing, 14).accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3).background(Look.raised, in: .rect(cornerRadius: 16))
        case .bullet: marked("•", text)
        case .number(let n): marked(n, text)
        }
    }

    private func marked(_ sign: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(sign).foregroundStyle(Look.ink2).monospacedDigit()
            words(text)
        }
    }
}
#endif
