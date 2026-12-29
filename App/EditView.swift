import Charts
import CoreImage
import Engine
import SwiftUI
import UniformTypeIdentifiers

struct EditView: View {
    @Environment(AppModel.self) private var model
    @Binding var showInspector: Bool
    @State private var session = EditSession()

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            PhotoCanvas(image: session.output, pixelWidth: Double(model.photo?.width ?? 0), viewport: $model.viewport,
                        spots: session.isPickingSpots ? session.draft.spots : [], onPick: session.isPickingSpots ? { session.pick($0, model) } : nil)
                .overlay {
                    if let error = session.error { ContentUnavailableView(error, systemImage: "exclamationmark.triangle") }
                    else if session.isLoading { ProgressView() }
                }
            Filmstrip()
        }
        .task(id: LoadKey(photo: model.photoID, isLog: lutRecord.map { $0.input != .rec709 } ?? false)) { await session.load(model, isLog: lutRecord.map { $0.input != .rec709 } ?? false) }
        // Undo, paste and "apply to group" change the stored edit from outside.
        .onChange(of: model.photoID.map { model.edit($0).adjustments }) { _, stored in if let stored { session.show(stored, model) } }
        .toolbar {
            ToolbarItemGroup {
                Toggle("Vorher", systemImage: "rectangle.lefthalf.inset.filled", isOn: $session.showsOriginal).help("Unbearbeitetes Foto zeigen")
                Button("Zurücksetzen", systemImage: "arrow.counterclockwise") {
                    if let id = model.photoID { model.saveEdit("Zurücksetzen", .neutral, for: id) }
                }
                .disabled(session.draft.isNeutral)
                .help("Alle Anpassungen zurücksetzen")
            }
            ToolbarItem {
                Menu {
                    Button("Look kopieren") { model.copyLook() }
                    Button("Look einfügen") { model.pasteLook() }.disabled(model.copiedLook == nil)
                    Button("Auf ganze Gruppe anwenden") { model.applyLookToGroup() }
                    Button("Szene an dieses Foto angleichen") { model.matchScene() }.disabled(model.sceneToMatch.isEmpty || model.isBlocked)
                } label: {
                    Label("Look übertragen", systemImage: "square.on.square").accessibilityLabel("Look übertragen")
                }
            }
            ToolbarItem {
                Toggle("Fertig", systemImage: "checkmark.seal", isOn: Binding { model.photoID.map { model.edit($0).finished } ?? false } set: { _ in model.toggleFinished() })
                    .help("Als fertig bearbeitet markieren")
            }
            InspectorButton(isShown: $showInspector)
        }
        .inspector(isPresented: $showInspector) {
            EditInspector(session: session).inspectorColumnWidth(min: 270, ideal: 300, max: 400)
        }
    }

    private struct LoadKey: Equatable { var photo: String?; var isLog: Bool }
    private var lutRecord: LUTRecord? { session.draft.lutID.flatMap { id in model.data.luts.first { $0.id == id } } }
}

/// The photo being edited. Slider moves change only the draft; the project is written when a move ends.
@MainActor @Observable
final class EditSession {
    private(set) var draft = Adjustments.neutral
    private(set) var output: CIImage?
    private(set) var histogram: Histogram?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var opened: ProjectEngine.Opened?
    /// Set when the photo has no clear subject.
    private(set) var hasNoSubject = false
    private(set) var cast: SkinCast?
    /// While picking, the whole photo is shown without crop and rotation.
    var isPickingSpots = false { didSet { render() } }
    /// Share of the long edge.
    var spotRadius = 0.006
    private(set) var isSearchingSpots = false
    var showsOriginal = false { didSet { render() } }
    @ObservationIgnored private var photoID: String?
    @ObservationIgnored private var lut: (id: String, prepared: PreparedLUT)?
    @ObservationIgnored private var aids = RenderAids.none
    @ObservationIgnored private var faces: [Face] = []
    @ObservationIgnored private var faceTask: Task<Void, Never>?
    @ObservationIgnored private var maskTask: Task<Void, Never>?
    @ObservationIgnored private var histogramTask: Task<Void, Never>?

