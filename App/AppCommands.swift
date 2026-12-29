import Engine
import SwiftUI

struct AppCommands: Commands {
    let model: AppModel

    /// Plain keys must not fire while a sheet, an alert or a text field is in use.
    private var canUseKeys: Bool { model.photoID != nil && (model.mode == .cull || model.mode == .edit) && !model.isSearching && model.sheet == nil && model.alert == nil }

    private var current: Set<String> { model.photoID.map { [$0] } ?? [] }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Nach Updates suchen …") { Task { await model.checkForUpdates() } }.disabled(model.isUpdating)
        }
        CommandGroup(replacing: .newItem) {
            Button("Neues Projekt …") { model.createProject() }.keyboardShortcut("n")
            Button("Projekt öffnen …") { model.chooseProject() }.keyboardShortcut("o")
            Button("Projekt schließen") { model.close() }.disabled(model.engine == nil)
            Divider()
            Button("Projektdatei sichern") { model.saveProjectFile() }.keyboardShortcut("s").disabled(model.engine == nil)
            Button("Projektdatei sichern unter …") { model.saveProjectFile(asNew: true) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.engine == nil)
            Button("Projektdetails …") { model.sheet = .details }.disabled(model.engine == nil)
            Divider()
            Button("Fotos hinzufügen …") { model.chooseFolders() }.keyboardShortcut("i").disabled(model.engine == nil)
            Button("Von Karte kopieren …") { model.sheet = .copyCard }.keyboardShortcut("i", modifiers: [.command, .shift]).disabled(model.engine == nil)
            Toggle("Auf neue Fotos warten", isOn: Binding { model.isWatching } set: { model.watch($0) }).disabled(model.engine == nil || model.tether != nil)
            if model.tether == nil { Button("Kamera verbinden …") { model.sheet = .camera }.disabled(model.engine == nil) }
            else { Button("Kamera trennen") { model.disconnectCamera() } }
            Button("Auslösen") { model.triggerCamera() }.keyboardShortcut("t").disabled(model.tether?.state != .ready || model.tether?.canTrigger != true)
            Button("Verschobenen Ordner suchen …") { model.relinkMissingSource() }.disabled(model.missingSources.isEmpty)
            Divider()
            Button("Gesichtsdaten löschen …") { model.deletePeople() }.disabled(!model.data.info.recognizesPeople || model.isWorking)
            Button("Abgelehnte Fotos in den Papierkorb legen …") { model.trashRejected() }.disabled(model.rejected.isEmpty || model.isWorking)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(model.data.undoLabel.map { "\($0) widerrufen" } ?? "Widerrufen") { model.undo() }
                .keyboardShortcut("z").disabled(model.data.undoLabel == nil)
            Button(model.data.redoLabel.map { "\($0) wiederholen" } ?? "Wiederholen") { model.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(model.data.redoLabel == nil)
        }
        CommandGroup(before: .sidebar) {
            ForEach(Array(AppModel.Mode.allCases.enumerated()), id: \.element) { index, mode in
                Button(mode.rawValue) { model.mode = mode }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)"))).disabled(model.engine == nil)
            }
            Divider()
        }
        CommandMenu("Foto") {
            Group {
                Button("Vorheriges Foto") { model.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
                Button("Nächstes Foto") { model.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
                Divider()
                Button("Behalten") { model.decide(.keep) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("Ablehnen") { model.decide(.reject) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("Serie bestätigen") { model.confirmSeries() }.keyboardShortcut(.return, modifiers: [])
                Menu("Sterne") {
                    ForEach(1...5, id: \.self) { stars in
                        Button("\(stars)") { model.rate(stars) }.keyboardShortcut(KeyEquivalent(Character("\(stars)")), modifiers: [])
                    }
                }
                Menu("Farbmarke") {
                    ForEach(Array(ColorLabel.allCases.enumerated()), id: \.element) { index, color in
                        let button = Button(color.title) { if let id = model.photoID { model.mark(color, for: [id]) } }
                        if index < 4 { button.keyboardShortcut(KeyEquivalent(Character("\(index + 6)")), modifiers: []) } else { button }
                    }
                }
                Divider()
                Button("Lupe") { model.toggleLoupe() }.keyboardShortcut("z", modifiers: [])
                Button("Vergleichen") { model.cycleComparison() }.keyboardShortcut("c", modifiers: []).disabled(model.mode != .cull)
            }
            .disabled(!canUseKeys)
            Divider()
            Button("Auswählen und bearbeiten …") { model.sheet = .automatic }.disabled(!model.canAutoCull || model.isBlocked)
            Button("Licht und Farbe automatisch") { if let id = model.photoID { model.autoCorrect([id]) } }
                .keyboardShortcut("u").disabled(model.photoID == nil || model.isBlocked)
            Button("Alle behaltenen Fotos automatisch korrigieren") { model.autoCorrect(model.kept) }.disabled(model.kept.isEmpty || model.isBlocked)
            Button("Alle behaltenen Fotos im eigenen Stil bearbeiten") { model.applyStyle(model.kept) }
                .disabled(!model.learned.style.isUsable || model.kept.isEmpty || model.isBlocked)
            Button("Stil aus fertigen Fotos lernen …") { model.learnFromExports() }.disabled(model.data.scores.isEmpty || model.isBlocked)
                .help("Vergleicht exportierte Fotos mit ihren Originalen in diesem Projekt")
            Button("Szene an dieses Foto angleichen") { model.matchScene() }.disabled(model.sceneToMatch.isEmpty || model.isBlocked)
            Button("Bildtexte für behaltene Fotos vorschlagen") { model.writeCaptions(model.kept) }.disabled(model.kept.isEmpty || model.isBlocked)
            Divider()
            Group {
                Button("Look kopieren") { model.copyLook() }.keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Look einfügen") { model.pasteLook() }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(model.copiedLook == nil)
                Button("Ausgewählte Einstellungen einfügen …") { model.sheet = .pasteParts }.disabled(model.copiedLook == nil)
                Button("Look auf ganze Gruppe anwenden") { model.applyLookToGroup() }
                Divider()
                Button("Automatisch gerade richten") { model.reframe(current, straightens: true) }.disabled(model.isBlocked)
                Menu("Auf Personen zuschneiden") { ForEach(PortraitCrop.allCases) { crop in Button(crop.title) { model.reframe(current, portrait: crop) } } }.disabled(model.isBlocked)
                Button("Nach links drehen") { model.turn(current, clockwise: false) }.keyboardShortcut("[", modifiers: .command)
                Button("Nach rechts drehen") { model.turn(current, clockwise: true) }.keyboardShortcut("]", modifiers: .command)
                Button("Spiegeln") { model.mirror(current) }
                Divider()
                Button("Virtuelle Kopie anlegen") { model.addCopies(of: current) }.keyboardShortcut("d")
                Button("Virtuelle Kopie löschen …") { model.removeCopies(current) }.disabled(model.photo?.copyOf == nil)
            }
            .disabled(model.photoID == nil)
        }
    }
}

extension AppModel {
    /// Zooms straight to the most important face, or to the subject.
    func toggleLoupe() {
        guard !viewport.isZoomed, let photoID else { viewport = Viewport(); return }
        let scores = data.scores[photoID]
        show(subjects[photoID].flatMap(\.self) ?? UnitRect(x: scores?.focusX ?? 0.5, y: scores?.focusY ?? 0.5, width: 0, height: 0))
    }
    /// - Parameter subject: where it is in the photo as it was taken.
    func show(_ subject: UnitRect) {
        let subject = photoID.map { edit($0).adjustments.turned(subject) } ?? subject
        viewport = Viewport(scale: .actualPixels, center: CGPoint(x: subject.midX, y: subject.midY))
    }
    static let comparisons = [1, 2, 4, 9, 16]
    func cycleComparison() { compareCount = Self.comparisons.first { $0 > compareCount } ?? 1 }
}
