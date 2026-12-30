import AppKit
import Engine
import SwiftUI
import UpdateKit
import UniformTypeIdentifiers

struct PersonSummary: Identifiable, Hashable {
    var person: Person
    /// The best face, used as the picture of the person.
    var cover: Face
    var photoIDs: [String]
    var id: String { person.id }
}

@MainActor @Observable
final class AppModel {
    enum Mode: String, CaseIterable { case gallery = "Galerie", cull = "Auswahl", people = "Personen", edit = "Bearbeiten", export = "Export" }
    enum GroupingView: String, CaseIterable { case series = "Serien", similar = "Ähnliche", duplicates = "Duplikate", scenes = "Szenen", moments = "Momente" }
    enum Filter: String, CaseIterable { case all = "Alle Fotos", undecided = "Offen", keep = "Behalten", reject = "Abgelehnt", starred = "Mit Sternen", highlights = "Highlights", warned = "Mit Warnung", picked = "Vom Kunden gewählt"
        case red = "Rot", yellow = "Gelb", green = "Grün", blue = "Blau", purple = "Violett"
        var color: ColorLabel? {
            switch self { case .red: .red; case .yellow: .yellow; case .green: .green; case .blue: .blue; case .purple: .purple; default: nil }
        }
    }
    /// What a click in the gallery does.
    enum ClickAction: Hashable { case open, verdict(Verdict), stars(Int), color(ColorLabel) }
    enum Order: String, CaseIterable { case date = "Nach Datum", score = "Beste zuerst" }
    enum Sheet: Identifiable { case autoCull, automatic, camera, copyCard, details, pasteParts, savePreset; var id: Self { self } }
    /// Limits the photos to one person, shown inside the search field.
    struct PersonToken: Identifiable, Hashable { var id: String; var name: String }
    struct Job { var label: String; var done = 0; var total = 0 }
    struct Alert {
        struct Action { var label: String; var role: ButtonRole?; var run: @MainActor () -> Void }
        var title: String
        var text: String?
        var action: Action?
        var cancelLabel = "Abbrechen"
    }

    private(set) var engine: ProjectEngine?
    private(set) var data = ProjectStore.Snapshot()
    private(set) var photos: [String: Photo] = [:]
    private(set) var groups: [PhotoGroup] = []
    /// What was recognized in the groups of the grouping by moments.
    private(set) var moments: [PhotoGroup.ID: Moment] = [:]
    @ObservationIgnored private var momentGroups: [PhotoGroup] = []
    @ObservationIgnored private(set) var momentSections: [MomentSection] = []
    /// Flaws of photos without a better alternative.
    private(set) var warnings: [String: PhotoWarning] = [:]
    /// Where the subject is in photos without faces, `.some(nil)` if there is none.
    private(set) var subjects: [String: UnitRect?] = [:]
    private var summaries: [PersonSummary] = []
    /// With several shoots in one project, a time alone is ambiguous.
    private(set) var spansSeveralDays = false
    let thumbnails = ImageCache()

    var mode = Mode.gallery { didSet { viewport = Viewport() } }
    var grouping = GroupingView.series { didSet { updateGroups() } }
    var filter = Filter.all { didSet { updateGroups() } }
    var search = "" { didSet { if search != oldValue { updateGroups() } } }
    var searchTokens: [PersonToken] = [] { didSet { if searchTokens != oldValue { updateGroups() } } }
    /// With several people: photos with at least one of them instead of all together.
    var matchesAnyPerson = false { didSet { updateGroups() } }
    var clickAction = ClickAction.open
    /// While text is typed, single keys must not trigger commands.
    var isSearching = false
    /// Photos that match search and filter, for the gallery.
    private(set) var visible: [String] = []
    var order = Order.date { didSet { updateGroups() } }
    /// Photos picked in the gallery; `nil` while a click opens a photo.
    var selection: Set<String>?
    /// Selection in the people view; `nil` shows everyone.
    var personID: String?
    var groupID: String? { didSet { if groupID != oldValue { selectFirstPhotoIfNeeded() } } }
    var photoID: String?
    var compareCount = 1
    var viewport = Viewport()
    var sheet: Sheet?
    var alert: Alert?
    private(set) var job: Job?
    private(set) var isUpdating = false
    private(set) var copiedLook: Adjustments?
    private(set) var presets = PresetStore.standard.load()
    var learned = Learned()
    var sharing = Sharing()
    var sites = Sites()
    private var watcher: FolderWatcher?
    private(set) var tether: Tether?
    @ObservationIgnored private var isTakingArrivals = false
    @ObservationIgnored private var arrivesAgain = false
    private var task: Task<Void, Never>?
    private var isAnalyzing = false
    @ObservationIgnored private var resumesAnalysis = false
    @ObservationIgnored private var lastRefresh = ContinuousClock.now

    var powerMode: PowerMode { UserDefaults.standard.string(forKey: "powerMode").flatMap(PowerMode.init) ?? .auto }

    // MARK: Projects

    private(set) var recentProjects: [URL] = (UserDefaults.standard.stringArray(forKey: "recentProjects") ?? [])
        .filter { FileManager.default.fileExists(atPath: $0) }.map { URL(filePath: $0) }

    private func open(_ store: ProjectStore) { open(ProjectEngine(store: store)) }

    private func open(_ engine: ProjectEngine) {
        close()
        let store = engine.store
        self.engine = engine
        thumbnails.store = engine.previews
        recentProjects = [store.url] + recentProjects.filter { $0.path != store.url.path }
        UserDefaults.standard.set(recentProjects.prefix(10).map(\.path), forKey: "recentProjects")
        refresh()
        process()
        startLearning()
        Task { await receiveFromSites() }
    }

    func close() {
        stopSharing()
        disconnectCamera()
        (watcher, isTakingArrivals, arrivesAgain) = (nil, false, false)
        learned.task?.cancel()
        // Keeps the project file up to date. If its disk is missing, the project itself still has everything.
        if let engine, let path = data.info.filePath { try? engine.saveProjectFile(to: URL(filePath: path)) }
        task?.cancel()
        task = nil
        job = nil
        resumesAnalysis = false
        engine = nil
        data = .init(); photos = [:]; groups = []; summaries = []; visible = []
        moments = [:]; momentGroups = []; momentSections = []; warnings = [:]; subjects = [:]
        groupID = nil; photoID = nil; personID = nil
        search = ""; searchTokens = []; matchesAnyPerson = false
        mode = .gallery
        selection = nil; clickAction = .open
        thumbnails.clear()
    }

