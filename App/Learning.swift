import Engine
import SwiftUI
import UniformTypeIdentifiers

/// What was learned from the user's own work. Stays on this Mac and applies to all projects.
struct Learned {
    var taste = ProfileStore.standard.loadTaste()
    var style = ProfileStore.standard.loadStyle()
    /// Own decisions since the last time something was learned.
    var newDecisions = 0
    var hasNewEdits = false
    var task: Task<Void, Never>?

    var weights: ScoreWeights? { taste.result?.weights }

    var tasteStatus: String {
        guard let result = taste.result else { return "\(taste.series.count) von \(Taste.minimumSeries) nötigen Serien" }
        guard result.weights != nil else { return "Die Standardbewertung passt schon" }
        let percent = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(0))
        return "Trifft \(result.accuracy.formatted(percent)) statt \(result.standardAccuracy.formatted(percent)) deiner Entscheidungen"
    }
    var styleStatus: String {
        let count = style.examples.count == 1 ? "1 Bearbeitung" : "\(style.examples.count) Bearbeitungen"
        return style.isUsable ? "Bereit, aus \(count)" : style.examples.count < 10 ? "\(style.examples.count) von 10 nötigen Bearbeitungen" : "Noch kein klarer Stil in \(count)"
    }
}

extension AppModel {
    private var learns: Bool { UserDefaults.standard.object(forKey: "learns") == nil || UserDefaults.standard.bool(forKey: "learns") }

    /// Also catches up on what was decided before the project was closed.
    func startLearning() {
        (learned.newDecisions, learned.hasNewEdits) = (.max / 2, true)
        scheduleLearning()
    }

    func noteForLearning(_ decisions: [Decision], _ edits: [Edit]) {
        learned.newDecisions += decisions.count(where: \.byUser)
        if edits.contains(where: \.finished) { learned.hasNewEdits = true }
        if learned.newDecisions >= 25 || learned.hasNewEdits { scheduleLearning() }
    }

    /// Learns in a pause, never while the user is busy.
    private func scheduleLearning() {
        learned.task?.cancel()
        guard learns, let engine else { return }
        learned.task = Task {
            repeat {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            } while isWorking
            guard self.engine === engine else { return }
            await learn(from: engine, project: data.info.id)
        }
    }

    private func learn(from engine: ProjectEngine, project: String) async {
        let (learnsTaste, learnsStyle) = (learned.newDecisions >= 25, learned.hasNewEdits)
        let taste = learned.taste, style = learned.style
        let result = await Task.detached(priority: .background) { () -> (Taste?, Style?) in
            var newTaste: Taste?, newStyle: Style?
            if learnsTaste, let series = try? engine.tasteSeries() { var next = taste; next.update(project: project, with: series); newTaste = next }
            if learnsStyle, let examples = try? await engine.styleExamples() { var next = style; next.update(project: project, with: examples); newStyle = next }
            return (newTaste, newStyle)
        }.value
        guard !Task.isCancelled, learns else { return }
        if let taste = result.0 { learned.taste = taste; learned.newDecisions = 0; try? ProfileStore.standard.save(taste) }
        if let style = result.1 { learned.style = style; learned.hasNewEdits = false; try? ProfileStore.standard.save(style) }
    }

    func resetLearning() {
        learned.task?.cancel()
        attempt("Das Gelernte konnte nicht gelöscht werden.") { try ProfileStore.standard.reset() }
        learned = Learned()
    }

    private static let styleType = UTType(filenameExtension: "iqstyle") ?? .json