    var hasCameraLook: Bool { opened?.look?.isReliable ?? false }
    var lensSource: LensCorrection.Source? { opened?.developed.lens }
    var isOpenedByLibRaw: Bool { opened?.developed.decoder == RAWDeveloper.libRawDecoder }

    func load(_ model: AppModel, isLog: Bool) async {
        guard let engine = model.engine, let photo = model.photo, let source = model.data.sources[photo.sourceID] else {
            output = nil; opened = nil; photoID = nil
            return
        }
        if photoID != photo.id {
            output = nil; opened = nil; histogram = nil
            maskTask?.cancel()
            faceTask?.cancel()
            aids = .none; maskTask = nil; faceTask = nil; hasNoSubject = false; cast = nil
            isPickingSpots = false
            faces = model.data.faces[photo.id] ?? []
            if let height = faces.filter(\.isMain).map(\.rect.height).max() { spotRadius = min(max(height * 0.02, 0.002), 0.02) }
        }
        photoID = photo.id
        error = nil
        isLoading = true
        draft = model.edit(photo.id).adjustments
        prepare(model)
        do {
            let result = try await Task.detached(priority: .userInitiated) { try engine.open(photo, source: source, longEdge: 2560, flat: isLog) }.value
            guard !Task.isCancelled else { return }
            opened = result
            render()
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        isLoading = false
    }

    func show(_ adjustments: Adjustments, _ model: AppModel) {
        guard photoID == model.photoID, adjustments != draft else { return }
        draft = adjustments
        prepare(model)
        render()
    }

    func change(_ model: AppModel, _ body: (inout Adjustments) -> Void) {
        SystemMonitor.shared.noteInteraction()
        body(&draft)
        prepare(model)
        render()
    }

    func commit(_ label: String, _ model: AppModel) {
        guard let photoID, photoID == model.photoID, model.edit(photoID).adjustments != draft else { return }
        model.saveEdit(label, draft, for: photoID)
    }

    private func prepare(_ model: AppModel) {
        prepareMask(model)
        prepareFaces(model)

        guard let id = draft.lutID, let record = model.data.luts.first(where: { $0.id == id }) else { lut = nil; return }
        if lut?.id != id { lut = (try? model.engine?.cube(for: record)).map { (id, PreparedLUT($0, input: record.input)) } }
    }

    /// Finds the subject as soon as an adjustment needs it.
    private func prepareMask(_ model: AppModel) {
        guard draft.needsMask, maskTask == nil, let photoID, let engine = model.engine else { return }
        maskTask = Task {
            let found = try? await engine.mask(for: photoID)
            guard !Task.isCancelled else { return }
            aids.mask = found
            hasNoSubject = found == nil
            render()
        }
    }

    private func prepareFaces(_ model: AppModel) {
        aids.strengths = ProjectEngine.strengths(faces, people: model.data.people)
        guard draft.needsFaces, faceTask == nil, let photoID, let engine = model.engine else { return }
        faceTask = Task { [faces] in
            let map = await engine.faceMap(for: photoID, faces: faces)
            guard !Task.isCancelled else { return }
            aids.faces = map
            render()
        }
    }

    var hasFaces: Bool { faces.contains(where: \.isMain) }

    /// A click covers a spot, a click on a covered spot brings it back.
    func pick(_ point: CGPoint, _ model: AppModel) {
        guard let photoID, let photo = model.photo, let engine = model.engine else { return }
        let long = Double(max(photo.width, photo.height)), scaleX = Double(photo.width) / long, scaleY = Double(photo.height) / long
        if let index = draft.spots.firstIndex(where: { hypot(($0.x - point.x) * scaleX, ($0.y - point.y) * scaleY) < $0.radius * 1.2 }) {
            change(model) { $0.spots.remove(at: index) }
        } else if let spot = engine.spot(in: photoID, x: point.x, y: point.y, radius: spotRadius) {
            change(model) { $0.spots.append(spot) }
        } else { NSSound.beep(); return }
        commit("Flecken", model)
    }

    func searchSpots(_ model: AppModel) {
        guard let photoID, let engine = model.engine else { return }
        isSearchingSpots = true
        Task { [faces] in
            let found = await engine.suggestSpots(for: photoID, faces: faces)
            isSearchingSpots = false
            guard self.photoID == photoID else { return }
            let new = found.filter { spot in !draft.spots.contains { hypot($0.x - spot.x, $0.y - spot.y) < $0.radius + spot.radius } }
            guard !new.isEmpty else { model.alert = .init(title: "Keine Flecken gefunden."); return }
            change(model) { $0.spots += new }
            commit("Flecken", model)
            isPickingSpots = true
        }
    }

    private func render() {
        guard let opened else { return }
        var shown = showsOriginal ? .neutral : draft
        if isPickingSpots { shown.crop = .full; shown.straighten = 0 }
        let settings = shown, lut = showsOriginal ? nil : lut?.prepared, aids = aids, faces = faces.filter(\.isMain).map(\.rect)
        let image = opened.render(shown, lut: lut, aids: aids)
        output = image
        histogramTask?.cancel()
        histogramTask = Task {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) {
                // Faces are known by their place in the uncropped photo.
                var framed = settings
                framed.crop = .full; framed.straighten = 0
                return (Histogram(image), faces.isEmpty ? nil : SkinCast.detect(in: opened.render(framed, lut: lut), faces: faces))
            }.value
            if !Task.isCancelled { (histogram, cast) = result }
        }
    }

