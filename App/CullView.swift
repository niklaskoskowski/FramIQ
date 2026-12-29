import CoreImage
import Engine
import SwiftUI

struct CullView: View {
    @Environment(AppModel.self) private var model
    @Binding var showInspector: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            let shown = model.compared
            let columns = max(Int(Double(shown.count).squareRoot().rounded(.up)), 1)
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(Array(stride(from: 0, to: shown.count, by: columns)), id: \.self) { start in
                    GridRow {
                        ForEach(shown[start..<min(start + columns, shown.count)]) { photo in
                            CullPhoto(photo: photo, isComparing: shown.count > 1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Filmstrip()
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Behalten", systemImage: "checkmark") { model.decide(.keep) }.help("Behalten (↑)")
                Button("Ablehnen", systemImage: "xmark") { model.decide(.reject) }.help("Ablehnen (↓)")
            }
            ToolbarItemGroup {
                Toggle("Lupe", systemImage: "plus.magnifyingglass", isOn: Binding { model.viewport.isZoomed } set: { _ in model.toggleLoupe() })
                    .help("Lupe (Z)")
                Picker("Vergleichen", systemImage: "rectangle.split.2x1", selection: $model.compareCount) {
                    ForEach(AppModel.comparisons, id: \.self) { Text($0 == 1 ? "1 Foto" : "\($0) Fotos").tag($0) }
                }
                .pickerStyle(.menu)
                .help("Vergleichen (C)")
            }
            ToolbarItem {
                Button("Auto-Auswahl …", systemImage: "wand.and.stars") { model.sheet = .autoCull }
                    .disabled(!model.canAutoCull)
                    .help("Vorschläge für alle Serien ansehen")
            }
            InspectorButton(isShown: $showInspector)
        }
        .inspector(isPresented: $showInspector) {
            CullInspector().inspectorColumnWidth(min: 240, ideal: 270, max: 360)
        }
    }
}

private struct CullPhoto: View {
    @Environment(AppModel.self) private var model
    let photo: Photo
    let isComparing: Bool
    @State private var image: CIImage?
    @State private var aids = RenderAids.none
    /// Real pixels, loaded only while zoomed in.
    @State private var full: CIImage?

    private struct AidsKey: Equatable { var id: String; var needsMask: Bool; var needsFaces: Bool; var needsSky: Bool; var backdrop: String?; var strengths: [String: Double]; var removals: [BrushStroke] }
    private struct FullKey: Equatable { var id: String; var zoomed: Bool }

    var body: some View {
        @Bindable var model = model
        PhotoCanvas(image: styled(full ?? image), pixelWidth: Double(model.edit(photo.id).adjustments.isOnItsSide ? photo.height : photo.width), viewport: $model.viewport)
            .overlay(alignment: .topLeading) {
                if isComparing, let symbol = model.decision(photo.id).verdict.symbol {
                    Image(systemName: symbol).font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, model.decision(photo.id).verdict.color).padding(10)
                }
            }
            .overlay {
                if isComparing { Rectangle().strokeBorder(.tint, lineWidth: 3).opacity(model.photoID == photo.id ? 1 : 0) }
            }
            .simultaneousGesture(TapGesture().onEnded { model.photoID = photo.id })
            .task(id: "\(photo.id)\(model.data.scores[photo.id] != nil)") {
                full = nil
                let loaded = await model.thumbnails.image(photo.id, .preview)
                guard !Task.isCancelled else { return }
                image = loaded.map { CIImage(cgImage: $0) }
                await preloadNeighbors()
            }
            .task(id: aidsKey) {
                aids = .none
                let adjustments = model.edit(photo.id).adjustments
                guard adjustments.needsMask || adjustments.needsFaces || adjustments.needsSky || !adjustments.removals.isEmpty, let engine = model.engine else { return }
                if let found = try? await engine.aids(for: photo.id, adjustments, model.data), !Task.isCancelled { aids = found }
            }
            .task(id: FullKey(id: photo.id, zoomed: model.viewport.isZoomed)) {
                guard model.viewport.isZoomed else { full = nil; return }
                await loadFull()
            }
            .accessibilityLabel(photo.baseName)
    }

    private var aidsKey: AidsKey {
        let adjustments = model.edit(photo.id).adjustments
        return AidsKey(id: photo.id, needsMask: adjustments.needsMask, needsFaces: adjustments.needsFaces, needsSky: adjustments.needsSky, backdrop: adjustments.backdrop?.image,
                       strengths: ProjectEngine.strengths(model.data.faces[photo.id] ?? [], people: model.data.people), removals: adjustments.removals)
    }

    /// Culling shows the finished look, not the flat file.
    private func styled(_ image: CIImage?) -> CIImage? {
        guard let image, let edit = model.data.edits[photo.id], !edit.adjustments.isNeutral else { return image }
        return Renderer.render(aids.retouched(image, edit.adjustments), edit.adjustments, mask: aids.subject(edit.adjustments), sky: aids.sky(edit.adjustments), backdrop: aids.backdrop, applyCrop: false)
    }

