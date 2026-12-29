import Engine
import SwiftUI

struct ProjectView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showInspector") private var showInspector = true
    @FocusState private var isSearching: Bool

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Group {
                if model.mode == .people { PeopleSidebar() } else {
                    GroupSidebar()
                        .searchable(text: $model.search, tokens: $model.searchTokens, placement: .sidebar, prompt: "Auto, Bühne, Text im Bild") { Text($0.name) }
                        .searchSuggestions { ForEach(model.personSuggestions) { Text($0.name).searchCompletion($0) } }
                        .searchFocused($isSearching)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
            .onChange(of: isSearching) { _, value in model.isSearching = value }
        } detail: {
            Group {
                if model.data.photos.isEmpty && !model.isWorking {
                    ContentUnavailableView {
                        Label("Noch keine Fotos", systemImage: "photo.on.rectangle.angled")
                    } actions: {
                        Button("Fotos hinzufügen …") { model.chooseFolders() }.buttonStyle(.borderedProminent)
                        Button("Von Karte kopieren …") { model.sheet = .copyCard }
                        Button("Kamera verbinden …") { model.sheet = .camera }
                        if !model.isWatching { Button("Auf neue Fotos warten …") { model.watch(true) }.help("Zeigt Fotos sofort, die eine Kamera oder ein anderes Programm in einem Ordner sichert.") }
                    }
                } else {
                    switch model.mode {
                    case .gallery: GalleryView()
                    case .cull: CullView(showInspector: $showInspector)
                    case .people: PeopleView()
                    case .edit: EditView(showInspector: $showInspector)
                    case .export: ExportView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(model.engine?.store.url.deletingPathExtension().lastPathComponent ?? AppInfo.name)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Ansicht", selection: $model.mode) {
                    ForEach(AppModel.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .autoCull: AutoCullSheet()
            case .automatic: AutomaticSheet()
            case .camera: CameraSheet()
            case .copyCard: CopyCardSheet()
            case .details: ProjectDetailsSheet()
            case .pasteParts: PartsSheet(savesPreset: false)
            case .savePreset: PartsSheet(savesPreset: true)
            }
        }
    }
}

struct GroupSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.groupID) {
            ForEach(model.groups) { GroupRow(group: $0).tag($0.id) }
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        // Not a section header: a list merges the controls there into one text for VoiceOver.
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 6) {
                if model.searchTokens.count > 1 {
                    Picker("Personen", selection: $model.matchesAnyPerson) {
                        Text("Alle zusammen").tag(false)
                        Text("Mindestens eine").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                HStack {
                    Picker("Gruppieren", selection: $model.grouping) {
                        ForEach(model.groupings, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Spacer()
                    Picker("Filter", selection: $model.filter) {
                        ForEach(model.filters, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                .pickerStyle(.menu)
                .buttonStyle(.borderless)
            }
            .labelsHidden()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        .overlay {
            if model.groups.isEmpty, !model.data.photos.isEmpty { Text("Keine Fotos").foregroundStyle(.secondary) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) { TetherBar(); JobStatus() } }
    }
}

private struct GroupRow: View {
    @Environment(AppModel.self) private var model
    let group: PhotoGroup

    var body: some View {
        let isDone = group.photoIDs.allSatisfy { model.decision($0).byUser }
        HStack(spacing: 10) {
            Thumbnail(photoID: cover).frame(width: 60, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.moments[group.id]?.rawValue ?? title).lineLimit(1)
                HStack(spacing: 8) {
                    if let date {
                        if model.moments[group.id] != nil { Text(date, format: model.spansSeveralDays ? .dateTime.day().month().hour().minute() : .dateTime.hour().minute()) }
                        else if model.spansSeveralDays { Text(date, format: .dateTime.hour().minute()) }
                    }
                    if group.photoIDs.count > 1 { Text("\(group.photoIDs.count) Fotos") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if group.kind == .bracket {
                Image(systemName: "plusminus.circle").foregroundStyle(.secondary).help("Belichtungsreihe, wird immer behalten")
            } else if group.kind == .panorama {
                Image(systemName: "pano").foregroundStyle(.secondary).help("Panorama, wird immer behalten")
            }
            Image(systemName: "checkmark").foregroundStyle(.secondary).opacity(isDone ? 1 : 0)
                .accessibilityLabel(isDone ? "Fertig ausgewählt" : "Offen")
        }
        .padding(.vertical, 2)
    }

    private var cover: String { group.photoIDs.first { model.decision($0).verdict == .keep } ?? group.photoIDs[0] }
    private var date: Date? { model.photos[group.photoIDs[0]]?.capturedAt }
    private var title: String {
        guard let date else { return model.photos[group.photoIDs[0]]?.baseName ?? "" }
        return model.spansSeveralDays ? date.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits)) : date.formatted(date: .omitted, time: .shortened)
    }
}

struct JobStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isUpdating {
            ProgressView { Text("Update wird geladen") }.progressViewStyle(.linear).font(.callout).padding(12).background(.bar)
        } else if let job = model.job {
            HStack {
                Group {
                    if job.total > 0 { ProgressView(value: Double(job.done), total: Double(job.total)) { Text(job.label) } }
                    else { ProgressView { Text(job.label) }.progressViewStyle(.linear) }
                }
                Button("Abbrechen", systemImage: "xmark.circle.fill") { model.cancelJob() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(12)
            .background(.bar)
        } else if !model.missingSources.isEmpty {
            notice("Ein Fotoordner wurde nicht gefunden.", action: "Ordner suchen …") { model.relinkMissingSource() }
        } else if !model.data.failures.isEmpty {
            notice(model.data.failures.count == 1 ? "Eine Datei ist nicht lesbar." : "\(model.data.failures.count) Dateien sind nicht lesbar.", action: "Erneut prüfen") { model.retryFailures() }
                .help(model.data.failures.prefix(20).compactMap { model.photos[$0.photoID]?.fileName }.joined(separator: "\n"))
        } else if model.isWatching, model.tether == nil {
            HStack {
                Text("Wartet auf neue Fotos").foregroundStyle(.secondary)
                Spacer()
                Button("Nicht mehr warten", systemImage: "xmark.circle.fill") { model.watch(false) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Nicht mehr warten")
            }
            .font(.callout)
            .padding(12)
            .background(.bar)
        }
    }

    private func notice(_ text: String, action: String, run: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(text, systemImage: "exclamationmark.triangle")
            Button(action, action: run)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.bar)
    }
}

/// All photos of the current group.
struct Filmstrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(model.group?.photoIDs ?? [], id: \.self) { id in
                        Button { model.photoID = id } label: { cell(id) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(model.photos[id]?.baseName ?? ""), \(model.decision(id).verdict.title)")
                            .accessibilityAddTraits(model.photoID == id ? .isSelected : [])
                    }
                }
                .padding(8)
            }
            .frame(height: 88)
            .background(.bar)
            .onChange(of: model.photoID) { _, id in if let id { withAnimation { proxy.scrollTo(id) } } }
        }
    }

    private func cell(_ id: String) -> some View {
        let decision = model.decision(id)
        return Thumbnail(photoID: id)
            .frame(width: 102, height: 68)
            .opacity(decision.verdict == .reject ? 0.45 : 1)
            .overlay(alignment: .bottomTrailing) {
                if let symbol = decision.verdict.symbol {
                    Image(systemName: symbol).symbolRenderingMode(.palette).foregroundStyle(.white, decision.verdict.color).padding(4)
                }
            }
            .overlay(alignment: .bottomLeading) { if let color = decision.color { ColorDot(label: color).padding(4) } }
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 3).opacity(model.photoID == id ? 1 : 0)
            }
    }
}

/// Sits at the right end of the toolbar, above the inspector it controls.
struct InspectorButton: ToolbarContent {
    @Binding var isShown: Bool
    var body: some ToolbarContent {
        ToolbarItem { Button("Details", systemImage: "sidebar.trailing") { isShown.toggle() }.help("Details ein- oder ausblenden") }
    }
}