    func saveLUT(_ model: AppModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mein Look.cube"
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.message = "Zuschnitt, Retusche, Motiv, Vignette und Körnung passen nicht in eine LUT."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var cube: ColorCube?
        if let id = draft.lutID, let record = model.data.luts.first(where: { $0.id == id }), record.input == .rec709 { cube = try? model.engine?.cube(for: record) }
        let text = Renderer.lut(from: draft, look: opened?.look, lut: cube).text(title: url.deletingPathExtension().lastPathComponent)
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
            model.alert = .init(title: "Die LUT konnte nicht gesichert werden.", text: error.localizedDescription)
        }
    }
}

private struct EditInspector: View {
    @Environment(AppModel.self) private var model
    let session: EditSession
    @State private var band = HueBand.red
    @State private var newLUTInput = LUTInput.rec709

    var body: some View {
        Form {
            Section { HistogramView(histogram: session.histogram) }
            Section("Licht") {
                Button("Licht und Farbe automatisch") { if let id = model.photoID { model.autoCorrect([id]) } }
                    .disabled(model.isBlocked)
                    .help("Setzt Belichtung und Weißabgleich. Hauttöne haben Vorrang.")
                if model.learned.style.isUsable {
                    Button("Im eigenen Stil bearbeiten") { if let id = model.photoID { model.applyStyle([id]) } }.disabled(model.isBlocked)
                }
                slider("Belichtung", \.exposure, in: -4...4, digits: 2)
                slider("Kontrast", \.contrast)
                slider("Lichter", \.highlights)
                slider("Tiefen", \.shadows)
                DisclosureGroup("Tonkurve") {
                    ForEach(Array(["Schwarz", "Dunkle Töne", "Mitten", "Helle Töne", "Weiß"].enumerated()), id: \.offset) { index, title in
                        let neutral = Adjustments.linearCurve[index]
                        slider(title, \.curve[index], in: max(0, neutral - 0.25)...min(1, neutral + 0.25), neutral: neutral, digits: 2)
                    }
                }
            }
            Section("Farbe") {
                if session.isOpenedByLibRaw {
                    Label("Farben können leicht abweichen", systemImage: "exclamationmark.triangle")
                        .help("macOS kann dieses RAW nicht öffnen. FramIQ hat es mit LibRaw geöffnet und an das Bild der Kamera angeglichen.")
                }
                if let cast = session.cast {
                    Label(cast.text, systemImage: "exclamationmark.triangle").help("Passe Temperatur oder Tönung an. Farbiges Licht kann auch gewollt sein.")
                }
                slider("Temperatur", \.temperature)
                slider("Tönung", \.tint)
                slider("Sättigung", \.saturation)
                DisclosureGroup("Einzelne Farben") {
                    Picker("Farbe", selection: $band) { ForEach(HueBand.allCases, id: \.self) { Text($0.title).tag($0) } }
                    slider("Farbton", \.bands[band.rawValue].hue)
                    slider("Sättigung", \.bands[band.rawValue].saturation)
                    slider("Helligkeit", \.bands[band.rawValue].luminance)
                }
            }
            Section("Retusche") {
                if session.hasFaces {
                    slider("Haut glätten", \.skinSmoothing, in: 0...100)
                    slider("Augen aufhellen", \.eyeBrightness, in: 0...100)
                    slider("Zähne aufhellen", \.teethWhitening, in: 0...100)
                    Button(session.isSearchingSpots ? "Flecken werden gesucht …" : "Flecken im Gesicht suchen") { session.searchSpots(model) }.disabled(session.isSearchingSpots)
                }
                @Bindable var session = session
                Toggle("Flecken anklicken", isOn: $session.isPickingSpots)
                    .help("Ein Klick verdeckt einen Fleck, ein Klick auf einen Kreis nimmt ihn wieder zurück.")
                if session.isPickingSpots { LabeledContent("Größe") { Slider(value: $session.spotRadius, in: 0.002...0.03).labelsHidden() } }
                if !session.draft.spots.isEmpty {
                    LabeledContent(session.draft.spots.count == 1 ? "1 Fleck verdeckt" : "\(session.draft.spots.count) Flecken verdeckt") {
                        Button("Zurücknehmen") { session.change(model) { $0.spots = [] }; session.commit("Flecken", model) }
                    }
                }
            }
            Section("Motiv und Hintergrund") {
                if session.hasNoSubject { Text("Kein Motiv gefunden").foregroundStyle(.secondary) }
                slider("Motiv aufhellen", \.subjectExposure, in: -2...2, digits: 2)
                slider("Hintergrund aufhellen", \.backgroundExposure, in: -2...2, digits: 2)
                slider("Hintergrund unscharf", \.backgroundBlur, in: 0...100)
                slider("Sättigung im Hintergrund", \.backgroundSaturation)
            }
            Section("Look") {
                if session.hasCameraLook {
                    Toggle("Look der Kamera", isOn: binding(\.useCameraLook, "Look der Kamera"))
                        .help("Gleicht das RAW an das JPEG aus der Kamera an")
                }
                Picker("LUT", selection: binding(\.lutID, "LUT")) {
                    Text("Keine").tag(String?.none)
                    ForEach(model.data.luts) { Text($0.name).tag(Optional($0.id)) }
                }
                if session.draft.lutID != nil { slider("Stärke", \.lutStrength, in: 0...100, neutral: 100) }
                Menu("LUT hinzufügen") {
                    ForEach(LUTInput.allCases) { input in Button("Für \(input.title) …") { model.importLUT(input: input) } }
                }
                .help("Wähle, wofür die LUT gemacht wurde. Sonst stimmen die Farben nicht.")
                Button("Farben von einem Bild übernehmen …") { model.importReference() }
                    .help("Erstellt eine LUT, die dieses Foto an die Farbstimmung eines anderen Bilds angleicht.")
                Button("Look als LUT sichern …") { session.saveLUT(model) }.disabled(session.draft.isNeutral)
            }
            if let source = session.lensSource {
                Section("Objektiv") {
                    let keeps = binding(\.keepsLensErrors, "Objektivkorrektur")
                    Toggle("Objektivfehler korrigieren", isOn: Binding { !keeps.wrappedValue } set: { keeps.wrappedValue = !$0 })
                        .help(source.help)
                }
            }
            Section("Zuschnitt") {
                Picker("Format", selection: cropShape) {
                    Text("Original").tag(SocialCrop?.none)
                    ForEach(SocialCrop.allCases) { Text($0.rawValue).tag(Optional($0)) }
                }
                if session.draft.crop.width < 0.999 { position("Waagerecht", \.x, size: \.width) }
                if session.draft.crop.height < 0.999 { position("Senkrecht", \.y, size: \.height) }
                slider("Gerade richten", \.straighten, in: -15...15, digits: 1)
            }
            Section("Effekte") {
                slider("Vignette", \.vignette)
                slider("Körnung", \.grain, in: 0...100)
            }
        }
        .formStyle(.grouped)
        .disabled(session.opened == nil)
    }

