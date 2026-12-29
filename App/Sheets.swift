import Engine
import SwiftUI

/// Dry run first: shows what would happen and why before anything changes.
struct AutoCullSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("genreProfile") private var profile = GenreProfile.balanced
    @State private var settings = CullSettings(profile: .balanced)
    @State private var proposals: [Proposal] = []

    var body: some View {
        let kept = proposals.count { $0.verdict == .keep }
        let rejected = proposals.filter { $0.verdict == .reject }
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Art des Shootings", selection: $profile) { ForEach(GenreProfile.allCases) { Text($0.title).tag($0) } }
                    Slider(value: $settings.strictness, in: 0...100) { Text("Strenge") } minimumValueLabel: { Text("Mehr behalten") } maximumValueLabel: { Text("Nur die besten") }
                    Stepper("Mindestens \(settings.minimumKept) pro Serie", value: $settings.minimumKept, in: 1...10)
                }
                Section("Wird abgelehnt") {
                    if rejected.isEmpty { Text("Kein Foto").foregroundStyle(.secondary) }
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .top)], spacing: 12) {
                            ForEach(rejected) { proposal in
                                VStack(alignment: .leading, spacing: 4) {
                                    Thumbnail(photoID: proposal.photoID).aspectRatio(1.5, contentMode: .fit)
                                    Text(proposal.reason.text).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(height: 260)
                }
            }
            .formStyle(.grouped)
            HStack {
                Text("\(kept) behalten, \(rejected.count) ablehnen").monospacedDigit()
                    .help("Eigene Entscheidungen bleiben unverändert.")
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Vorschläge anwenden") { model.apply(proposals); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(proposals.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 640)
        .onAppear { settings = CullSettings(profile: profile); proposals = model.proposals(settings: settings) }
        .onChange(of: profile) { settings = CullSettings(profile: profile) }
        .onChange(of: settings) { proposals = model.proposals(settings: settings) }
    }
}

struct CopyCardSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var card: URL?
    @State private var target: URL?
    @State private var backup: URL?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                folder("Karte", $card)
                folder("Ziel", $target)
                folder("Sicherungskopie", $backup, isOptional: true)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Fotos kopieren") {
                    if let card, let target { model.copyCard(from: card, to: target, backup: backup) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(card == nil || target == nil || target == card || backup == card || (backup != nil && backup == target))
            }
            .padding(20)
        }
        .frame(width: 480)
    }

    private func folder(_ title: String, _ url: Binding<URL?>, isOptional: Bool = false) -> some View {
        LabeledContent(title) {
            Text(url.wrappedValue?.lastPathComponent ?? (isOptional ? "Keine" : "")).lineLimit(1).truncationMode(.middle)
                .help(url.wrappedValue?.path ?? "")
            Button("Ordner wählen …") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                if panel.runModal() == .OK { url.wrappedValue = panel.url }
            }
        }
    }
}