    private func loadFull() async {
        guard let source = model.data.sources[photo.sourceID] else { return }
        let raw = photo.rawPath.map { source.url.appending(path: $0) }, jpeg = photo.jpegPath.map { source.url.appending(path: $0) }
        // The camera JPEG has all pixels and opens much faster than the RAW.
        let opened = await Task.detached(priority: .userInitiated) {
            (try? RAWDeveloper.open(raw: nil, jpeg: jpeg)) ?? (try? RAWDeveloper.open(raw: raw, jpeg: nil))
        }.value
        if !Task.isCancelled { full = opened?.image }
    }

    private func preloadNeighbors() async {
        guard let ids = model.group?.photoIDs, let index = ids.firstIndex(of: photo.id) else { return }
        for next in [index + 1, index - 1, index + 2] where ids.indices.contains(next) && !Task.isCancelled {
            _ = await model.thumbnails.image(ids[next], .preview)
        }
    }
}

private struct CullInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let photo = model.photo {
            let decision = model.decision(photo.id)
            Form {
                Section {
                    LabeledContent("Auswahl", value: decision.verdict.title)
                    if let suggestion = decision.reason ?? model.proposal(for: photo.id)?.reason.text {
                        LabeledContent("Vorschlag") { Text(suggestion).multilineTextAlignment(.trailing) }
                    }
                    if let warning = model.warnings[photo.id] {
                        Label(warning.text, systemImage: "exclamationmark.triangle").help("Es gibt kein besseres Foto davon.")
                    }
                    LabeledContent("Sterne") { StarRating(stars: decision.stars) { model.rate($0) } }
                    LabeledContent("Farbmarke") { ColorPicker(selected: decision.color) { model.mark($0, for: [photo.id]) } }
                }
                let answers = model.data.picks.filter { $0.photoID == photo.id && ($0.isLiked || !$0.comment.isEmpty) }
                if !answers.isEmpty {
                    Section("Kundenauswahl") {
                        ForEach(answers, id: \.shareID) { pick in
                            LabeledContent(model.data.shares.first { $0.id == pick.shareID }?.title ?? "") {
                                if pick.isLiked { Image(systemName: "heart.fill").accessibilityLabel("Gewählt") }
                            }
                            if !pick.comment.isEmpty { Text(pick.comment).textSelection(.enabled) }
                        }
                    }
                }
                CaptionSection(photoID: photo.id)
                if let faces = model.data.faces[photo.id], !faces.isEmpty {
                    Section("Gesichter") { FaceStrip(photoID: photo.id, faces: faces) }
                } else if let subject = model.subjects[photo.id] ?? nil {
                    Section("Motiv") { SubjectPicture(photoID: photo.id, subject: subject) }
                }
                if let scores = model.data.scores[photo.id] {
                    Section("Bewertung") {
                        score("Gesamt", Scoring.total(scores, weights: model.learned.weights))
                        score("Schärfe", scores.sharpness)
                        score("Belichtung", scores.exposure)
                        score("Ästhetik", scores.aesthetics)
                        if scores.mainFaceCount > 0 {
                            score("Gesichter", scores.faceQuality)
                            score("Augen offen", scores.eyesOpen)
                        }
                    }
                }
                Section("Datei") {
                    LabeledContent("Name", value: photo.fileName)
                    if let camera = photo.cameraModel { LabeledContent("Kamera", value: camera) }
                    if let lens = photo.lens { LabeledContent("Objektiv", value: lens) }
                    if let exposure = exposure(photo) { LabeledContent("Aufnahme", value: exposure) }
                }
            }
            .formStyle(.grouped)
            .task(id: "\(photo.id)\(model.data.scores[photo.id] != nil)") { await model.findSubject(of: photo.id) }
        }
    }

    private func score(_ title: String, _ value: Double?) -> some View {
        LabeledContent(title) {
            if let value { ProgressView(value: value).frame(width: 90).help(value.formatted(.percent.precision(.fractionLength(0)))) }
            else { Text("Unbekannt").foregroundStyle(.secondary) }
        }
    }

    private func exposure(_ photo: Photo) -> String? {
        var parts: [String] = []
        if let shutter = photo.shutter, shutter > 0 { parts.append(shutter < 0.4 ? "1/\(Int((1 / shutter).rounded())) s" : "\(shutter.formatted()) s") }
        if let aperture = photo.aperture { parts.append("f/\(aperture.formatted())") }
        if let iso = photo.iso { parts.append("ISO \(Int(iso))") }
        return parts.isEmpty ? nil : parts.joined(separator: "  ")
    }
}