    private func slider(_ title: String, _ path: WritableKeyPath<Adjustments, Double>, in range: ClosedRange<Double> = -100...100,
                        neutral: Double = 0, digits: Int = 0) -> some View {
        AdjustmentSlider(title: title, range: range, neutral: neutral, digits: digits,
                         value: Binding { session.draft[keyPath: path] } set: { value in session.change(model) { $0[keyPath: path] = value } }) {
            session.commit(title, model)
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<Adjustments, Value>, _ label: String) -> Binding<Value> {
        Binding { session.draft[keyPath: path] } set: { value in
            session.change(model) { $0[keyPath: path] = value }
            session.commit(label, model)
        }
    }

    /// Frames are centered on the subject at first and can then be moved.
    private var cropShape: Binding<SocialCrop?> {
        Binding {
            guard session.draft.crop != .full, let photo = model.photo, photo.height > 0 else { return nil }
            let aspect = session.draft.crop.width * Double(photo.width) / (session.draft.crop.height * Double(photo.height))
            return SocialCrop.allCases.first { abs($0.aspect - aspect) < 0.01 }
        } set: { shape in
            guard let photo = model.photo else { return }
            let scores = model.data.scores[photo.id]
            session.change(model) {
                $0.crop = shape?.rect(width: photo.width, height: photo.height, focusX: scores?.focusX ?? 0.5, focusY: scores?.focusY ?? 0.5) ?? .full
            }
            session.commit("Zuschnitt", model)
        }
    }

    private func position(_ title: String, _ origin: WritableKeyPath<UnitRect, Double>, size: KeyPath<UnitRect, Double>) -> some View {
        let room = 1 - session.draft.crop[keyPath: size]
        return LabeledContent(title) {
            Slider(value: Binding { min(session.draft.crop[keyPath: origin], room) } set: { value in session.change(model) { $0.crop[keyPath: origin] = value } },
                   in: 0...room) { editing in if !editing { session.commit("Zuschnitt", model) } }
                .labelsHidden()
        }
    }
}

/// Double-click on the name resets the slider, as in Apple's own apps.
private struct AdjustmentSlider: View {
    let title: String
    let range: ClosedRange<Double>
    let neutral: Double
    let digits: Int
    @Binding var value: Double
    let commit: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(value.formatted(.number.precision(.fractionLength(digits)))).monospacedDigit().foregroundStyle(.secondary)
            }
            .contentShape(.rect)
            .onTapGesture(count: 2) { value = neutral; commit() }
            .help("Doppelklick setzt den Regler zurück")
            Slider(value: $value, in: range) { Text(title) } onEditingChanged: { if !$0 { commit() } }
                .labelsHidden()
                .controlSize(.small)
        }
    }
}

