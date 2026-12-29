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
            PhotoCanvas(image: session.output, pixelWidth: session.pixelWidth(of: model.photo), viewport: $model.viewport, spots: session.shownSpots,
                        onPick: session.tool == .spots || session.tool == .whitePoint ? { session.pick($0, model) } : nil,
                        brush: session.brush, onPaint: session.brush == nil ? nil : { session.paint($0, $1, model) })
                .overlay {
                    if let error = session.error { ContentUnavailableView(error, systemImage: "exclamationmark.triangle") }
                    else if session.isLoading { ProgressView() }
                }
            Filmstrip()
        }
        .task(id: LoadKey(photo: model.photoID, isLog: lutRecord.map { $0.input != .rec709 } ?? false)) { await session.load(model, isLog: lutRecord.map { $0.input != .rec709 } ?? false) }
        // At full size the reduced picture would hide noise and sharpness.
        .task(id: FullKey(photo: session.opened == nil ? nil : model.photoID, isZoomed: model.viewport.isZoomed)) { await session.loadFull(model) }
        // Undo, paste and "apply to group" change the stored edit from outside.
        .onChange(of: model.photoID.map { model.edit($0).adjustments }) { _, stored in if let stored { session.show(stored, model) } }
        .toolbar {
            ToolbarItemGroup {
                Toggle("Vorher", systemImage: "rectangle.lefthalf.inset.filled", isOn: $session.showsOriginal).help("Unbearbeitetes Foto zeigen")
                Toggle("Warnflächen", systemImage: "circle.lefthalf.striped.horizontal", isOn: $session.showsClipping)
                    .help("Stellen ohne Zeichnung zeigen: rot in den Lichtern, blau in den Tiefen")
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
                    Button("Ausgewählte Einstellungen einfügen …") { model.sheet = .pasteParts }.disabled(model.copiedLook == nil)
                    Button("Auf ganze Gruppe anwenden") { model.applyLookToGroup() }
                    Button("Szene an dieses Foto angleichen") { model.matchScene() }.disabled(model.sceneToMatch.isEmpty || model.isBlocked)
                } label: {
                    Label("Look übertragen", systemImage: "square.on.square").accessibilityLabel("Look übertragen")
                }
            }
            ToolbarItem {
                Menu {
                    ForEach(model.presets) { preset in Button(preset.name) { if let id = model.photoID { model.apply(preset, to: [id]) } } }
                    if !model.presets.isEmpty { Divider() }
                    Button("Vorgabe sichern …") { model.sheet = .savePreset }.disabled(session.draft.isNeutral)
                    if !model.presets.isEmpty { Menu("Vorgabe löschen") { ForEach(model.presets) { preset in Button(preset.name) { model.deletePreset(preset) } } } }
                } label: {
                    Label("Vorgaben", systemImage: "slider.horizontal.2.square").accessibilityLabel("Vorgaben")
                }
                .help("Vorgaben")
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

    private struct FullKey: Equatable { var photo: String?; var isZoomed: Bool }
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
    /// What a click or a stroke on the photo does. Meanwhile the whole photo is shown without crop.
    enum Tool: Equatable { case none, spots, whitePoint, brush, removal }
    var tool = Tool.none { didSet { if tool != oldValue { render() } } }
    var maskID: String?
    /// Share of the long edge.
    var brushRadius = 0.05
    var brushSoftness = 0.7
    var erases = false
    /// `nil` shows the painted area until it has an effect of its own.
    var showsMask: Bool? { didSet { render() } }
    var showsClipping = false { didSet { render() } }
    /// Share of the long edge.
    var spotRadius = 0.006
    private(set) var isSearchingSpots = false
    /// Share of the long edge.
    var removalRadius = 0.02
    /// Painted, but not covered yet.
    private var openRemoval: BrushStroke?
    var showsOriginal = false { didSet { render() } }
    @ObservationIgnored private var photoID: String?
    /// The photo in full size, while it is looked at closely.
    @ObservationIgnored private var full: ProjectEngine.Opened?
    @ObservationIgnored private var isLog = false
    @ObservationIgnored private var lut: (id: String, prepared: PreparedLUT)?
    @ObservationIgnored private var aids = RenderAids.none
    @ObservationIgnored private var backdropName: String?
    @ObservationIgnored private var faces: [Face] = []
    @ObservationIgnored private var faceTask: Task<Void, Never>?
    @ObservationIgnored private var maskTask: Task<Void, Never>?
    @ObservationIgnored private var skyTask: Task<Void, Never>?
    /// Set when the photo shows no sky.
    private(set) var hasNoSky = false
    @ObservationIgnored private var removalTask: Task<Void, Never>?
    @ObservationIgnored private var searchedRemovals: [BrushStroke] = []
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
            removalTask?.cancel(); skyTask?.cancel()
            skyTask = nil; hasNoSky = false
            searchedRemovals = []; openRemoval = nil
            aids = .none; backdropName = nil; maskTask = nil; faceTask = nil; hasNoSubject = false; cast = nil
            tool = .none; maskID = nil; showsMask = nil; full = nil
            faces = model.data.faces[photo.id] ?? []
            if let height = faces.filter(\.isMain).map(\.rect.height).max() { spotRadius = min(max(height * 0.02, 0.002), 0.02) }
        }
        photoID = photo.id
        if self.isLog != isLog { full = nil }
        self.isLog = isLog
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

    func loadFull(_ model: AppModel) async {
        guard model.viewport.isZoomed, let engine = model.engine, let photo = model.photo, let source = model.data.sources[photo.sourceID] else {
            if full != nil { full = nil; render() }
            return
        }
        let isLog = isLog
        guard full == nil, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
        let result = await Task.detached(priority: .userInitiated) { try? engine.open(photo, source: source, flat: isLog) }.value
        guard !Task.isCancelled, photoID == photo.id, model.viewport.isZoomed else { return }
        full = result
        render()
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
        prepareRemovals(model)
        prepareSky(model)
        if backdropName != draft.backdrop?.image { backdropName = draft.backdrop?.image; aids.backdrop = backdropName.flatMap { model.engine?.backdrop($0) } }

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

    private func prepareSky(_ model: AppModel) {
        guard draft.needsSky, skyTask == nil, let photoID, let engine = model.engine else { return }
        skyTask = Task {
            let found = try? await engine.sky(for: photoID)
            guard !Task.isCancelled else { return }
            aids.sky = found
            hasNoSky = found == nil
            render()
        }
    }

    private func prepareRemovals(_ model: AppModel) {
        guard draft.removals != searchedRemovals, let photoID, let engine = model.engine else { return }
        let strokes = draft.removals
        searchedRemovals = strokes
        removalTask?.cancel()
        removalTask = Task {
            let found = try? await engine.removal(for: photoID, strokes)
            guard !Task.isCancelled else { return }
            aids.removal = found
            openRemoval = nil
            render()
            if let found, found.failures > 0 { model.alert = .init(title: "Eine Stelle konnte nicht gefüllt werden.", text: "Im Foto ist zu wenig übrig, das dort passt. Male eine kleinere Fläche aus.") }
        }
    }

    var hasFaces: Bool { faces.contains(where: \.isMain) }

    /// While a tool is in use, crop and straightening are left out, so every place can be reached.
    private var isUncropped: Bool { tool != .none }

    func pixelWidth(of photo: Photo?) -> Double {
        guard let photo else { return 0 }
        return Double(draft.isOnItsSide ? photo.height : photo.width) * (isUncropped ? 1 : draft.crop.width)
    }

    /// Circles where they are on the turned photo.
    var shownSpots: [RetouchSpot] {
        tool != .spots ? [] : draft.spots.map { spot in
            var spot = spot
            (spot.x, spot.y) = draft.turned(x: spot.x, y: spot.y)
            return spot
        }
    }

    // MARK: Painting

    var mask: BrushMask? { draft.brushes.first { $0.id == maskID } ?? draft.brushes.last }
    var paintedMask: BrushMask? { tool == .brush ? mask : nil }
    /// Size of the brush while something can be painted.
    var brush: Double? { tool == .removal ? removalRadius : paintedMask == nil ? nil : brushRadius }

    func addMask(_ model: AppModel) {
        let new = BrushMask()
        change(model) { $0.brushes.append(new) }
        maskID = new.id
        (erases, showsMask, tool) = (false, nil, .brush)
    }

    func removeMask(_ model: AppModel) {
        guard let id = mask?.id else { return }
        change(model) { $0.brushes.removeAll { $0.id == id } }
        (maskID, tool) = (nil, .none)
        commit("Maske löschen", model)
    }

    func changeMask(_ model: AppModel, _ body: (inout BrushMask) -> Void) {
        guard let id = mask?.id else { return }
        change(model) { if let index = $0.brushes.firstIndex(where: { $0.id == id }) { body(&$0.brushes[index]) } }
    }

    func paint(_ point: CGPoint, _ phase: CanvasView.PaintPhase, _ model: AppModel) {
        guard let photo = model.photo else { return }
        if tool == .removal { paintRemoval(point, phase, photo, model); return }
        let place = draft.original(x: point.x, y: point.y), radius = brushRadius, softness = brushSoftness, erases = erases != NSEvent.modifierFlags.contains(.option)
        switch phase {
        case .began:
            changeMask(model) {
                var stroke = BrushStroke(radius: radius, softness: softness, erases: erases)
                stroke.add(x: place.x, y: place.y)
                $0.strokes.append(stroke)
            }
        case .moved:
            guard let last = mask?.strokes.last, isApart(place, from: last, in: photo) else { return }
            changeMask(model) { $0.strokes[$0.strokes.count - 1].add(x: place.x, y: place.y) }
        case .ended: commit("Maske", model)
        }
    }

    /// Fewer points look the same and keep the project small.
    private func isApart(_ place: (x: Double, y: Double), from stroke: BrushStroke, in photo: Photo) -> Bool {
        guard let y = stroke.points.last, let x = stroke.points.dropLast().last else { return false }
        let long = Double(max(photo.width, photo.height, 1))
        return hypot((place.x - x) * Double(photo.width) / long, (place.y - y) * Double(photo.height) / long) > stroke.radius * 0.12
    }

    /// The object disappears when the stroke ends.
    private func paintRemoval(_ point: CGPoint, _ phase: CanvasView.PaintPhase, _ photo: Photo, _ model: AppModel) {
        let place = draft.original(x: point.x, y: point.y)
        switch phase {
        case .began:
            openRemoval = BrushStroke(radius: removalRadius, softness: 0)
            openRemoval?.add(x: place.x, y: place.y)
            render()
        case .moved:
            guard let stroke = openRemoval, isApart(place, from: stroke, in: photo) else { return }
            openRemoval?.add(x: place.x, y: place.y)
            render()
        case .ended:
            guard let stroke = openRemoval else { return }
            change(model) { $0.removals.append(stroke) }
            commit("Entfernen", model)
        }
    }

    /// Covers a spot or brings it back, or makes a place neutral gray.
    func pick(_ point: CGPoint, _ model: AppModel) {
        let place = draft.original(x: point.x, y: point.y), point = CGPoint(x: place.x, y: place.y)
        guard let photoID, let photo = model.photo, let engine = model.engine else { return }
        if tool == .whitePoint {
            guard let opened, let neutral = WhiteBalance.neutral(at: point.x, point.y, in: opened.unedited(draft)) else { NSSound.beep(); return }
            change(model) { ($0.temperature, $0.tint) = neutral }
            commit("Weißabgleich", model)
            tool = .none
            return
        }
        let long = Double(max(photo.width, photo.height)), scaleX = Double(photo.width) / long, scaleY = Double(photo.height) / long
        if let index = draft.spots.firstIndex(where: { hypot(($0.x - point.x) * scaleX, ($0.y - point.y) * scaleY) < $0.radius * 1.2 }) {
            change(model) { $0.spots.remove(at: index) }
        } else if let spot = engine.spot(in: photoID, x: point.x, y: point.y, radius: spotRadius) {
            change(model) { $0.spots.append(spot) }
        } else { NSSound.beep(); return }
        commit("Flecken", model)
    }

    func searchSpots(_ model: AppModel, onClothes: Bool = false) {
        guard let photoID, let engine = model.engine else { return }
        isSearchingSpots = true
        Task { [faces] in
            let found = onClothes ? await engine.suggestLint(for: photoID, faces: faces) : await engine.suggestSpots(for: photoID, faces: faces)
            isSearchingSpots = false
            guard self.photoID == photoID else { return }
            let new = found.filter { spot in !draft.spots.contains { hypot($0.x - spot.x, $0.y - spot.y) < $0.radius + spot.radius } }
            guard !new.isEmpty else { model.alert = .init(title: onClothes ? "Keine Fusseln gefunden." : "Keine Flecken gefunden."); return }
            change(model) { $0.spots += new }
            commit("Flecken", model)
            tool = .spots
        }
    }

    private func render() {
        guard let opened else { return }
        var shown = showsOriginal ? .neutral : draft
        if isUncropped { shown.crop = .full; shown.straighten = 0 }
        let settings = shown, lut = showsOriginal ? nil : lut?.prepared, aids = aids, faces = faces.filter(\.isMain).map(\.rect)
        let image = opened.render(shown, lut: lut, aids: aids), source = full ?? opened
        var visible = full?.render(shown, lut: lut, aids: aids) ?? image
        if let mask = paintedMask, showsMask ?? !mask.hasEffect { visible = Renderer.showing(mask, on: visible, base: source.unedited(shown), shown) }
        if let openRemoval, !showsOriginal { var mark = BrushMask(); mark.strokes = [openRemoval]; visible = Renderer.showing(mark, on: visible, base: source.unedited(shown), shown) }
        output = showsClipping ? Renderer.showingClipping(visible) : visible
        histogramTask?.cancel()
        histogramTask = Task {
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) {
                // Faces are known by their place in the uncropped photo.
                var framed = settings
                framed.crop = .full; framed.straighten = 0; framed.quarterTurns = 0; framed.isMirrored = false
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
    @State private var colorCommit: Task<Void, Never>?
    @State private var tone = \Grading.shadows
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
                slider("Weiß", \.whites)
                slider("Schwarz", \.blacks)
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
                LabeledContent("Weißabgleich") {
                    Menu("Vorgabe") {
                        Button("Wie aufgenommen") { setWhiteBalance(0, 0) }
                        if let kelvin = session.opened?.developed.temperature {
                            Divider()
                            ForEach(WhiteBalance.Light.allCases) { light in Button(light.title) { setWhiteBalance(WhiteBalance.temperature(for: light, chosenByCamera: kelvin), 0) } }
                        }
                    }
                    .fixedSize()
                    Toggle("Grau anklicken", systemImage: "eyedropper", isOn: tool(.whitePoint)).toggleStyle(.button).labelStyle(.iconOnly)
                        .help("Eine Stelle im Foto anklicken, die grau oder weiß sein soll")
                }
                slider("Temperatur", \.temperature)
                slider("Tönung", \.tint)
                slider("Dynamik", \.vibrance)
                slider("Sättigung", \.saturation)
                DisclosureGroup("Einzelne Farben") {
                    Picker("Farbe", selection: $band) { ForEach(HueBand.allCases, id: \.self) { Text($0.title).tag($0) } }
                    slider("Farbton", \.bands[band.rawValue].hue)
                    slider("Sättigung", \.bands[band.rawValue].saturation)
                    slider("Helligkeit", \.bands[band.rawValue].luminance)
                }
                DisclosureGroup("Farben nach Helligkeit") {
                    Picker("Bereich", selection: $tone) {
                        Text("Tiefen").tag(\Grading.shadows)
                        Text("Mitten").tag(\Grading.midtones)
                        Text("Lichter").tag(\Grading.highlights)
                    }
                    .pickerStyle(.segmented)
                    let color = session.draft.grading[keyPath: tone]
                    toneSlider("Farbton", \.hue, in: 0...360, swatch: Color(hue: color.hue / 360, saturation: 0.75, brightness: 0.9))
                    toneSlider("Stärke", \.strength, in: 0...100)
                    toneSlider("Helligkeit", \.luminance)
                }
            }
            Section("Details") {
                slider("Schärfen", \.sharpening, in: 0...100)
                slider("Entrauschen", \.noiseReduction, in: 0...100)
            }
            maskSection
            removalSection
            Section("Retusche") {
                if session.hasFaces {
                    LabeledContent("Alle Gesichter") {
                        Menu("Vorgabe") {
                            Button("Dezent") { retouch(.light) }
                            Button("Deutlich") { retouch(.strong) }
                            Divider()
                            Button("Zurücksetzen") { retouch(nil) }.disabled(!session.draft.needsFaces)
                        }
                        .fixedSize()
                    }
                    slider("Haut glätten", \.skinSmoothing, in: 0...100)
                    slider("Licht ausgleichen", \.retouch.dodgeBurn, in: 0...100).help("Gleicht helle und dunkle Stellen der Haut aus, ohne ihre Farbe zu ändern.")
                    slider("Glanz", \.retouch.shine, in: 0...100)
                    slider("Rötungen", \.retouch.redness, in: 0...100)
                    slider("Augenringe", \.retouch.darkCircles, in: 0...100)
                    slider("Augen aufhellen", \.eyeBrightness, in: 0...100)
                    slider("Augenweiß", \.retouch.eyeWhites, in: 0...100)
                    slider("Zähne aufhellen", \.teethWhitening, in: 0...100)
                    DisclosureGroup("Falten und Hals") {
                        slider("Stirnfalten", \.retouch.foreheadLines, in: 0...100)
                        slider("Zornesfalte", \.retouch.frownLines, in: 0...100)
                        slider("Lachfalten", \.retouch.eyeLines, in: 0...100)
                        slider("Halsfalten", \.retouch.neckLines, in: 0...100)
                        slider("Hals angleichen", \.retouch.neckTone, in: 0...100).help("Gleicht die Farbe des Halses an das Gesicht an.")
                        slider("Kinnlinie", \.retouch.jawLine, in: 0...100).help("Vertieft den Schatten unter dem Kinn. Die Form des Gesichts bleibt, wie sie ist.")
                    }
                    DisclosureGroup("Haare, Brille und Kleidung") {
                        slider("Fliegende Haare", \.retouch.flyawayHair, in: 0...100).help("Entfernt einzelne Haare neben dem Kopf. Das geht nur vor ruhigem Hintergrund.")
                        slider("Brillenreflexe", \.retouch.glassesGlare, in: 0...100).help("Nimmt den hellen Schleier zurück. Ist das Auge ganz überstrahlt, hilft nur ein anderes Foto.")
                        slider("Kleidung glätten", \.retouch.clothes, in: 0...100).help("Mildert Falten in der Kleidung aller Personen.")
                        Button(session.isSearchingSpots ? "Wird gesucht …" : "Fusseln suchen") { session.searchSpots(model, onClothes: true) }.disabled(session.isSearchingSpots)
                    }
                    Button(session.isSearchingSpots ? "Flecken werden gesucht …" : "Flecken im Gesicht suchen") { session.searchSpots(model) }.disabled(session.isSearchingSpots)
                }
                @Bindable var session = session
                Toggle("Flecken anklicken", isOn: tool(.spots))
                    .help("Ein Klick verdeckt einen Fleck, ein Klick auf einen Kreis nimmt ihn wieder zurück.")
                if session.tool == .spots { LabeledContent("Größe") { Slider(value: $session.spotRadius, in: 0.002...0.03).labelsHidden() } }
                if !session.draft.spots.isEmpty {
                    LabeledContent(session.draft.spots.count == 1 ? "1 Fleck verdeckt" : "\(session.draft.spots.count) Flecken verdeckt") {
                        Button("Zurücknehmen") { session.change(model) { $0.spots = [] }; session.commit("Flecken", model) }
                    }
                }
            }
            Section("Motiv und Hintergrund") {
                if session.hasNoSubject { Text("Kein Motiv gefunden").foregroundStyle(.secondary) }
                Picker("Hintergrund", selection: backdropKind) {
                    Text("Original").tag(BackdropKind.original)
                    Text("Farbe").tag(BackdropKind.color)
                    if session.draft.backdrop?.image != nil { Text("Bild").tag(BackdropKind.picture) }
                    Divider()
                    Text(session.draft.backdrop?.image == nil ? "Bild wählen …" : "Anderes Bild wählen …").tag(BackdropKind.choose)
                }
                if let backdrop = session.draft.backdrop {
                    if backdrop.image == nil { ColorPicker("Farbe", selection: backdropColor, supportsOpacity: false) }
                    slider("Schatten", \.backdropShadow, in: 0...100, neutral: 40)
                }
                slider("Motiv aufhellen", \.subjectExposure, in: -2...2, digits: 2)
                slider("Hintergrund aufhellen", \.backgroundExposure, in: -2...2, digits: 2)
                slider("Hintergrund unscharf", \.backgroundBlur, in: 0...100)
                slider("Sättigung im Hintergrund", \.backgroundSaturation)
            }
            skySection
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
                if model.data.faces[model.photoID ?? ""]?.contains(where: \.isMain) == true {
                    Menu("Auf Personen zuschneiden") {
                        ForEach(PortraitCrop.allCases) { crop in Button(crop.title) { if let id = model.photoID { model.reframe([id], portrait: crop) } } }
                    }
                    .fixedSize()
                    .disabled(model.isBlocked)
                }
                slider("Gerade richten", \.straighten, in: -15...15, digits: 1)
                Button("Automatisch gerade richten") { if let id = model.photoID { model.reframe([id], straightens: true) } }.disabled(model.isBlocked)
                LabeledContent("Drehen") {
                    Button("Nach links drehen", systemImage: "rotate.left") { reframe("Drehen") { $0.turn(clockwise: false) } }.help("Nach links drehen")
                    Button("Nach rechts drehen", systemImage: "rotate.right") { reframe("Drehen") { $0.turn(clockwise: true) } }.help("Nach rechts drehen")
                    Button("Spiegeln", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { reframe("Spiegeln") { $0.mirror() } }.help("Spiegeln")
                }
                .labelStyle(.iconOnly)
            }
            Section("Effekte") {
                slider("Vignette", \.vignette)
                slider("Körnung", \.grain, in: 0...100)
            }
        }
        .formStyle(.grouped)
        .disabled(session.opened == nil)
    }

    @ViewBuilder private var maskSection: some View {
        @Bindable var session = session
        Section("Gemalte Masken") {
            if let mask = session.mask {
                if session.draft.brushes.count > 1 {
                    Picker("Maske", selection: Binding { mask.id } set: { session.maskID = $0 }) {
                        ForEach(Array(session.draft.brushes.enumerated()), id: \.element.id) { Text("Maske \($0.offset + 1)").tag($0.element.id) }
                    }
                }
                Toggle("Auf dem Foto malen", isOn: tool(.brush))
                if session.tool == .brush {
                    Picker("Pinsel", selection: $session.erases) {
                        Text("Malen").tag(false)
                        Text("Radieren").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .help("Mit gedrückter Wahltaste wechselt der Pinsel kurz.")
                    LabeledContent("Größe") { Slider(value: $session.brushRadius, in: 0.005...0.25).labelsHidden() }
                    LabeledContent("Weiche Kante") { Slider(value: $session.brushSoftness, in: 0...1).labelsHidden() }
                    Toggle("Fläche rot zeigen", isOn: Binding { session.showsMask ?? !mask.hasEffect } set: { session.showsMask = $0 })
                }
                Toggle("Umkehren", isOn: Binding { mask.isInverted } set: { value in session.changeMask(model) { $0.isInverted = value }; session.commit("Maske umkehren", model) })
                    .help("Wirkt überall außer auf der gemalten Fläche")
                maskSlider("Belichtung", \.exposure, in: -3...3, digits: 2)
                maskSlider("Kontrast", \.contrast)
                maskSlider("Temperatur", \.temperature)
                maskSlider("Sättigung", \.saturation)
                HStack {
                    Button("Neue Maske") { session.addMask(model) }
                    Button("Maske löschen") { session.removeMask(model) }
                }
            } else {
                Button("Maske malen") { session.addMask(model) }.help("Eine Fläche ausmalen und nur dort ändern")
            }
        }
    }

    @ViewBuilder private var skySection: some View {
        if session.draft.backdrop == nil {
            Section("Himmel") {
                if model.has(.sky) || session.draft.needsSky {
                    if session.hasNoSky { Text(model.has(.sky) ? "Kein Himmel gefunden" : "Die Himmelserkennung fehlt auf diesem Mac.").foregroundStyle(.secondary) }
                    slider("Belichtung", \.skyExposure, in: -2...2, digits: 2)
                    slider("Kontrast", \.skyContrast)
                    slider("Temperatur", \.skyTemperature)
                    slider("Sättigung", \.skySaturation)
                }
                if !model.has(.sky) {
                    Button("Himmelserkennung laden") { model.install(.sky) }.disabled(model.isBlocked)
                        .help("Einmalig 2,5 MB von huggingface.co. Deine Fotos bleiben auf dem Mac.")
                }
            }
        }
    }

    @ViewBuilder private var removalSection: some View {
        @Bindable var session = session
        Section("Gegenstände entfernen") {
            Toggle("Auf dem Foto ausmalen", isOn: tool(.removal))
                .help("Male den Gegenstand mit seinem Schatten aus. Die Stelle wird mit passenden Teilen des Fotos gefüllt.")
            if session.tool == .removal { LabeledContent("Größe") { Slider(value: $session.removalRadius, in: 0.003...0.12).labelsHidden() } }
            if !session.draft.removals.isEmpty {
                LabeledContent("Entfernte Stellen") {
                    Button("Zurücknehmen") { session.change(model) { $0.removals = [] }; session.commit("Entfernen", model) }
                }
            }
            if !model.has(.inpainting) {
                Button("Modell für schwierige Stellen laden …") { model.install(.inpainting) }.disabled(model.isBlocked)
                    .help("Einmalig 217 MB von huggingface.co. Danach gelingen auch große Flächen und Stellen mit vielen Kanten. Deine Fotos bleiben auf dem Mac.")
            }
        }
    }

    private func maskSlider(_ title: String, _ path: WritableKeyPath<BrushMask, Double>, in range: ClosedRange<Double> = -100...100, digits: Int = 0) -> some View {
        AdjustmentSlider(title: title, range: range, neutral: 0, digits: digits,
                         value: Binding { session.mask?[keyPath: path] ?? 0 } set: { value in session.changeMask(model) { $0[keyPath: path] = value } }) {
            session.commit("Maske", model)
        }
    }

    private func toneSlider(_ title: String, _ path: WritableKeyPath<ToneColor, Double>, in range: ClosedRange<Double> = -100...100, swatch: Color? = nil) -> some View {
        AdjustmentSlider(title: title, range: range, neutral: 0, digits: 0, swatch: swatch,
                         value: Binding { session.draft.grading[keyPath: tone][keyPath: path] } set: { value in session.change(model) { $0.grading[keyPath: tone][keyPath: path] = value } }) {
            session.commit(title, model)
        }
    }

    private func tool(_ tool: EditSession.Tool) -> Binding<Bool> { Binding { session.tool == tool } set: { session.tool = $0 ? tool : .none } }

    private func setWhiteBalance(_ temperature: Double, _ tint: Double) {
        session.change(model) { ($0.temperature, $0.tint) = (temperature, tint) }
        session.commit("Weißabgleich", model)
    }

    private func reframe(_ label: String, _ body: (inout Adjustments) -> Void) {
        session.change(model, body)
        session.commit(label, model)
    }

    /// Size of the photo as it is turned.
    private var size: (width: Int, height: Int)? {
        model.photo.flatMap { photo in photo.height > 0 && photo.width > 0 ? session.draft.isOnItsSide ? (photo.height, photo.width) : (photo.width, photo.height) : nil }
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

    private func retouch(_ amount: Retouch.Amount?) {
        session.change(model) { a in
            if let amount { a = a.retouched(amount) } else { a = a.taking([.retouch], from: .neutral) }
        }
        session.commit("Retusche", model)
    }

    private enum BackdropKind { case original, color, picture, choose }
    private var backdropKind: Binding<BackdropKind> {
        Binding { session.draft.backdrop.map { $0.image == nil ? .color : .picture } ?? .original } set: { kind in
            var new = session.draft.backdrop ?? Backdrop()
            switch kind {
            case .original: session.change(model) { $0.backdrop = nil }
            case .color: new.image = nil; session.change(model) { $0.backdrop = new }
            case .picture: return
            case .choose:
                guard let name = model.importBackdrop() else { return }
                new.image = name
                session.change(model) { $0.backdrop = new }
            }
            session.commit("Hintergrund", model)
        }
    }

    private var backdropColor: Binding<Color> {
        Binding { session.draft.backdrop.map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) } ?? .gray } set: { color in
            guard let parts = NSColor(color).usingColorSpace(.sRGB) else { return }
            session.change(model) { $0.backdrop?.red = parts.redComponent; $0.backdrop?.green = parts.greenComponent; $0.backdrop?.blue = parts.blueComponent }
            colorCommit?.cancel()
            // The color panel sends every step of a drag. One of them is enough for undo.
            colorCommit = Task { if (try? await Task.sleep(for: .milliseconds(500))) != nil { session.commit("Hintergrund", model) } }
        }
    }

    /// Frames are centered on the subject at first and can then be moved.
    private var cropShape: Binding<SocialCrop?> {
        Binding {
            guard session.draft.crop != .full, let size else { return nil }
            let aspect = session.draft.crop.width * Double(size.width) / (session.draft.crop.height * Double(size.height))
            return SocialCrop.allCases.first { abs($0.aspect - aspect) < 0.01 }
        } set: { shape in
            guard let photo = model.photo, let size else { return }
            let scores = model.data.scores[photo.id], focus = session.draft.turned(x: scores?.focusX ?? 0.5, y: scores?.focusY ?? 0.5)
            session.change(model) {
                $0.crop = shape?.rect(width: size.width, height: size.height, focusX: focus.x, focusY: focus.y) ?? .full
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
    /// The color a slider stands for.
    var swatch: Color?
    @Binding var value: Double
    let commit: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                if let swatch { Circle().fill(swatch).frame(width: 12, height: 12).accessibilityHidden(true) }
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
