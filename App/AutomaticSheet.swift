import Engine
import SwiftUI

/// Culling, correction and framing in one go. Everything is shown before anything changes.
struct AutomaticSheet: View {
    enum Look: Hashable { case none, automatic, own, preset(Preset.ID) }
    struct Steps: Hashable {
        var culls = true
        var look = Look.automatic
        var straightens = true
        var portrait: PortraitCrop?
        var isEmpty: Bool { !culls && look == .none && !straightens && portrait == nil }
    }
    struct Plan {
        var proposals: [Proposal] = []
        var edits: [Edit] = []
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var steps = Steps()
    @State private var plan: Plan?
    @State private var showsOriginals = false
    @State private var showsRejected = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Toggle("Fotos auswählen", isOn: $steps.culls).help("Mit den Einstellungen aus „Auto-Auswahl“. Eigene Entscheidungen bleiben.")
                    Picker("Licht und Farbe", selection: $steps.look) {
                        Text("Nicht ändern").tag(Look.none)
                        Text("Automatisch").tag(Look.automatic)
                        if model.learned.style.isUsable { Text("Eigener Stil").tag(Look.own) }
                        if !model.presets.isEmpty {
                            Divider()
                            ForEach(model.presets) { Text($0.name).tag(Look.preset($0.id)) }
                        }
                    }
                    Toggle("Schiefen Horizont gerade richten", isOn: $steps.straightens)
                    Picker("Auf Personen zuschneiden", selection: $steps.portrait) {
                        Text("Nicht zuschneiden").tag(PortraitCrop?.none)
                        ForEach(PortraitCrop.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                }
                .disabled(model.isBlocked)
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)
            if plan != nil || model.isBlocked { Group {
                if let plan { preview(plan) } else if model.isBlocked, let job = model.job {
                    ProgressView(value: Double(job.done), total: Double(max(job.total, 1))) { Text(job.label) }.frame(width: 320)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                Text("Bereits bearbeitete Fotos bleiben unverändert.").foregroundStyle(.secondary)
                Spacer()
                Button("Abbrechen", role: .cancel) {
                    if model.isBlocked { model.cancelJob() }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if let plan {
                    Button("Änderungen anwenden") { model.apply(plan); dismiss() }.keyboardShortcut(.defaultAction).disabled(plan.proposals.isEmpty && plan.edits.isEmpty)
                } else {
                    Button("Vorschau erstellen") { model.plan(steps) { plan = $0; showsRejected = false } }.keyboardShortcut(.defaultAction).disabled(steps.isEmpty || model.isBlocked)
                }
            }
            .padding(20)
        }
        .frame(width: 760, height: plan != nil || model.isBlocked ? 640 : nil)
        .onChange(of: steps) { plan = nil }
    }

    private func preview(_ plan: Plan) -> some View {
        let rejected = plan.proposals.filter { $0.verdict == .reject }
        return VStack(spacing: 12) {
            HStack {
                if !rejected.isEmpty {
                    Picker("Anzeigen", selection: $showsRejected) {
                        Text("\(plan.edits.count) bearbeitet").tag(false)
                        Text("\(rejected.count) abgelehnt").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                } else { Text("\(plan.edits.count) bearbeitet") }
                Spacer()
                Toggle("Original zeigen", isOn: $showsOriginals).disabled(showsRejected)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 12, alignment: .top)], spacing: 12) {
                    if showsRejected {
                        ForEach(rejected) { proposal in
                            VStack(alignment: .leading, spacing: 4) {
                                Thumbnail(photoID: proposal.photoID, showsAll: true).aspectRatio(1.5, contentMode: .fit)
                                Text(proposal.reason.text).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        ForEach(plan.edits, id: \.photoID) { edit in
                            Thumbnail(photoID: edit.photoID, preview: showsOriginals ? .neutral : edit.adjustments, showsAll: true).aspectRatio(1.5, contentMode: .fit)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }
}

extension AppModel {
    /// Works out all changes without saving any.
    func plan(_ steps: AutomaticSheet.Steps, then show: @escaping @MainActor (AutomaticSheet.Plan) -> Void) {
        let proposals = steps.culls ? proposals(settings: cullSettings) : []
        let verdicts = Dictionary(proposals.map { ($0.photoID, $0.verdict) }, uniquingKeysWith: { first, _ in first })
        func verdict(_ id: String) -> Verdict { verdicts[id] ?? decision(id).verdict }
        let isCulled = data.photos.contains { verdict($0.id) == .keep }
        let ids = data.photos.map(\.id).filter { id in
            let edit = edit(id)
            return edit.adjustments.isNeutral && !edit.finished && (isCulled ? verdict(id) == .keep : verdict(id) != .reject)
        }
        // The parts of a set have to keep the same frame.
        let sets = Set(data.groups.filter { $0.kind == .bracket || $0.kind == .panorama }.flatMap(\.photoIDs))
        let style = learned.style, preset: Preset? = if case .preset(let id) = steps.look { presets.first { $0.id == id } } else { nil }
        let frames = steps.straightens || steps.portrait != nil
        run("Fotos werden vorbereitet", total: ids.count) { engine in
            let report = self.report()
            var edits: [String: Edit] = [:]
            switch steps.look {
            case .none: break
            case .automatic: for edit in try await engine.autoCorrect(ids, mode: self.powerMode, progress: { report($0, ids.count) }) { edits[edit.photoID] = edit }
            case .own: for edit in try await engine.applyStyle(style, to: ids, mode: self.powerMode, progress: { report($0, ids.count) }) { edits[edit.photoID] = edit }
            case .preset:
                guard let preset else { break }
                var look = preset.adjustments
                if let lut = try engine.addLUT(of: preset) { look.lutID = lut; self.refresh() }
                for id in ids { edits[id] = Edit(photoID: id, adjustments: Adjustments.neutral.taking(preset.parts, from: look)) }
            }
            try Task.checkCancellation()
            if frames {
                let start = ids.filter { !sets.contains($0) }.map { edits[$0] ?? Edit(photoID: $0) }
                for edit in try await engine.reframe(start, straightens: steps.straightens, portrait: steps.portrait, mode: self.powerMode, progress: { report($0, start.count) }) { edits[edit.photoID] = edit }
                try Task.checkCancellation()
            }
            show(.init(proposals: proposals, edits: ids.compactMap { edits[$0] }.filter { !$0.adjustments.isNeutral }))
        }
    }

    func apply(_ plan: AutomaticSheet.Plan) {
        save("Auswählen und bearbeiten", decisions: decisions(plan.proposals), edits: plan.edits)
        updateGroups()
    }
}
