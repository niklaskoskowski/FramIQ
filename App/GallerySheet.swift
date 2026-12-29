import Engine
import SwiftUI
import UniformTypeIdentifiers

/// Creates a client gallery, or changes one that clients already use.
struct GallerySheet: View {
    enum Target: Hashable { case link, folder, site(Site.ID) }
    private enum Source { case kept, selection }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("publicHost") private var publicHost = ""
    /// `folder`, `link` or the web server used last.
    @AppStorage("galleryPlace") private var place = ""
    /// Look and rights of the last gallery, as a start for the next one.
    @AppStorage("galleryDesign") private var design = Data()

    let existing: Share?
    @State private var title: String
    @State private var target = Target.link
    @State private var source = Source.kept
    @State private var days = 14
    @State private var grouping = AlbumGrouping.none
    @State private var settings: GallerySettings

    init(existing: Share? = nil) {
        self.existing = existing
        _target = State(initialValue: existing?.siteID.map { .site($0) } ?? .link)
        _title = State(initialValue: existing?.title ?? "")
        _settings = State(initialValue: existing?.settings ?? GallerySettings())
        _grouping = State(initialValue: existing?.settings.albums.isEmpty == false ? .own : .none)
    }

    var body: some View {
        let ids = photoIDs
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Titel", text: $title, prompt: Text(defaultTitle))
                    if existing == nil {
                        if let selection = model.selection, !selection.isEmpty {
                            Picker("Fotos", selection: $source) {
                                Text("Behaltene (\(model.kept.count))").tag(Source.kept)
                                Text("In der Galerie ausgewählte (\(selection.count))").tag(Source.selection)
                            }
                        } else { LabeledContent("Behaltene Fotos", value: "\(ids.count)") }
                        Picker("Weitergeben über", selection: $target) {
                            ForEach(model.sites.list) { Text($0.name).tag(Target.site($0.id)) }
                            Text("Diesen Mac").tag(Target.link)
                            Text("Einen Ordner").tag(Target.folder)
                        }
                        .help("Auf einem Webserver ist die Galerie immer erreichbar. Über diesen Mac nur, solange er läuft und das Projekt offen ist. Ein Ordner lässt sich verschicken und braucht kein Internet.")
                    }
                    if target != .folder {
                        if existing == nil, target == .link {
                            TextField("Öffentliche Adresse", text: $publicHost, prompt: Text("mein-mac.example.ts.net"))
                                .help("Damit Kunden den Link öffnen können, braucht dieser Mac eine HTTPS-Adresse, zum Beispiel über Tailscale Funnel auf Port 8787.")
                        }
                        Picker(existing == nil ? "Link gültig" : "Verlängern", selection: $days) {
                            if existing != nil { Text("Nicht").tag(0) }
                            ForEach([7, 14, 30, 90], id: \.self) { Text("\($0) Tage").tag($0) }
                        }
                    }
                }
                Section {
                    Picker("Alben", selection: Binding { grouping } set: { grouping = $0; if $0 != .own { settings.albums = model.albums($0, of: ids) } }) {
                        if grouping == .own { Text("Eigene").tag(AlbumGrouping.own) }
                        ForEach(model.albumGroupings(of: ids), id: \.self) { Text($0.title).tag($0) }
                    }
                    .help("„Nach Personen“ zeigt dem Kunden die Namen, die du vergeben hast. Gesichtsdaten bleiben auf diesem Mac.")
                    if settings.albums.count > 6 { DisclosureGroup("\(settings.albums.count) Alben") { albumRows } } else { albumRows }
                    if grouping != .people, !model.albums(.people, of: ids).isEmpty {
                        Toggle("Nach Personen filtern", isOn: Binding { !settings.people.isEmpty } set: { settings.people = $0 ? model.albums(.people, of: ids) : [] })
                            .help("Kunden können sich die Fotos einer Person zeigen lassen. Sie sehen die Namen, die du vergeben hast. Gesichtsdaten bleiben auf diesem Mac.")
                    }
                }
                Section("Aussehen") {
                    Toggle("Titelbild", isOn: Binding { settings.coverID != nil } set: { settings.coverID = $0 ? model.bestCover(of: ids) : nil })
                    if let cover = settings.coverID { CoverPicker(photoIDs: ids, choice: Binding { cover } set: { settings.coverID = $0 }) }
                    LabeledContent("Logo") {
                        if let image = settings.logo.flatMap(NSImage.init(data:)) {
                            Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 120, maxHeight: 28).accessibilityLabel("Logo")
                            Button("Entfernen") { settings.logo = nil }
                        } else { Button("Bild wählen …") { chooseLogo() } }
                    }
                    ColorPicker("Farbe der Tasten", selection: accent, supportsOpacity: false)
                    Picker("Sprache", selection: $settings.language) {
                        Text("Wie das Gerät des Kunden").tag(GallerySettings.Language.automatic)
                        Text("Deutsch").tag(GallerySettings.Language.german)
                        Text("Englisch").tag(GallerySettings.Language.english)
                    }
                    TextField("Wasserzeichen", text: $settings.watermark, prompt: Text("Keines"))
                        .help("Steht groß auf den Fotos in der Galerie, nicht auf heruntergeladenen Fotos.")
                }
                Section("Rechte") {
                    Picker("Herunterladen", selection: $settings.download) {
                        Text("Nicht erlaubt").tag(GallerySettings.Download.off)
                        Text("Verkleinert (\(GallerySettings.Download.webEdge) Pixel)").tag(GallerySettings.Download.web)
                        Text("Volle Größe").tag(GallerySettings.Download.full)
                    }
                    if target != .folder {
                        if settings.download != .off {
                            Toggle("Eigene PIN für Downloads", isOn: Binding { settings.downloadPIN != nil } set: { settings.downloadPIN = $0 ? Secret.pin() : nil })
                            Toggle("Anzahl begrenzen", isOn: Binding { settings.downloadLimit != nil } set: { settings.downloadLimit = $0 ? min(20, max(ids.count, 1)) : nil })
                            if let limit = settings.downloadLimit {
                                Stepper(limit == 1 ? "1 Foto" : "\(limit) Fotos", value: Binding { limit } set: { settings.downloadLimit = $0 }, in: 1...max(ids.count, 1))
                                    .help("Dasselbe Foto noch einmal herunterzuladen zählt nicht mit.")
                            }
                        }
                        Toggle("Gäste zulassen", isOn: Binding { settings.guestPIN != nil } set: { settings.guestPIN = $0 ? Secret.pin(besides: [existing?.pin]) : nil })
                            .help("Gäste bekommen eine eigene PIN. Sie sehen die Fotos, können aber nichts auswählen oder kommentieren.")
                        if settings.guestPIN != nil, settings.download != .off { Toggle("Gäste dürfen herunterladen", isOn: $settings.guestsMayDownload) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(existing != nil ? "Änderungen sichern" : target == .folder ? "Ordner sichern …" : target == .link ? "Link erstellen" : "Galerie hochladen") { finish(ids) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(ids.isEmpty || existing == nil && target == .link && model.publicHost == nil || target != .link && model.isBlocked)
                    .help(existing == nil && target == .link && model.publicHost == nil ? "Trage zuerst eine öffentliche Adresse ein." : "")
            }
            .padding(20)
        }
        .frame(width: 540, height: 660)
        .onAppear {
            guard existing == nil else { days = 0; return }
            target = model.sites.list.first { $0.id == place }.map { .site($0.id) } ?? (place == "folder" ? .folder : place == "link" ? .link : model.sites.list.first.map { .site($0.id) } ?? (model.publicHost == nil ? .folder : .link))
            if let last = try? JSONDecoder().decode(GallerySettings.self, from: design) { settings = last }
        }
    }

    private var albumRows: some View {
        ForEach(settings.albums.indices, id: \.self) { index in
            LabeledContent {
                Text(settings.albums[index].photoIDs.count == 1 ? "1 Foto" : "\(settings.albums[index].photoIDs.count) Fotos").foregroundStyle(.secondary).monospacedDigit().frame(width: 72, alignment: .trailing)
                Button("Album entfernen", systemImage: "minus.circle") { settings.albums.remove(at: index); if settings.albums.isEmpty { grouping = .none } }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Album entfernen. Die Fotos bleiben in der Galerie.")
            } label: { TextField("Name des Albums", text: albumTitle(index)).labelsHidden().textFieldStyle(.roundedBorder) }
        }
    }

    private var defaultTitle: String { model.engine?.store.url.deletingPathExtension().lastPathComponent ?? "Fotos" }
    private var photoIDs: [String] {
        if let existing { return existing.photoIDs }
        guard source == .selection, let selection = model.selection else { return model.kept }
        return model.data.photos.map(\.id).filter(selection.contains)
    }

    /// The list may get shorter while a field still has the focus.
    private func albumTitle(_ index: Int) -> Binding<String> {
        Binding { settings.albums.indices.contains(index) ? settings.albums[index].title : "" } set: {
            if settings.albums.indices.contains(index), settings.albums[index].title != $0 { settings.albums[index].title = $0; grouping = .own }
        }
    }

    private var accent: Binding<Color> {
        Binding {
            guard let value = settings.accent.flatMap({ Int($0, radix: 16) }) else { return Color(.sRGB, red: 0.04, green: 0.39, blue: 0.84) }
            return Color(.sRGB, red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
        } set: { color in
            guard let parts = NSColor(color).usingColorSpace(.sRGB) else { return }
            settings.accent = [parts.redComponent, parts.greenComponent, parts.blueComponent].map { String(format: "%02x", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
        }
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Als Logo verwenden"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        model.attempt("Das Logo konnte nicht geöffnet werden.") { settings.logo = try ProjectEngine.logo(from: file) }
    }

    private func finish(_ ids: [String]) {
        let name = title.trimmingCharacters(in: .whitespaces).isEmpty ? defaultTitle : title.trimmingCharacters(in: .whitespaces)
        settings.albums = settings.albums.map { .init(title: $0.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Album" : $0.title, photoIDs: $0.photoIDs) }
        // Albums by person already do the same. Names may have changed since the last time.
        settings.people = grouping == .people || settings.people.isEmpty ? [] : model.albums(.people, of: ids)
        if var share = existing {
            share.title = name
            share.settings = settings
            if days > 0 { share.expiresAt = .now.addingTimeInterval(Double(days) * 86400) }
            model.update(share)
            return dismiss()
        }
        var next = settings
        (next.albums, next.people, next.coverID, next.guestPIN, next.downloadPIN, next.downloadLimit) = ([], [], nil, nil, nil, nil)
        design = (try? JSONEncoder().encode(next)) ?? Data()
        place = switch target { case .folder: "folder"; case .link: "link"; case .site(let id): id }
        switch target {
        case .link: model.addGallery(title: name, photoIDs: ids, days: days, settings: settings); dismiss()
        case .site(let id): model.addGallery(title: name, photoIDs: ids, days: days, settings: settings, siteID: id); dismiss()
        case .folder: dismiss(); model.writeOfflineGallery(title: name, photoIDs: ids, settings: settings)
        }
    }
}

private struct CoverPicker: View {
    let photoIDs: [String]
    @Binding var choice: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(photoIDs, id: \.self) { id in
                        Button { choice = id } label: {
                            Thumbnail(photoID: id).frame(width: 90, height: 60)
                                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 4).opacity(id == choice ? 1 : 0) }
                        }
                        .buttonStyle(.plain).id(id)
                        .accessibilityLabel("Als Titelbild verwenden").accessibilityAddTraits(id == choice ? .isSelected : [])
                    }
                }
            }
            .frame(height: 78)
            // The row exists only after the first layout.
            .task { proxy.scrollTo(choice, anchor: .center) }
        }
    }
}

