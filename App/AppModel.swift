import AppKit
import Engine
import SwiftUI
import UpdateKit
import UniformTypeIdentifiers

@MainActor @Observable
final class AppModel {
    enum Mode: String, CaseIterable { case cull = "Auswahl", edit = "Bearbeiten", export = "Export" }
    enum GroupingView: String, CaseIterable { case series = "Serien", similar = "Ähnliche", duplicates = "Duplikate", scenes = "Szenen" }
    enum Filter: String, CaseIterable { case all = "Alle Fotos", undecided = "Offen", keep = "Behalten", reject = "Abgelehnt" }
    enum Sheet: Identifiable { case autoCull, copyCard; var id: Self { self } }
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
    /// With several shoots in one project, a time alone is ambiguous.
    private(set) var spansSeveralDays = false
    let thumbnails = ImageCache()

    var mode = Mode.cull { didSet { viewport = Viewport() } }
    var grouping = GroupingView.series { didSet { updateGroups() } }
    var filter = Filter.all { didSet { updateGroups() } }
    var groupID: String? { didSet { if groupID != oldValue { selectFirstPhotoIfNeeded() } } }
    var photoID: String?
    var compareCount = 1
    var viewport = Viewport()
    var sheet: Sheet?
    var alert: Alert?
    private(set) var job: Job?
    private(set) var isUpdating = false
    private(set) var copiedLook: Adjustments?
    private var task: Task<Void, Never>?
    @ObservationIgnored private var isAnalyzing = false
    @ObservationIgnored private var resumesAnalysis = false
    @ObservationIgnored private var lastRefresh = ContinuousClock.now

    var powerMode: PowerMode { UserDefaults.standard.string(forKey: "powerMode").flatMap(PowerMode.init) ?? .auto }

    // MARK: Projects

    private(set) var recentProjects: [URL] = (UserDefaults.standard.stringArray(forKey: "recentProjects") ?? [])
        .filter { FileManager.default.fileExists(atPath: $0) }.map { URL(filePath: $0) }

    private func open(_ store: ProjectStore) {
        close()
        let engine = ProjectEngine(store: store)
        self.engine = engine
        thumbnails.store = engine.previews
        recentProjects = [store.url] + recentProjects.filter { $0.path != store.url.path }
        UserDefaults.standard.set(recentProjects.prefix(10).map(\.path), forKey: "recentProjects")
        refresh()
        process()
    }

    func close() {
        task?.cancel()
        task = nil
        job = nil
        resumesAnalysis = false
        engine = nil
        data = .init(); photos = [:]; groups = []
        groupID = nil; photoID = nil
        mode = .cull
        thumbnails.clear()
    }

