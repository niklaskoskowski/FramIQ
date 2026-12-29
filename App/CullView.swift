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
            let columns = shown.count > 2 ? 2 : max(shown.count, 1)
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
                    Text("1 Foto").tag(1)
                    Text("2 Fotos").tag(2)
                    Text("4 Fotos").tag(4)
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
    @State private var mask: CIImage?
    /// Real pixels, loaded only while zoomed in.
    @State private var full: CIImage?

    private struct MaskKey: Equatable { var id: String; var isNeeded: Bool }
    private struct FullKey: Equatable { var id: String; var zoomed: Bool }

    var body: some View {
        @Bindable var model = model
        PhotoCanvas(image: styled(full ?? image), pixelWidth: Double(photo.width), viewport: $model.viewport)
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
            .task(id: MaskKey(id: photo.id, isNeeded: model.edit(photo.id).adjustments.needsMask)) {
                mask = nil
                if model.edit(photo.id).adjustments.needsMask { mask = try? await model.engine?.mask(for: photo.id) }
            }
            .task(id: FullKey(id: photo.id, zoomed: model.viewport.isZoomed)) {
                guard model.viewport.isZoomed else { full = nil; return }
                await loadFull()
            }
            .accessibilityLabel(photo.baseName)
    }

    /// Culling shows the finished look, not the flat file.
    private func styled(_ image: CIImage?) -> CIImage? {
        guard let image, let edit = model.data.edits[photo.id], !edit.adjustments.isNeutral else { return image }
        return Renderer.render(image, edit.adjustments, mask: mask, applyCrop: false)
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
                    LabeledContent("Sterne") { StarRating(stars: decision.stars) { model.rate($0) } }
                }
                if let faces = model.data.faces[photo.id], !faces.isEmpty {
                    Section("Gesichter") { FaceStrip(photoID: photo.id, faces: faces) }
                }
                if let scores = model.data.scores[photo.id] {
                    Section("Bewertung") {
                        score("Gesamt", Scoring.total(scores))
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