    func exportStyle() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Mein Stil.iqstyle"
        panel.allowedContentTypes = [Self.styleType]
        panel.message = "Enthält Reglerwerte und Bildmerkmale, aber keine Fotos."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt("Der Stil konnte nicht gesichert werden.") { try ProfileStore.write(learned.style, to: url) }
    }

    func importStyle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.styleType, .json]
        panel.prompt = "Stil importieren"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt("Der Stil konnte nicht importiert werden.") {
            learned.style.merge(try ProfileStore.readStyle(from: url))
            try ProfileStore.standard.save(learned.style)
        }
    }

    /// Learns from photos that were edited elsewhere, by comparing them with their originals in this project.
    func learnFromExports() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Fotos vergleichen"
        panel.message = "Ordner mit fertigen Fotos wählen, deren Originale in diesem Projekt sind."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        run("Fertige Fotos werden verglichen") { engine in
            let report = self.report()
            let found = try await engine.learnFromExports(in: folder, mode: self.powerMode) { report($0, $1) }
            guard !found.examples.isEmpty else {
                self.alert = Alert(title: "Zu keinem Foto wurde ein Original gefunden.", text: found.fileCount == 0 ? "In dem Ordner sind keine anderen Fotos als im Projekt." : "Verglichen werden Dateiname, Aufnahmezeit und Bildinhalt.")
                return
            }
            var style = self.learned.style
            let project = self.data.info.id + "-exports"
            style = await Task.detached(priority: .userInitiated) { [style] in var style = style; style.update(project: project, with: found.examples); return style }.value
            try ProfileStore.standard.save(style)
            self.learned.style = style
            self.alert = Alert(title: "\(found.examples.count) von \(found.fileCount) Fotos wurden erkannt.", text: "Eigener Stil: \(self.learned.styleStatus)")
        }
    }

    // MARK: Look

    /// Automatic correction plus the learned style. Finished photos stay as they are.
    func applyStyle(_ ids: [String]) {
        let ids = ids.filter { !edit($0).finished }, style = learned.style
        run("Fotos werden bearbeitet", total: ids.count) { engine in
            let report = self.report()
            let edits = try await engine.applyStyle(style, to: ids, mode: self.powerMode) { report($0, ids.count) }
            try Task.checkCancellation()
            self.save("Eigener Stil", edits: edits)
        }
    }

    /// Photos of the same scene that may be changed: not rejected and not finished.
    var sceneToMatch: [String] {
        guard let photoID else { return [] }
        return ProjectEngine.scene(of: photoID, in: data).filter { decision($0).verdict != .reject && !edit($0).finished }
    }

    func matchScene() {
        guard let photoID else { return }
        let ids = sceneToMatch
        run("Szene wird angeglichen", total: ids.count + 1) { engine in
            let report = self.report()
            let edits = try await engine.matchScene(ids, to: photoID, mode: self.powerMode) { report($0, ids.count + 1) }
            try Task.checkCancellation()
            self.save("Szene angleichen", edits: edits)
            self.alert = Alert(title: edits.count == 1 ? "1 Foto wurde angeglichen." : "\(edits.count) Fotos wurden angeglichen.")
        }
    }

    func importReference() {
        guard let photoID, let engine else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Farben übernehmen"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        attempt("Die Farben konnten nicht übernommen werden.") {
            let record = try engine.importReference(file, for: photoID)
            refresh()
            var adjustments = edit(photoID).adjustments
            (adjustments.lutID, adjustments.lutStrength) = (record.id, 100)
            saveEdit("Farben übernehmen", adjustments, for: photoID)
        }
    }

    func setRetouch(_ percent: Double, _ person: Person) {
        var person = person
        person.retouch = percent >= 99.5 ? nil : percent.rounded()
        savePeople("Retusche", people: [person])
    }

    // MARK: Captions

    func writeCaptions(_ ids: [String]) {
        run("Bildtexte werden vorgeschlagen", total: ids.count) { engine in
            let report = self.report()
            try await engine.writeCaptions(ids) { report($0, ids.count) }
            self.refresh()
            if ids.count == 1, self.data.captions[ids[0]] == nil { self.alert = Alert(title: "Auf diesem Foto wurde nichts Beschreibbares erkannt.") }
        }
    }

    func save(_ caption: Caption) {
        attempt("Der Bildtext konnte nicht gespeichert werden.") { try engine?.store.save([caption]) }
        refresh()
    }
}