    @discardableResult
    func createProject(suggestedName: String = "Neues Projekt") -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [UTType(exportedAs: "io.github.niklaskoskowski.framiq.project", conformingTo: .package)]
        panel.prompt = "Projekt anlegen"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return attempt("Das Projekt konnte nicht angelegt werden.") { open(try .create(at: url)) }
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Projekt öffnen"
        if panel.runModal() == .OK, let url = panel.url { openProject(url) }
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
        if let project = urls.first(where: { $0.pathExtension == AppInfo.projectExtension }) { openProject(project); return true }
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
                guard self.job != nil else { return }
                self.job?.total = total
                self.job?.done = max(self.job?.done ?? 0, total - remaining)
                if self.lastRefresh.duration(to: .now) > .seconds(1) { self.refresh() }
            }
        }
        refresh()
    }

    var missingSources: [Source] { data.sources.values.filter { !FileManager.default.fileExists(atPath: $0.path) } }

    func relinkMissingSource() {
        guard let source = missingSources.first else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Wo liegt der Ordner „\(source.url.lastPathComponent)“ jetzt?"
        panel.prompt = "Ordner verwenden"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        attempt("Der Ordner konnte nicht verbunden werden.") { try engine?.store.relink(source.id, to: folder) }
        retryFailures()
    }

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
        updateGroups()
    }

    private func updateGroups() {
        let kinds: Set<GroupKind> = switch grouping {
        case .series: [.burst, .bracket]
        case .similar: [.similar]
        case .duplicates: [.duplicate]
        case .scenes: [.scene]
        }
        let order = Dictionary(uniqueKeysWithValues: data.photos.enumerated().map { ($1.id, $0) })
        let verdict: Verdict? = switch filter { case .all: nil; case .undecided: .undecided; case .keep: .keep; case .reject: .reject }
        groups = data.groups.filter { kinds.contains($0.kind) }.compactMap { group in
            var group = group
            if let verdict { group.photoIDs.removeAll { decision($0).verdict != verdict } }
            return group.photoIDs.isEmpty ? nil : group
        }.sorted { (order[$0.photoIDs[0]] ?? 0) < (order[$1.photoIDs[0]] ?? 0) }
        if group == nil {
            groupID = (photoID.flatMap { id in groups.first { $0.photoIDs.contains(id) } } ?? groups.first)?.id
        }
        selectFirstPhotoIfNeeded()
    }

    // MARK: Decisions

    private func save(_ label: String, decisions: [Decision] = [], edits: [Edit] = []) {
        attempt("Die Änderung konnte nicht gespeichert werden.") {
            try engine?.store.apply(label, decisions: decisions, edits: edits)
            for decision in decisions { data.decisions[decision.photoID] = decision }
            for edit in edits { data.edits[edit.photoID] = edit }
            data.undoLabel = label
            data.redoLabel = nil
        }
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

    func rate(_ stars: Int) {
        guard let photoID else { return }
        var decision = decision(photoID)
        decision.stars = decision.stars == stars ? 0 : stars
        save("Sterne", decisions: [decision])
    }

    var cullSettings: CullSettings {
        CullSettings(profile: UserDefaults.standard.string(forKey: "genreProfile").flatMap(GenreProfile.init) ?? .balanced)
    }

    func proposals(settings: CullSettings) -> [Proposal] {
        AutoCull.plan(groups: data.groups, scores: data.scores, decisions: data.decisions, settings: settings)
    }

    func proposal(for photoID: String) -> Proposal? {
        guard let group = data.groups.first(where: { ($0.kind == .burst || $0.kind == .bracket) && $0.photoIDs.contains(photoID) }) else { return nil }
        return AutoCull.plan(groups: [group], scores: data.scores, decisions: data.decisions, settings: cullSettings).first { $0.photoID == photoID }
    }

    func apply(_ proposals: [Proposal]) {
        save("Auto-Auswahl", decisions: proposals.filter { $0.verdict != .undecided }.map {
            var decision = decision($0.photoID)
            decision.verdict = $0.verdict
            decision.reason = $0.reason.text
            return decision
        })
        updateGroups()
    }

    /// Accepts the suggestions for everything still open in this series and moves on.
    func confirmSeries() {
        guard let group, let position = groups.firstIndex(of: group) else { return }
        let ids = Set(group.photoIDs)
        let series = data.groups.filter { ($0.kind == .burst || $0.kind == .bracket) && !ids.isDisjoint(with: $0.photoIDs) }
        let plan = AutoCull.plan(groups: series, scores: data.scores, decisions: data.decisions, settings: cullSettings)
            .filter { ids.contains($0.photoID) && $0.verdict != .undecided }
        save("Serie bestätigen", decisions: plan.map {
            var decision = decision($0.photoID)
            if decision.verdict == .undecided { decision.verdict = $0.verdict; decision.reason = $0.reason.text }
            decision.byUser = true
            return decision
        })
        if groups.indices.contains(position + 1) { groupID = groups[position + 1].id }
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

    func copyLook() { copiedLook = photoID.map { edit($0).adjustments } }
    func pasteLook() { if let copiedLook, let photoID { applyLook(copiedLook, to: [photoID]) } }
    func applyLookToGroup() {
        guard let photoID, let ids = group?.photoIDs else { return }
        applyLook(edit(photoID).adjustments, to: ids.filter { $0 != photoID })
    }
    private func applyLook(_ look: Adjustments, to ids: [String]) {
        save("Look anwenden", edits: ids.map {
            var edit = edit($0)
            edit.adjustments = look.look(keepingFramingOf: edit.adjustments)
            return edit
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

    private func chooseTarget(_ prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Updates

    var checksForUpdates: Bool { UserDefaults.standard.object(forKey: "checksForUpdates") as? Bool ?? true }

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

    func cancelJob() { task?.cancel() }

    private func run(_ label: String, total: Int = 0, _ work: @escaping @MainActor (ProjectEngine) async throws -> Void) {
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

    private func report() -> @Sendable (Int, Int) -> Void {
        { done, total in
            Task { @MainActor in
                guard self.job != nil else { return }
                self.job?.total = total
                self.job?.done = max(self.job?.done ?? 0, done)
            }
        }
    }

    private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private func describe(_ failure: ProjectEngine.ExportFailure) -> String {
        "\(photos[failure.photoID]?.fileName ?? "Foto"): \(failure.message)"
    }

    private func showFailures(_ what: String, _ lines: [String]) {
        guard !lines.isEmpty else { return }
        let more = lines.count > 5 ? "\nund \(lines.count - 5) weitere" : ""
        alert = Alert(title: "Einige Dateien \(what).", text: lines.prefix(5).joined(separator: "\n") + more)
    }

    private func show(_ title: String, _ error: any Error) { alert = Alert(title: title, text: error.localizedDescription) }

    @discardableResult
    private func attempt(_ title: String, _ work: () throws -> Void) -> Bool {
        do { try work(); return true } catch { show(title, error); return false }
    }
}
