#if os(macOS) || os(iOS)
import HeronText
import SwiftUI

@MainActor
struct VocabularyView: View {
    @Bindable var store: PracticeStore
    @State private var expanded = false
    var body: some View {
        let phrases = PracticeVocabulary(store.vocabulary)
        DisclosureGroup("Names and terms for this scenario", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add short names or phrases separated by commas. Up to 40 hints stay in memory on this device. Recognition requires support for your device language.")
                    .foregroundStyle(.secondary).font(HeronText.callout)
                TextField("Company, product, acronym", text: $store.vocabulary, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...4)
                    .accessibilityLabel("Recognition hints")
                if !store.vocabulary.isEmpty {
                    Text(phrases.terms.isEmpty ? "Keep each hint to 64 characters." : "Using " + phrases.terms.joined(separator: " · "))
                        .font(HeronText.footnote).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Check with microphone", systemImage: "mic") { Task { await store.checkWords() } }
                        .disabled(phrases.terms.isEmpty || store.isLoading)
                    Button(words: "Clear") { store.vocabulary = "" }.disabled(store.vocabulary.isEmpty)
                }
                if let heard = store.trialText {
                    let matches = phrases.matches(heard)
                    Text("Heard “\(heard)”")
                    Text(matches.isEmpty ? "No matching terms heard." : "Recognized " + matches.joined(separator: ", "))
                        .font(HeronText.callout).foregroundStyle(.secondary)
                }
                Text("A check listens for one phrase, up to ten seconds. Nothing is sent to the partner.")
                    .font(HeronText.footnote).foregroundStyle(.secondary)
            }.padding(.vertical, 6)
        }
        .onAppear { expanded = store.trialText != nil }
        .privacySensitive()
    }
}

@MainActor
struct PracticePaceView: View {
    let timing: [Int: RehearsalTiming]
    var body: some View {
        if !timing.isEmpty {
            DisclosureGroup("Speaking pace and pauses") {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Local speech estimates for unchanged answers from this rehearsal. Speaking pace excludes silence.")
                        .font(HeronText.footnote).foregroundStyle(.secondary)
                    ForEach(timing.keys.sorted(), id: \.self) { index in
                        if let stats = timing[index] {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Transcript line \(index + 1)").font(HeronText.headline)
                                Text("\(stats.duration, specifier: "%.1f") s total · \(stats.speaking, specifier: "%.1f") s speaking · \(stats.wordsPerMinute) words/min")
                                    .monospacedDigit().font(HeronText.callout)
                                if stats.overlap { Label("Spoke over the partner", systemImage: "waveform") }
                                ForEach(stats.passages, id: \.index) { part in
                                    DisclosureGroup {
                                        Text(part.words).frame(maxWidth: .infinity, alignment: .leading)
                                            .textSelection(.enabled)
                                    } label: {
                                        if part.pauseBefore > 0 {
                                            Text("At \(part.startedAt, specifier: "%.1f") s after a \(part.pauseBefore, specifier: "%.1f") s pause")
                                        } else { Text("Opening words") }
                                    }.font(HeronText.callout)
                                }
                            }
                        }
                    }
                }.padding(.vertical, 8)
            }
        }
    }
}
#endif