    @discardableResult
    func createProject(suggestedName: String = "Neues Projekt") -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [Self.projectType]
        panel.prompt = "Projekt anlegen"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return attempt("Das Projekt konnte nicht angelegt werden.") { open(try .create(at: url)) }
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Projekt öffnen"
        if panel.runModal() == .OK, let url = panel.url { openAny(url) }
    }

    /// Opens a project folder or a portable project file.
    func openAny(_ url: URL) {
        if url.pathExtension.lowercased() == AppInfo.fileExtension { openProjectFile(url) } else { openProject(url) }
    }

    private func openProjectFile(_ url: URL) {
        attempt("Die Projektdatei konnte nicht geöffnet werden.") {
            let file = try ProjectFile(contentsOf: url)
            // The project may still be where it was, or next to its file.
            let folder = "\(file.name).\(AppInfo.projectExtension)"
            for candidate in [URL(filePath: file.projectPath), url.deletingLastPathComponent().appending(path: folder)]
            where ProjectStore.projectID(at: candidate) == file.info.id { return openProject(candidate) }

            guard let target = chooseRestoreTarget(folder, in: url.deletingLastPathComponent()) else { return }
            open(try ProjectEngine.restore(file, from: url, to: target))
        }
    }

    private func chooseRestoreTarget(_ name: String, in folder: URL?) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let folder { panel.directoryURL = folder }
        panel.allowedContentTypes = [Self.projectType]
        panel.message = "Das Projekt wird aus der Projektdatei wiederhergestellt. Wo soll es liegen?"
        panel.prompt = "Projekt wiederherstellen"
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Restores a project whose file does not stay where it is now.
    func restoreProject(from url: URL, name: String) throws {
        let file = try ProjectFile(contentsOf: url)
        guard let target = chooseRestoreTarget("\(name).\(AppInfo.projectExtension)", in: nil) else { return }
        let restored = try ProjectEngine.restore(file, from: url, to: target)
        var info = try restored.store.snapshot().info
        info.filePath = nil
        try restored.store.update(info)
        open(restored)
    }

    private static let projectType = UTType(exportedAs: "io.github.niklaskoskowski.framiq.project", conformingTo: .package)
    private static let fileType = UTType(exportedAs: "io.github.niklaskoskowski.framiq.projectfile", conformingTo: .json)

    /// Writes the project file, asking for a place the first time.
    func saveProjectFile(asNew: Bool = false) {
        guard let engine else { return }
        var target = data.info.filePath.map { URL(filePath: $0) }
        if asNew || target == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(engine.store.url.deletingPathExtension().lastPathComponent).\(AppInfo.fileExtension)"
            panel.directoryURL = (target ?? engine.store.url).deletingLastPathComponent()
            panel.allowedContentTypes = [Self.fileType]
            panel.message = "Enthält Projektdetails, Auswahl und Bearbeitungen, aber keine Fotos und keine Personen."
            panel.prompt = "Projektdatei sichern"
            guard panel.runModal() == .OK else { return }
            target = panel.url
        }
        guard var target else { return }
        // Without its ending the file could not be opened by double-click.
        if target.pathExtension.lowercased() != AppInfo.fileExtension { target.appendPathExtension(AppInfo.fileExtension) }
        attempt("Die Projektdatei konnte nicht gesichert werden.") { try engine.saveProjectFile(to: target) }
        refresh()
    }

    func openProject(_ url: URL, force: Bool = false) {
        guard engine?.store.url.path != url.path else { return }
        do { open(try .open(at: url, force: force)) } catch let error as ProjectError {
            guard case .locked = error else { return show("Das Projekt konnte nicht geöffnet werden.", error) }
            alert = Alert(title: error.localizedDescription,
                          text: "Öffne es nur, wenn es dort geschlossen ist. Sonst können Änderungen verloren gehen.",
                          action: .init(label: "Trotzdem öffnen", role: .destructive) { self.openProject(url, force: true) })
        } catch { show("Das Projekt konnte nicht geöffnet werden.", error) }
    }

    // MARK: Adding photos

    @discardableResult
    func receive(_ urls: [URL]) -> Bool {
        if let project = urls.first(where: { [AppInfo.projectExtension, AppInfo.fileExtension].contains($0.pathExtension.lowercased()) }) { openAny(project); return true }
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        guard let first = folders.first else { return false }
        if engine == nil, !createProject(suggestedName: first.lastPathComponent) { return false }
        add(folders)
        return true
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Fotos hinzufügen"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ folders: [URL]) {
        run("Fotos werden eingelesen") { engine in
            for folder in folders { _ = try await Self.background { try engine.addFolder(folder) } }
            // Group by time right away, so the photos can be browsed while the analysis runs.
            try await Self.background { try engine.regroup() }
            self.refresh()
            try await self.analyze(engine)
        }
    }

    // MARK: Models

    private var installedModels = Set([LocalModel.inpainting, .sky].filter(\.isInstalled).map(\.id))
    func has(_ model: LocalModel) -> Bool { installedModels.contains(model.id) }

    func install(_ model: LocalModel) {
        run("Modell wird geladen", total: 100) { _ in
            let report = self.report()
            try await model.install { report(Int($0 * 100), 100) }
            self.installedModels.insert(model.id)
        }
    }

    // MARK: Waiting for new photos

    var isWatching: Bool { watcher != nil }

    /// Photos that arrive in the folders of the project are added by themselves, for example from a camera that saves there.
    func watch(_ isOn: Bool) {
        guard isOn else { watcher = nil; return }
        if data.sources.isEmpty {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.message = "In welchem Ordner kommen die neuen Fotos an?"
            panel.prompt = "Auf Fotos warten"
            guard panel.runModal() == .OK, let folder = panel.url, let engine else { return }
            guard attempt("Der Ordner konnte nicht geöffnet werden.", { _ = try engine.store.source(for: folder) }) else { return }
            refresh()
        }
        watcher = FolderWatcher(data.sources.values.map(\.url)) { [weak self] in Task { @MainActor in self?.takeArrivals() } }
        takeArrivals()
    }

    /// Photos taken with a connected camera come into the project at once.
    func connect(_ camera: any Camera, folder: URL) {
        guard let engine else { return }
        disconnectCamera()
        // A folder inside of a known one is watched already. As a folder of its own, its photos would appear twice.
        let path = folder.standardizedFileURL.path + "/"
        if !data.sources.values.contains(where: { path.hasPrefix($0.url.standardizedFileURL.path + "/") }) {
            guard attempt("Der Ordner konnte nicht geöffnet werden.", { _ = try engine.store.source(for: folder) }) else { return }
            refresh()
        }
        watch(true)
        tether = Tether(camera, folder: folder, accepts: { FileKind(url: URL(filePath: $0)) != nil }) { [weak self] ended, error in
            guard let self, tether === ended else { return }
            tether = nil
            show("Die Kamera ist nicht mehr verbunden.", error ?? CameraError.disconnected)
        }
    }

    func disconnectCamera() {
        guard let tether else { return }
        self.tether = nil
        tether.disconnect()
        watch(false)
    }

    func triggerCamera() {
        guard let tether, tether.state == .ready, tether.canTrigger else { return }
        Task { do { try await tether.trigger() } catch { show("Die Kamera hat nicht ausgelöst.", error) } }
    }

    private func takeArrivals() {
        // Everything that comes in while files are still being written belongs to the same round.
        guard isWatching, let engine, !isTakingArrivals else { arrivesAgain = isTakingArrivals; return }
        isTakingArrivals = true
        Task {
            let newest = data.photos.last?.id, follows = photoID == nil || photoID == newest || data.photos.isEmpty
            do {
                let arrived = try await engine.addArrivals()
                guard self.engine === engine else { return }
                if let last = arrived.last {
                    try await Self.background { try engine.regroup() }
                    refresh()
                    // Whoever looks at an older photo is not interrupted.
                    if follows, mode != .edit, let group = groups.first(where: { $0.photoIDs.contains(last.id) }) { groupID = group.id; photoID = last.id }
                    process()
                }
            } catch { watcher = nil; show("Neue Fotos konnten nicht hinzugefügt werden.", error) }
            isTakingArrivals = false
            if arrivesAgain { arrivesAgain = false; takeArrivals() }
        }
    }

    func copyCard(from card: URL, to folder: URL, backup: URL?) {
        run("Fotos werden kopiert") { engine in
            let failures = await engine.copyPhotos(from: card, to: folder, backup: backup, progress: self.report())
            try Task.checkCancellation()
            try await Self.background { _ = try engine.addFolder(folder); try engine.regroup() }
            self.refresh()
            self.showFailures("wurden nicht kopiert", failures.map { "\($0.name): \($0.message)" })
            try await self.analyze(engine)
        }
    }

    func process() { run("Fotos werden bewertet") { engine in try await self.analyze(engine) } }

    func retryFailures() {
        attempt("Die Fotos konnten nicht erneut geprüft werden.") { try engine?.store.retryFailures() }
        refresh()
        process()
    }

    private func analyze(_ engine: ProjectEngine) async throws {
        isAnalyzing = true
        defer { isAnalyzing = false }
        if !DevicePlan.stored.isMeasured {
            job = Job(label: "Prozessoren werden gemessen")
            await DevicePlan.measure().save()
        }
        job = Job(label: "Fotos werden bewertet")
        let total = data.photos.count - data.scores.count - Set(data.failures.map(\.photoID)).count
        try await engine.process(mode: powerMode) { _, remaining in
            Task { @MainActor in
                self.advanceJob(to: total - remaining, of: total)
                if self.lastRefresh.duration(to: .now) > .seconds(1) { self.refresh() }
            }
        }
        refresh()
        job = Job(label: "Bildinhalte werden erkannt")
        try await engine.readContents(mode: powerMode, progress: report())
        try Task.checkCancellation()
        refresh()
        if data.info.recognizesPeople { try await sortPeople(engine) }
    }

    var missingSources: [Source] { data.sources.values.filter { !FileManager.default.fileExists(atPath: $0.path) } }

    func relinkMissingSource() { if let source = missingSources.first { relink(source) } }

    /// The chosen folder may also be further up or down; the right one is found by its files.
    @discardableResult
    func relink(_ source: Source) -> Bool {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Wo liegt der Ordner „\(source.url.lastPathComponent)“ jetzt?"
        panel.prompt = "Ordner verwenden"
        guard panel.runModal() == .OK, let folder = panel.url, let engine else { return false }
        return attempt("Der Ordner konnte nicht verbunden werden.") {
            let status = try engine.relink(source, near: folder)
            try engine.store.retryFailures()
            refresh()
            process()
            if status.found < status.total { alert = Alert(title: "\(status.found) von \(status.total) Fotos wurden gefunden.") }
        }
    }

    // MARK: People

    /// People worth showing: named, or in at least two photos.
    var people: [PersonSummary] { summaries.filter { !$0.person.isHidden && ($0.person.name != nil || $0.photoIDs.count > 1) } }
    var hiddenPeople: [PersonSummary] { summaries.filter(\.person.isHidden) }
    /// Seen only once and not named.
    var rarePeople: [PersonSummary] { summaries.filter { !$0.person.isHidden && $0.person.name == nil && $0.photoIDs.count == 1 } }
    func summary(_ id: String?) -> PersonSummary? { id.flatMap { id in summaries.first { $0.id == id } } }

    private func updatePeople() {
        let photos = data.photos
        var faces: [String: [Face]] = [:], photoIDs: [String: [String]] = [:]
        for photo in photos {
            for face in data.faces[photo.id] ?? [] {
                guard let person = face.personID else { continue }
                faces[person, default: []].append(face)
                if photoIDs[person]?.last != photo.id { photoIDs[person, default: []].append(photo.id) }
            }
        }
        summaries = faces.compactMap { id, faces in
            guard let person = data.people[id], let cover = faces.max(by: { ($0.captureQuality ?? 0) < ($1.captureQuality ?? 0) }) else { return nil }
            return PersonSummary(person: person, cover: cover, photoIDs: photoIDs[id] ?? [])
        }.sorted { ($1.photoIDs.count, $0.id) < ($0.photoIDs.count, $1.id) }
        if summary(personID) == nil { personID = nil }
    }

    func turnOnPeople() {
        attempt("Personen konnten nicht eingeschaltet werden.") {
            data.info.recognizesPeople = true
            try engine?.store.update(data.info)
        }
        run("Personen werden erkannt") { engine in
            do { try await self.sortPeople(engine) } catch {
                // Without the model there is nothing to show, so offer to turn it on again.
                if !FaceModel.isInstalled { self.data.info.recognizesPeople = false; try engine.store.update(self.data.info) }
                throw error
            }
        }
    }

    private func sortPeople(_ engine: ProjectEngine) async throws {
        job = Job(label: FaceModel.isInstalled ? "Personen werden erkannt" : "Gesichtsmodell wird geladen")
        let report = report()
        try await engine.recognizePeople { done, total in
            Task { @MainActor in self.job?.label = "Personen werden erkannt" }
            report(done, total)
        }
        refresh()
    }

    func deletePeople() {
        alert = Alert(title: "Personen und Gesichtsdaten aus diesem Projekt löschen?", text: "Alle Namen und Zuordnungen gehen verloren. Die Fotos bleiben unverändert.",
                      action: .init(label: "Gesichtsdaten löschen", role: .destructive) {
            self.attempt("Die Gesichtsdaten konnten nicht vollständig gelöscht werden.") { try self.engine?.deletePeople() }
            self.personID = nil
            self.searchTokens = []
            self.refresh()
        })
    }

    func rename(_ person: Person, to text: String) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != person.name ?? "" else { return }
        if let other = summaries.first(where: { $0.id != person.id && $0.person.name?.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            alert = Alert(title: "„\(name)“ gibt es schon.", text: "Sind das dieselben Personen?",
                          action: .init(label: "Zusammenführen") { self.merge(person.id, into: other.id) })
            return
        }
        var person = person
        person.name = name.isEmpty ? nil : name
        savePeople("Name", people: [person])
    }

    func merge(_ id: String, into target: String) {
        guard id != target, var kept = data.people[target] else { return }
        kept.name = kept.name ?? data.people[id]?.name
        savePeople("Personen zusammenführen", people: [kept], tags: faces(of: id).map { PersonTag(faceID: $0.id, personID: target) })
        if personID == id { personID = target }
    }

    func setHidden(_ isHidden: Bool, _ person: Person) {
        var person = person
        person.isHidden = isHidden
        savePeople(isHidden ? "Person ausblenden" : "Person einblenden", people: [person])
        if isHidden { personID = nil }
    }

    func setMinimum(_ minimum: Int?, _ person: Person) {
        var person = person
        person.minimumKept = minimum
        savePeople("Mindestzahl", people: [person])
    }

    /// Takes one photo away from a person. The face becomes a new person of its own.
    func detach(_ photoID: String, from id: String) {
        let person = Person()
        savePeople("Falsche Zuordnung entfernen", people: [person],
                   tags: (data.faces[photoID] ?? []).filter { $0.personID == id }.map { PersonTag(faceID: $0.id, personID: person.id) })
    }

    private func faces(of id: String) -> [Face] { data.faces.values.joined().filter { $0.personID == id } }

    func savePeople(_ label: String, people: [Person] = [], tags: [PersonTag] = []) {
        attempt("Die Änderung konnte nicht gespeichert werden.") { try engine?.store.apply(label, people: people, tags: tags) }
        refresh()
    }

    func showInCull(_ photoID: String) {
        // Keep the filter if the photo is part of it.
        if !visible.contains(photoID) { search = ""; searchTokens = []; filter = .all }
        self.photoID = photoID
        groupID = groups.first { $0.photoIDs.contains(photoID) }?.id
        mode = .cull
    }

    func filterCull(by person: Person) {
        filter = .all
        search = ""
        searchTokens = [PersonToken(id: person.id, name: person.name ?? "Ohne Namen")]
        mode = .cull
    }

    func addToFilter(_ person: Person) {
        searchTokens.append(PersonToken(id: person.id, name: person.name ?? "Ohne Namen"))
        mode = .cull
    }

    // MARK: Search

    /// Every word has to match: content, text in the picture, file name or person.
    private func matchesSearch() -> Set<String>? {
        let words = Self.folded(search).split(separator: " ").map(String.init)
        guard !words.isEmpty || !searchTokens.isEmpty else { return nil }
        return Set(data.photos.lazy.map(\.id).filter { id in
            let people = Set((self.data.faces[id] ?? []).compactMap(\.personID))
            guard self.searchTokens.isEmpty || (self.matchesAnyPerson ? self.searchTokens.contains { people.contains($0.id) } : self.searchTokens.allSatisfy { people.contains($0.id) }) else { return false }
            guard !words.isEmpty else { return true }
            let content = self.data.contents[id], caption = self.data.captions[id]
            let text = Self.folded(([self.photos[id]?.baseName ?? "", content?.text ?? "", caption?.text ?? ""] + (caption?.keywords ?? []) + (content?.labels.map(LabelNames.words) ?? [])
                + people.compactMap { self.data.people[$0]?.name }).joined(separator: " ").replacing("\n", with: " "))
            // Short words only at the beginning of a word, otherwise "Ei" would find almost everything.
            return words.allSatisfy { $0.count > 3 ? text.contains($0) : (" " + text).contains(" " + $0) }
        })
    }

    /// Named people that fit what is being typed.
    var personSuggestions: [PersonToken] {
        let text = Self.folded(search)
        guard !text.isEmpty else { return [] }
        return people.compactMap { summary in summary.person.name.map { PersonToken(id: summary.id, name: $0) } }
            .filter { Self.folded($0.name).contains(text) && !searchTokens.contains($0) }.prefix(5).map(\.self)
    }

    private static func folded(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .init(identifier: "de")) }

    // MARK: Project details

    func save(_ info: ProjectInfo) {
        attempt("Die Projektdetails konnten nicht gespeichert werden.") { try engine?.store.update(info); data.info = info }
    }

    func sourceStatus() -> [ProjectEngine.SourceStatus] { (try? engine?.sourceStatus()) ?? [] }

    // MARK: Selection

    var group: PhotoGroup? { groups.first { $0.id == groupID } }
    var photo: Photo? { photoID.flatMap { photos[$0] } }

    /// Photos shown side by side, starting with the selected one.
    var compared: [Photo] {
        guard compareCount > 1, let ids = group?.photoIDs, let photoID, let index = ids.firstIndex(of: photoID) else { return photo.map { [$0] } ?? [] }
        let start = min(index, max(0, ids.count - compareCount))
        return ids[start...].prefix(compareCount).compactMap { photos[$0] }
    }

    func decision(_ id: String) -> Decision { data.decisions[id] ?? Decision(photoID: id) }

    func step(_ offset: Int) {
        guard let group, let photoID, let index = group.photoIDs.firstIndex(of: photoID) else { return }
        let next = index + offset
        if group.photoIDs.indices.contains(next) { self.photoID = group.photoIDs[next]; return }
        guard let position = groups.firstIndex(of: group), groups.indices.contains(position + offset) else { return }
        let neighbor = groups[position + offset]
        self.photoID = offset > 0 ? neighbor.photoIDs.first : neighbor.photoIDs.last
        groupID = neighbor.id
    }

    private func selectFirstPhotoIfNeeded() {
        guard let group else { photoID = nil; return }
        if photoID.map({ !group.photoIDs.contains($0) }) ?? true { photoID = group.photoIDs.first }
    }

    func refresh() {
        guard let engine else { return }
        lastRefresh = .now
        attempt("Das Projekt konnte nicht gelesen werden.") { data = try engine.store.snapshot() }
        photos = Dictionary(uniqueKeysWithValues: data.photos.map { ($0.id, $0) })
        let dates = data.photos.compactMap(\.capturedAt)
        spansSeveralDays = dates.first.flatMap { first in dates.last.map { !Calendar.current.isDate(first, inSameDayAs: $0) } } ?? false
        updatePeople()
        warnings = AutoCull.warnings(groups: data.ownGroups, scores: data.scores, settings: cullSettings, weights: learned.weights)
        updateMoments()
        updateGroups()
    }

    private func updateMoments() {
        let sections = Moments.sections(photos: data.photos, contents: data.contents)
        let named = sections.contains { $0.moment != nil }
        momentSections = sections
        // The first photo names the group, so the selection survives a refresh.
        momentGroups = named ? sections.map { PhotoGroup(id: "moment " + $0.photoIDs[0], kind: .scene, photoIDs: $0.photoIDs) } : []
        moments = Dictionary(uniqueKeysWithValues: zip(momentGroups, sections).compactMap { group, section in section.moment.map { (group.id, $0) } })
        if !named, grouping == .moments { grouping = .scenes }
    }

    /// Hides groupings that would be empty.
    var groupings: [GroupingView] { GroupingView.allCases.filter { $0 != .moments || !moments.isEmpty } }
    var filters: [Filter] {
        Filter.allCases.filter { option in
            switch option {
            case _ where option == filter: true
            case .picked: !clientChoice.isEmpty
            case .warned: !warnings.isEmpty
            case .highlights: !data.scores.isEmpty
            case _ where option.color != nil: data.decisions.values.contains { $0.color == option.color }
            default: true
            }
        }
    }

    func updateGroups() {
        let kinds: Set<GroupKind> = switch grouping {
        case .series: GroupKind.series
        case .similar: [.similar]
        case .duplicates: [.duplicate]
        case .scenes: [.scene]
        case .moments: []
        }
        let order = Dictionary(uniqueKeysWithValues: data.photos.enumerated().map { ($1.id, $0) })
        let verdict: Verdict? = switch filter { case .all: nil; case .undecided: .undecided; case .keep: .keep; case .reject: .reject; default: nil }
        let matches = matchesSearch(), needsStars = filter == .starred, color = filter.color
        let picks: Set<String>? = switch filter {
        case .picked: clientChoice
        case .warned: Set(warnings.keys)
        case .highlights: Set(AutoCull.highlights(groups: data.ownGroups, scores: data.scores, decisions: data.decisions, weights: learned.weights))
        default: nil
        }
        func isVisible(_ id: String) -> Bool {
            (matches?.contains(id) ?? true) && (verdict.map { decision(id).verdict == $0 } ?? true) && (!needsStars || decision(id).stars > 0) && (color == nil || decision(id).color == color)
                && (picks?.contains(id) ?? true)
        }
        visible = data.photos.map(\.id).filter(isVisible)
        if self.order == .score {
            let totals = Dictionary(uniqueKeysWithValues: visible.map { id in (id, data.scores[id].map { Scoring.total($0, weights: learned.weights) } ?? -1) })
            visible.sort { (decision($0).stars, totals[$0]!) > (decision($1).stars, totals[$1]!) }
        }
        selection?.formIntersection(visible)
        groups = (grouping == .moments ? momentGroups : data.groups.filter { kinds.contains($0.kind) }).compactMap { group in
            var group = group
            group.photoIDs.removeAll { !isVisible($0) }
            return group.photoIDs.isEmpty ? nil : group
        }.sorted { (order[$0.photoIDs[0]] ?? 0) < (order[$1.photoIDs[0]] ?? 0) }
        if group == nil {
            groupID = (photoID.flatMap { id in groups.first { $0.photoIDs.contains(id) } } ?? groups.first)?.id
        }
        selectFirstPhotoIfNeeded()
    }

    // MARK: Decisions

    func save(_ label: String, decisions: [Decision] = [], edits: [Edit] = []) {
        attempt("Die Änderung konnte nicht gespeichert werden.") {
            try engine?.store.apply(label, decisions: decisions, edits: edits)
            for decision in decisions { data.decisions[decision.photoID] = decision }
            for edit in edits { data.edits[edit.photoID] = edit }
            data.undoLabel = label
            data.redoLabel = nil
        }
        noteForLearning(decisions, edits)
    }

    func decide(_ verdict: Verdict) {
        guard let photoID else { return }
        var decision = decision(photoID)
        // The same key again takes the decision back.
        decision.verdict = decision.verdict == verdict && decision.byUser ? .undecided : verdict
        decision.byUser = decision.verdict != .undecided
        decision.reason = nil
        save(verdict.title, decisions: [decision])
        if decision.byUser, let ids = group?.photoIDs, let index = ids.firstIndex(of: photoID), index + 1 < ids.count { self.photoID = ids[index + 1] }
    }

    /// Decides for several photos in one step that can be undone.
    func decide(_ verdict: Verdict, for ids: Set<String>) {
        save(verdict.title, decisions: ids.map {
            var decision = decision($0)
            (decision.verdict, decision.byUser, decision.reason) = (verdict, verdict != .undecided, nil)
            return decision
        })
        updateGroups()
    }

    func rate(_ stars: Int, for ids: Set<String>) {
        save("Sterne", decisions: ids.map { var decision = decision($0); decision.stars = stars; return decision })
        updateGroups()
    }

    /// The same mark again takes it away.
    func mark(_ color: ColorLabel?, for ids: Set<String>) {
        let new = ids.allSatisfy { decision($0).color == color } ? nil : color
        save("Farbmarke", decisions: ids.map { var decision = decision($0); decision.color = new; return decision })
        updateGroups()
    }

    func click(_ id: String) {
        let decision = decision(id)
        switch clickAction {
        case .open: showInCull(id)
        case .verdict(let verdict): decide(decision.verdict == verdict && decision.byUser ? .undecided : verdict, for: [id])
        case .stars(let stars): rate(decision.stars == stars ? 0 : stars, for: [id])
        case .color(let color): mark(color, for: [id])
        }
    }

    func rate(_ stars: Int) {
        guard let photoID else { return }
        var decision = decision(photoID)
        decision.stars = decision.stars == stars ? 0 : stars
        save("Sterne", decisions: [decision])
    }

    var cullProfile: GenreProfile { UserDefaults.standard.string(forKey: "genreProfile").flatMap(GenreProfile.init) ?? .balanced }
    private(set) var cullSettings = UserDefaults.standard.data(forKey: "cullSettings").flatMap { try? JSONDecoder().decode(CullSettings.self, from: $0) }
        ?? CullSettings(profile: UserDefaults.standard.string(forKey: "genreProfile").flatMap(GenreProfile.init) ?? .balanced)

    func save(_ settings: CullSettings, profile: GenreProfile) {
        cullSettings = settings
        UserDefaults.standard.set(profile.rawValue, forKey: "genreProfile")
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "cullSettings")
        refresh()
    }

    /// People with a number of their own, and everyone else if the settings ask for it.
    private func goals(_ settings: CullSettings) -> [PersonGoal] {
        people.compactMap { summary in
            let minimum = summary.person.minimumKept ?? settings.minimumPerPerson
            return minimum > 0 ? PersonGoal(photoIDs: Set(summary.photoIDs), minimum: minimum) : nil
        }
    }

    func proposals(settings: CullSettings) -> [Proposal] {
        AutoCull.plan(groups: data.ownGroups, scores: data.scores, decisions: data.decisions, settings: settings, weights: learned.weights, people: goals(settings))
    }

    func proposals(target: Int, settings: CullSettings) -> [Proposal] {
        AutoCull.plan(target: target, groups: data.ownGroups, scores: data.scores, decisions: data.decisions, settings: settings, weights: learned.weights, people: goals(settings))
    }

    func proposal(for photoID: String) -> Proposal? {
        guard let group = data.ownGroups.first(where: { GroupKind.series.contains($0.kind) && $0.photoIDs.contains(photoID) }) else { return nil }
        return AutoCull.plan(groups: [group], scores: data.scores, decisions: data.decisions, settings: cullSettings, weights: learned.weights).first { $0.photoID == photoID }
    }

    func apply(_ proposals: [Proposal]) {
        save("Auto-Auswahl", decisions: decisions(proposals))
        updateGroups()
    }

    func decisions(_ proposals: [Proposal]) -> [Decision] {
        proposals.filter { $0.verdict != .undecided }.map {
            var decision = decision($0.photoID)
            decision.verdict = $0.verdict
            decision.reason = $0.reason.text
            return decision
        }
    }

    /// Accepts the suggestions for everything still open in this series and moves on.
    func confirmSeries() {
        guard let group, let position = groups.firstIndex(of: group) else { return }
        let ids = Set(group.photoIDs)
        let series = data.ownGroups.filter { GroupKind.series.contains($0.kind) && !ids.isDisjoint(with: $0.photoIDs) }
        let plan = AutoCull.plan(groups: series, scores: data.scores, decisions: data.decisions, settings: cullSettings, weights: learned.weights)
            .filter { ids.contains($0.photoID) && $0.verdict != .undecided }
        save("Serie bestätigen", decisions: plan.map {
            var decision = decision($0.photoID)
            if decision.verdict == .undecided { decision.verdict = $0.verdict; decision.reason = $0.reason.text }
            decision.byUser = true
            return decision
        })
        if groups.indices.contains(position + 1) { groupID = groups[position + 1].id }
    }

    /// Faces are found while a photo is rated. Without one, the subject is looked for when the photo is opened.
    func findSubject(of id: String) async {
        guard subjects[id] == nil, data.scores[id] != nil, data.faces[id]?.isEmpty ?? true, let engine else { return }
        let found = await engine.subject(of: id)
        if !Task.isCancelled, self.engine === engine { subjects[id] = .some(found) }
    }

    func undo() { travel { try engine?.store.undo() ?? [] } }
    func redo() { travel { try engine?.store.redo() ?? [] } }
    private func travel(_ action: () throws -> [String]) {
        var changed: [String] = []
        attempt("Das hat nicht geklappt.") { changed = try action() }
        refresh()
        // Show what changed, unless it is already on screen.
        if let first = changed.first, let photoID, !changed.contains(photoID), let group = groups.first(where: { $0.photoIDs.contains(first) }) {
            self.photoID = first
            groupID = group.id
        }
    }

    var rejected: [String] { data.photos.map(\.id).filter { decision($0).verdict == .reject } }
    var kept: [String] { data.photos.map(\.id).filter { decision($0).verdict == .keep } }

    func trashRejected() {
        let ids = rejected
        alert = Alert(title: ids.count == 1 ? "Ein abgelehntes Foto in den Papierkorb legen?" : "\(ids.count) abgelehnte Fotos in den Papierkorb legen?",
                      text: "Die Originaldateien werden bewegt und die Fotos aus dem Projekt entfernt. Das lässt sich hier nicht rückgängig machen.",
                      action: .init(label: "In den Papierkorb legen", role: .destructive) {
            self.run("Fotos werden in den Papierkorb gelegt") { engine in
                let failures = try await Self.background { try engine.trash(ids) }
                self.refresh()
                self.showFailures("wurden nicht bewegt", failures.map(self.describe))
            }
        })
    }

    // MARK: Look

    func edit(_ id: String) -> Edit { data.edits[id] ?? Edit(photoID: id) }

    func saveEdit(_ label: String, _ adjustments: Adjustments, for id: String) {
        var edit = edit(id)
        edit.adjustments = adjustments
        save(label, edits: [edit])
    }

    func toggleFinished() {
        guard let photoID else { return }
        var edit = edit(photoID)
        edit.finished.toggle()
        save("Als fertig markieren", edits: [edit])
    }

    /// Exposure and white balance for the current photo or for a whole selection.
    func autoCorrect(_ ids: [String]) {
        run("Fotos werden korrigiert", total: ids.count) { engine in
            let report = self.report()
            let edits = try await engine.autoCorrect(ids, mode: self.powerMode) { report($0, ids.count) }
            try Task.checkCancellation()
            self.save("Auto-Korrektur", edits: edits)
        }
    }

    func copyLook() { copiedLook = photoID.map { edit($0).adjustments } }
    func pasteLook(_ parts: Set<AdjustmentPart> = AdjustmentPart.lookParts) {
        if let copiedLook, let photoID { apply(parts, of: copiedLook, to: [photoID], label: "Look einfügen") }
    }
    func applyLookToGroup() {
        guard let photoID, let ids = group?.photoIDs else { return }
        applyLook(edit(photoID).adjustments, to: ids.filter { $0 != photoID })
    }
    private func applyLook(_ look: Adjustments, to ids: [String]) { apply(AdjustmentPart.lookParts, of: look, to: ids, label: "Look anwenden") }

    private func apply(_ parts: Set<AdjustmentPart>, of look: Adjustments, to ids: [String], label: String) {
        change(label, ids) { $0 = $0.taking(parts, from: look) }
    }

    private func change(_ label: String, _ ids: some Sequence<String>, _ body: (inout Adjustments) -> Void) {
        save(label, edits: ids.map { var edit = edit($0); body(&edit.adjustments); return edit })
    }

    /// Levels photos or crops them around people. Works on the edit as it is.
    func reframe(_ ids: Set<String>, straightens: Bool = false, portrait: PortraitCrop? = nil) {
        let edits = ids.map { id in
            var edit = edit(id)
            if straightens { edit.adjustments.straighten = 0 }
            return edit
        }
        run(straightens ? "Horizont wird gesucht" : "Fotos werden zugeschnitten", total: edits.count) { engine in
            let report = self.report()
            let changed = try await engine.reframe(edits, straightens: straightens, portrait: portrait, mode: self.powerMode) { report($0, edits.count) }
            try Task.checkCancellation()
            if !changed.isEmpty { self.save(straightens ? "Gerade richten" : "Zuschnitt", edits: changed) }
            else { self.alert = Alert(title: straightens ? "Es wurde kein eindeutig schiefer Horizont gefunden." : "Hier lässt sich nichts sinnvoll zuschneiden.") }
        }
    }

    func turn(_ ids: Set<String>, clockwise: Bool) { change("Drehen", ids) { $0.turn(clockwise: clockwise) } }
    func mirror(_ ids: Set<String>) { change("Spiegeln", ids) { $0.mirror() } }

    // MARK: Presets

    func savePreset(named name: String, _ parts: Set<AdjustmentPart>) {
        guard let photoID, let engine else { return }
        attempt("Die Vorgabe konnte nicht gesichert werden.") {
            let new = try engine.preset(named: name, parts: parts, from: edit(photoID).adjustments)
            try PresetStore.standard.save(presets.filter { $0.name != name } + [new])
        }
        presets = PresetStore.standard.load()
    }

    func deletePreset(_ preset: Preset) {
        attempt("Die Vorgabe konnte nicht gelöscht werden.") { try PresetStore.standard.save(presets.filter { $0.id != preset.id }) }
        presets = PresetStore.standard.load()
    }

    func apply(_ preset: Preset, to ids: Set<String>) {
        attempt("Die Vorgabe konnte nicht angewendet werden.") {
            var look = preset.adjustments
            if let lut = try engine?.addLUT(of: preset) { look.lutID = lut }
            apply(preset.parts, of: look, to: Array(ids), label: preset.name)
        }
    }

    // MARK: Virtual copies

    func addCopies(of ids: Set<String>) {
        attempt("Die Kopie konnte nicht angelegt werden.") {
            let copies = try engine?.addCopies(of: data.photos.map(\.id).filter(ids.contains)) ?? []
            refresh()
            if copies.count == 1, mode != .gallery { photoID = copies[0].id }
        }
    }

    func removeCopies(_ ids: Set<String>) {
        let copies = ids.filter { photos[$0]?.copyOf != nil }
        alert = Alert(title: copies.count == 1 ? "Diese virtuelle Kopie löschen?" : "\(copies.count) virtuelle Kopien löschen?", text: "Ihre Bearbeitung geht verloren. Das Original bleibt.",
                      action: .init(label: "Löschen", role: .destructive) {
            self.attempt("Die Kopie konnte nicht gelöscht werden.") { try self.engine?.removeCopies(Array(copies)) }
            self.selection = self.selection?.subtracting(copies)
            if let id = self.photoID, copies.contains(id) { self.photoID = self.photos[id]?.copyOf }
            self.refresh()
        })
    }

    func importLUT(input: LUTInput) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.allowsMultipleSelection = true
        panel.prompt = "LUT hinzufügen"
        guard panel.runModal() == .OK else { return }
        attempt("Die LUT konnte nicht hinzugefügt werden.") { for file in panel.urls { _ = try engine?.importLUT(file, input: input) } }
        refresh()
    }

    /// Lets the user choose a picture for behind the subject and returns its name in the project.
    func importBackdrop() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "Als Hintergrund verwenden"
        guard panel.runModal() == .OK, let file = panel.url else { return nil }
        var name: String?
        attempt("Das Bild konnte nicht geöffnet werden.") { name = try engine?.addBackdrop(file) }
        return name
    }

    // MARK: Export

    func export(_ ids: [String], settings: ExportSettings) {
        guard let folder = chooseTarget("Hierher exportieren") else { return }
        run("Fotos werden exportiert", total: ids.count) { engine in
            let report = self.report()
            let failures = try await engine.export(ids, to: folder, settings: settings, mode: self.powerMode) { report($0, ids.count) }
            self.showFailures("wurden nicht exportiert", failures.map(self.describe))
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        }
    }

    func copyOriginals(_ ids: [String]) {
        guard let folder = chooseTarget("Hierher kopieren") else { return }
        run("Originale werden kopiert", total: ids.count) { engine in
            let report = self.report()
            let failures = try await engine.copyOriginals(ids, to: folder) { report($0, ids.count) }
            self.showFailures("wurden nicht kopiert", failures.map(self.describe))
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        }
    }

    func chooseTarget(_ prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Updates

    var checksForUpdates: Bool { UserDefaults.standard.object(forKey: "checksForUpdates") == nil || UserDefaults.standard.bool(forKey: "checksForUpdates") }

    /// Looks for a newer build at launch and every six hours. Fails silently, for example when offline.
    func watchForUpdates() async {
        while !Task.isCancelled {
            if checksForUpdates, alert == nil, sheet == nil, let update = try? await Updater.check(currentBuild: Self.build) { offer(update) }
            try? await Task.sleep(for: .seconds(6 * 3600))
        }
    }

    func checkForUpdates() async {
        do {
            if let update = try await Updater.check(currentBuild: Self.build) { offer(update) }
            else { alert = Alert(title: "\(AppInfo.name) ist aktuell.") }
        } catch { show("Die Suche nach Updates hat nicht geklappt.", error) }
    }

    private static let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) ?? 0

    private func offer(_ update: AvailableUpdate) {
        alert = Alert(title: "Eine neue Version ist da.", text: update.notes,
                      action: .init(label: "Installieren und neu starten") { self.install(update) }, cancelLabel: "Später")
    }

    private func install(_ update: AvailableUpdate) {
        // A restart may interrupt the analysis, but never a copy or an export.
        guard !isWorking || isAnalyzing else {
            alert = Alert(title: "Das Update kann gerade nicht installiert werden.", text: "Warte, bis „\(job?.label ?? "")“ fertig ist.")
            return
        }
        let project = engine?.store.url.path
        isUpdating = true
        Task {
            defer { isUpdating = false }
            do {
                try await Updater.install(update, replacing: Bundle.main.bundleURL)
                if let new = Bundle.main.executableURL { await sites.keys.handOver(sites.list, to: new) }
                UserDefaults.standard.set(project, forKey: "reopenProject")
                try Updater.relaunchAfterExit(Bundle.main.bundleURL)
                NSApp.terminate(nil)
            } catch { show("Das Update wurde nicht installiert.", error) }
        }
    }

    /// After an update the project that was open comes back.
    func reopenProjectAfterUpdate() {
        guard let path = UserDefaults.standard.string(forKey: "reopenProject") else { return }
        UserDefaults.standard.removeObject(forKey: "reopenProject")
        openProject(URL(filePath: path))
    }

    // MARK: Jobs and messages

    var isWorking: Bool { job != nil }
    /// Analysis makes way for other work, copies and exports do not.
    var isBlocked: Bool { isWorking && !isAnalyzing }
    var canAutoCull: Bool { !data.scores.isEmpty && data.scores.count + Set(data.failures.map(\.photoID)).count >= data.photos.count }

    func cancelJob() { task?.cancel() }

    func run(_ label: String, total: Int = 0, _ work: @escaping @MainActor (ProjectEngine) async throws -> Void) {
        guard let engine else { return }
        let previous = task
        // Analysis can resume at any time, so it makes way. Copies and exports always finish first.
        if isAnalyzing { previous?.cancel(); resumesAnalysis = true }
        task = Task {
            await previous?.value
            guard !Task.isCancelled, self.engine === engine else { return }
            job = Job(label: label, total: total)
            do { try await work(engine) } catch is CancellationError {} catch { show("Der Vorgang wurde abgebrochen.", error) }
            guard self.engine === engine else { return }
            if resumesAnalysis, !Task.isCancelled {
                resumesAnalysis = false
                do { try await analyze(engine) } catch { show("Die Bewertung wurde abgebrochen.", error) }
            }
            guard self.engine === engine else { return }
            job = nil
            refresh()
        }
    }

    func report() -> @Sendable (Int, Int) -> Void {
        { done, total in
            Task { @MainActor in self.advanceJob(to: done, of: total) }
        }
    }

    /// Reports may arrive out of order. Works on a copy, because reading `job` while changing it in place crashes.
    private func advanceJob(to done: Int, of total: Int) {
        guard var job else { return }
        job.done = job.total == total ? max(job.done, done) : done
        job.total = total
        self.job = job
    }

    static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    func describe(_ failure: ProjectEngine.ExportFailure) -> String {
        "\(photos[failure.photoID]?.fileName ?? "Foto"): \(failure.message)"
    }

    func showFailures(_ what: String, _ lines: [String]) {
        guard !lines.isEmpty else { return }
        let more = lines.count > 5 ? "\nund \(lines.count - 5) weitere" : ""
        alert = Alert(title: "Einige Dateien \(what).", text: lines.prefix(5).joined(separator: "\n") + more)
    }

    func show(_ title: String, _ error: any Error) { alert = Alert(title: title, text: error.localizedDescription) }

    @discardableResult
    func attempt(_ title: String, _ work: () throws -> Void) -> Bool {
        do { try work(); return true } catch { show(title, error); return false }
    }
}