private struct HistogramView: View {
    let histogram: Histogram?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                if let histogram {
                    channel("Rot", histogram.red)
                    channel("Grün", histogram.green)
                    channel("Blau", histogram.blue)
                }
            }
            .chartForegroundStyleScale(["Rot": Color.red, "Grün": Color.green, "Blau": Color.blue])
            .chartLegend(.hidden)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartXScale(domain: 0...(Histogram.bins - 1))
            .chartYScale(domain: 0...1)
            .frame(height: 76)
            .accessibilityLabel("Histogramm")
            if let histogram {
                if histogram.clippedHighlights > 0.01 { warning("Lichter ohne Zeichnung", histogram.clippedHighlights) }
                if histogram.clippedShadows > 0.01 { warning("Tiefen ohne Zeichnung", histogram.clippedShadows) }
            }
        }
    }

    private func channel(_ name: String, _ values: [Double]) -> some ChartContent {
        ForEach(Array(values.enumerated()), id: \.offset) { bin, value in
            LineMark(x: .value("Helligkeit", bin), y: .value("Anteil", value.squareRoot()), series: .value("Kanal", name))
                .foregroundStyle(by: .value("Kanal", name))
                .lineStyle(StrokeStyle(lineWidth: 1))
        }
    }

    private func warning(_ text: String, _ share: Double) -> some View {
        LabeledContent { Text(share.formatted(.percent.precision(.fractionLength(0)))) } label: { Label(text, systemImage: "exclamationmark.triangle") }
            .font(.callout)
    }
}