enum AlbumGrouping: Hashable {
    case none, moments, days, people, own
    var title: String {
        switch self { case .none: "Keine"; case .moments: "Nach Momenten"; case .days: "Nach Tagen"; case .people: "Nach Personen"; case .own: "Eigene" }
    }
}

extension AppModel {
    /// Only groupings that would lead to more than one album, or to a named person.
    func albumGroupings(of photoIDs: [String]) -> [AlbumGrouping] {
        [.none] + [.moments, .days].filter { albums($0, of: photoIDs).count > 1 } + [.people].filter { !albums($0, of: photoIDs).isEmpty }
    }

    func albums(_ grouping: AlbumGrouping, of photoIDs: [String]) -> [GallerySettings.Album] {
        switch grouping {
        case .none, .own: return []
        case .moments:
            var albums: [GallerySettings.Album] = []
            for section in momentSections {
                guard let title = section.moment?.rawValue else { continue }
                let own = section.photoIDs.filter(Set(photoIDs).contains)
                guard !own.isEmpty else { continue }
                // The same moment may come up twice, with something else in between.
                if let known = albums.firstIndex(where: { $0.title == title }) { albums[known].photoIDs += own } else { albums.append(.init(title: title, photoIDs: own)) }
            }
            return albums
        case .days:
            let byDay = Dictionary(grouping: photoIDs.filter { photos[$0]?.capturedAt != nil }) { Calendar.current.startOfDay(for: photos[$0]!.capturedAt!) }
            return byDay.sorted { $0.key < $1.key }.map { .init(title: $0.key.formatted(date: .long, time: .omitted), photoIDs: $0.value) }
        case .people:
            return people.compactMap { summary in
                let own = photoIDs.filter(Set(summary.photoIDs).contains)
                return summary.person.name.flatMap { own.isEmpty ? nil : .init(title: $0, photoIDs: own) }
            }
        }
    }

    /// The best photo in landscape format, because a cover is wide.
    func bestCover(of photoIDs: [String]) -> String? {
        let wide = photoIDs.filter { id in photos[id].map { (edit(id).adjustments.isOnItsSide ? $0.height > $0.width : $0.width > $0.height) } ?? false }
        let ranks = Dictionary((wide.isEmpty ? photoIDs : wide).map { ($0, data.scores[$0].map { Scoring.total($0, weights: learned.weights) } ?? 0) }, uniquingKeysWith: max)
        return ranks.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }
}