/// A suggestion counts as such until the user changes or confirms it.
private struct CaptionSection: View {
    @Environment(AppModel.self) private var model
    let photoID: String
    @State private var text = ""
    @State private var keywords = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        let caption = model.data.captions[photoID]
        Section("Bildtext") {
            if let caption {
                TextField("Bildtext", text: $text, prompt: Text("Bildtext"), axis: .vertical).labelsHidden().lineLimit(1...6).focused($isFocused)
                TextField("Stichwörter", text: $keywords, prompt: Text("Stichwörter, mit Komma getrennt"), axis: .vertical).labelsHidden().lineLimit(1...4).focused($isFocused)
                if !caption.byUser { LabeledContent("Automatischer Vorschlag") { Button("Übernehmen") { save() } } }
            } else {
                Button("Bildtext vorschlagen") { model.writeCaptions([photoID]) }.disabled(model.isBlocked)
                Button("Bildtext selbst schreiben") { model.save(Caption(photoID: photoID, text: model.photo?.baseName ?? "", byUser: true)) }
            }
        }
        .onAppear(perform: load)
        .onChange(of: caption) { load() }
        // The photo may change while a field is still being edited.
        .onChange(of: photoID) { old, _ in store(for: old); load() }
        .onChange(of: isFocused) { _, focused in
            model.isSearching = focused
            if !focused { store(for: photoID) }
        }
        .onDisappear { model.isSearching = false }
    }

    private func load() {
        let caption = model.data.captions[photoID]
        text = caption?.text ?? ""
        keywords = caption?.keywords.joined(separator: ", ") ?? ""
    }

    /// Only stores what the user changed.
    private func store(for id: String) {
        guard let old = model.data.captions[id], (old.text, old.keywords.joined(separator: ", ")) != (text, keywords) else { return }
        save(id)
    }

    private func save(_ id: String? = nil) {
        let words = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        model.save(Caption(photoID: id ?? photoID, text: text.trimmingCharacters(in: .whitespacesAndNewlines), keywords: words, byUser: true))
    }
}

private struct StarRating: View {
    let stars: Int
    let rate: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { star in
                Button { rate(star) } label: { Image(systemName: star <= stars ? "star.fill" : "star") }
                    .buttonStyle(.plain)
                    .foregroundStyle(star <= stars ? .primary : .tertiary)
                    .accessibilityLabel("\(star) Sterne")
            }
        }
    }
}

private struct ColorPicker: View {
    let selected: ColorLabel?
    let mark: (ColorLabel) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ColorLabel.allCases) { label in
                Button { mark(label) } label: {
                    Circle().fill(label.color).opacity(selected == nil || selected == label ? 1 : 0.35).frame(width: 14, height: 14)
                        .padding(3).overlay { Circle().strokeBorder(.primary, lineWidth: 1.5).opacity(selected == label ? 1 : 0) }
                }
                .buttonStyle(.plain)
                .help(label.title)
                .accessibilityLabel(label.title)
                .accessibilityAddTraits(selected == label ? .isSelected : [])
            }
        }
    }
}

/// A close look at an animal, a product or anything else without a face.
private struct SubjectPicture: View {
    @Environment(AppModel.self) private var model
    let photoID: String
    let subject: UnitRect
    @State private var image: CGImage?

    var body: some View {
        Button { model.show(subject) } label: {
            ZStack {
                Rectangle().fill(.quaternary)
                if let crop { Image(decorative: crop, scale: 1).resizable().scaledToFit() }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 150)
            .clipShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help("In voller Größe ansehen")
        .accessibilityLabel("Motiv in voller Größe ansehen")
        .task(id: photoID) { image = await model.thumbnails.image(photoID, .preview) }
    }

    private var crop: CGImage? {
        image.flatMap { image in
            let width = Double(image.width), height = Double(image.height)
            return image.cropping(to: CGRect(x: subject.x * width, y: subject.y * height, width: subject.width * width, height: subject.height * height).integral)
        }
    }
}

/// Main faces first. The frame shows at a glance who has their eyes closed.
private struct FaceStrip: View {
    @Environment(AppModel.self) private var model
    let photoID: String
    let faces: [Face]
    @State private var image: CGImage?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(faces.sorted { $0.isMain && !$1.isMain }) { face in
                    let status = status(face), title = [name(face), status.text].compactMap(\.self).joined(separator: ", ")
                    Button {
                        model.viewport = Viewport(scale: .actualPixels, center: CGPoint(x: face.rect.midX, y: face.rect.midY))
                    } label: {
                        ZStack {
                            Rectangle().fill(.quaternary)
                            if let crop = crop(face) { Image(decorative: crop, scale: 1).resizable().scaledToFill() }
                        }
                        .frame(width: 60, height: 60)
                        .clipShape(.rect(cornerRadius: 8))
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(status.color, lineWidth: 3) }
                        .opacity(face.isMain ? 1 : 0.5)
                    }
                    .buttonStyle(.plain)
                    .help(title)
                    .accessibilityLabel("Gesicht, \(title)")
                }
            }
        }
        .task(id: photoID) { image = await model.thumbnails.image(photoID, .preview) }
    }

    private func status(_ face: Face) -> (color: Color, text: String) {
        guard let eyes = face.eyesOpen else { return (.orange, "Augen nicht erkennbar") }
        if eyes < Scoring.closedEyes { return (.red, "Augen zu oder Blick nach unten") }
        if (face.sharpness ?? 0) < Scoring.blurredFace { return (.orange, "Unscharf") }
        return (.green, "Augen offen und scharf")
    }

    private func crop(_ face: Face) -> CGImage? { image.flatMap { $0.cropping(to: face.square(in: $0)) } }
    private func name(_ face: Face) -> String? { face.personID.flatMap { model.data.people[$0]?.name } }
}
