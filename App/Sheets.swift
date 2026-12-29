import Engine
import SwiftUI

/// Dry run first: shows what would happen and why before anything changes.
struct AutoCullSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private enum Amount: String { case series, target }
    @State private var profile = GenreProfile.balanced
    @AppStorage("cullAmount") private var amount = Amount.series
    @State private var target = 0
    @State private var settings = CullSettings(profile: .balanced)
    @State private var proposals: [Proposal] = []

    var body: some View {
        let own = amount == .target ? model.kept.count { model.decision($0).byUser } : 0
        let kept = proposals.count { $0.verdict == .keep } + own
        let total = model.data.photos.count
        let rejected = proposals.filter { $0.verdict == .reject }
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Behalten", selection: $amount) {
                        Text("Die besten jeder Serie").tag(Amount.series)
                        Text("Feste Anzahl").tag(Amount.target)
                    }
                    .pickerStyle(.segmented)
                    if amount == .target {
                        LabeledContent("Anzahl") {
                            Slider(value: Binding { Double(target) } set: { target = Int($0) }, in: 1...Double(max(total, 2))).labelsHidden().frame(width: 260)
                            TextField("Anzahl", value: Binding { target } set: { target = min(max($0, 1), max(total, 1)) }, format: .number).labelsHidden().frame(width: 64).multilineTextAlignment(.trailing)
                            Text("von \(total)").foregroundStyle(.secondary).monospacedDigit()
                        }
                        .help("Verteilt die Fotos auf alle Szenen. Was du schon behalten hast, zählt mit. Belichtungsreihen und Panoramen bleiben vollständig.")
                        if kept > target { Label("\(kept) Fotos sind schon fest dabei", systemImage: "exclamationmark.triangle") }
                    }
                    Picker("Art des Shootings", selection: Binding { profile } set: { profile = $0; settings = settings.changed(to: $0) }) { ForEach(GenreProfile.allCases) { Text($0.title).tag($0) } }
                    if amount == .series {
                        Slider(value: $settings.strictness, in: 0...100) { Text("Strenge") } minimumValueLabel: { Text("Mehr behalten") } maximumValueLabel: { Text("Nur die besten") }
                        Stepper("Mindestens \(settings.minimumKept) pro Serie", value: $settings.minimumKept, in: 1...10)
                    }
                    if !model.people.isEmpty {
                        Stepper(settings.minimumPerPerson == 0 ? "Keine Mindestzahl pro Person" : "Mindestens \(settings.minimumPerPerson) pro Person", value: $settings.minimumPerPerson, in: 0...50)
                            .help("Für einzelne Personen lässt sich unter „Personen“ eine eigene Zahl festlegen.")
                    }
                }
                Section {
                    Toggle("Geschlossene Augen abwerten", isOn: $settings.checksEyes)
                    Toggle("Unschärfe abwerten", isOn: $settings.checksSharpness)
                    if amount == .series { Toggle("Doppelte Fotos ablehnen", isOn: $settings.rejectsDuplicates) }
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
                Button("Vorschläge anwenden") { model.save(settings, profile: profile); model.apply(proposals); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(proposals.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 640)
        .onAppear { profile = model.cullProfile; settings = model.cullSettings; target = max(total * 3 / 10, 1); update() }
        .onChange(of: settings) { update() }
        .onChange(of: amount) { update() }
        .onChange(of: target) { update() }
    }

    private func update() { proposals = amount == .target ? model.proposals(target: target, settings: settings) : model.proposals(settings: settings) }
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

struct ProjectDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var info = ProjectInfo()
    @State private var sources: [ProjectEngine.SourceStatus] = []

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Kunde", text: $info.client)
                    TextField("Ort", text: $info.location)
                    TextField("Notizen", text: $info.notes, axis: .vertical).lineLimit(3...8)
                }
                Section("Fotoordner") {
                    ForEach(sources) { status in
                        LabeledContent {
                            Button("Verbinden …") { if model.relink(status.source) { dismiss() } }
                        } label: {
                            Text(status.source.url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(status.source.path)
                            if status.found < status.total {
                                Label("\(status.total - status.found) von \(status.total) Fotos fehlen", systemImage: "exclamationmark.triangle")
                            } else {
                                Text("\(status.total) Fotos")
                            }
                        }
                    }
                }
                Section {
                    LabeledContent("Projektdatei") {
                        Text(info.filePath.map { ($0 as NSString).lastPathComponent } ?? "Nicht gesichert").lineLimit(1).truncationMode(.middle)
                            .help(info.filePath ?? "Mit der Projektdatei lässt sich das Projekt an einem anderen Ort wiederherstellen.")
                        Button("Sichern unter …") {
                            model.save(info)
                            model.saveProjectFile(asNew: true)
                            info = model.data.info
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Details speichern") { model.save(info); dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 520)
        .onAppear { info = model.data.info; sources = model.sourceStatus() }
    }
}

/// Chooses which settings are pasted or saved as a preset.
struct PartsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let savesPreset: Bool
    @State private var name = ""
    @State private var parts = AdjustmentPart.lookParts

    private var offered: [AdjustmentPart] { AdjustmentPart.allCases.filter { !savesPreset || $0 != .masks } }
    private var title: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if savesPreset { TextField("Name", text: $name) }
                Section {
                    ForEach(offered) { part in
                        Toggle(part.title, isOn: Binding { parts.contains(part) } set: { if $0 { parts.insert(part) } else { parts.remove(part) } }).help(part.contents)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(savesPreset ? model.presets.contains { $0.name == title } ? "Vorgabe ersetzen" : "Vorgabe sichern" : "Einstellungen einfügen") {
                    if savesPreset { model.savePreset(named: title, parts) } else { model.pasteLook(parts) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parts.isEmpty || savesPreset && title.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}
