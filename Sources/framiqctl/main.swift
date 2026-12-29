import DemoKit
import Engine
import Foundation

// Command line access to the same engine the app uses, for benchmarks and test sets.
let usage = """
framiqctl benchmark                         misst Neural Engine, GPU und CPU
framiqctl cull <Ordner> <Projekt> [Profil]  liest Fotos ein und zeigt den Auto-Cull-Probelauf
framiqctl demo <Ordner>                     schreibt ein künstliches Test-Shooting
framiqctl evaluate <Projekt>                Trefferquote: Favorit (ab 4 Sternen oder behalten) unter den Top 2
Profile: \(GenreProfile.allCases.map(\.rawValue).joined(separator: ", "))
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch arguments.first {
    case "benchmark":
        let plan = await DevicePlan.measure()
        for model in DevicePlan.Model.allCases {
            for (processor, time) in (plan.timings[model] ?? [:]).sorted(by: { $0.value < $1.value }) {
                print("\(model.rawValue)\t\(processor.rawValue)\t\(String(format: "%.1f ms", time))")
            }
        }
    case "cull" where arguments.count >= 3:
        let profile = arguments.count > 3 ? GenreProfile(rawValue: arguments[3]) : .balanced
        guard let profile else { fail(usage) }
        let target = URL(filePath: arguments[2])
        let store = FileManager.default.fileExists(atPath: target.appending(path: "project.sqlite").path)
            ? try ProjectStore.open(at: target) : try ProjectStore.create(at: target)
        let engine = ProjectEngine(store: store)
        let start = ContinuousClock.now
        print("\(try engine.addFolder(URL(filePath: arguments[1]))) neue Fotos")
        try await engine.process(mode: .auto)
        let snapshot = try store.snapshot()
        print("Bewertet in \(start.duration(to: .now).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1))))")
        let proposals = Dictionary(uniqueKeysWithValues: AutoCull.plan(
            groups: snapshot.groups, scores: snapshot.scores, decisions: snapshot.decisions, settings: CullSettings(profile: profile)).map { ($0.photoID, $0) })
        let photos = Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0) })
        for group in snapshot.groups {
            print("\n\(group.kind.rawValue) (\(group.photoIDs.count))")
            guard group.kind == .burst || group.kind == .bracket else {
                print("  " + group.photoIDs.compactMap { photos[$0]?.baseName }.joined(separator: " "))
                continue
            }
            for id in group.photoIDs {
                let score = snapshot.scores[id].map { String(format: "%.2f", Scoring.total($0)) } ?? "  – "
                print("  \(score)  \(proposals[id]?.verdict.rawValue ?? "entschieden")\t\(photos[id]?.fileName ?? id)\t\(proposals[id]?.reason.text ?? "")")
            }
        }
        for failure in snapshot.failures { print("Fehler: \(photos[failure.photoID]?.fileName ?? failure.photoID): \(failure.message ?? "")") }
    case "demo" where arguments.count == 2:
        try DemoShoot.write(to: URL(filePath: arguments[1]))
    case "evaluate" where arguments.count == 2:
        let snapshot = try ProjectStore.open(at: URL(filePath: arguments[1])).snapshot()
        let mine = snapshot.decisions.values.filter { $0.byUser }
        let starred = mine.filter { $0.stars >= 4 }
        let favorites = Set((starred.isEmpty ? mine.filter { $0.verdict == .keep } : starred).map(\.photoID))
        guard let rate = AutoCull.hitRate(groups: snapshot.groups, scores: snapshot.scores, favorites: favorites) else {
            fail("Es gibt noch keine Serien ab drei Bildern mit einem eigenen Favoriten.")
        }
        print("Favorit unter den Top 2: \(rate.formatted(.percent.precision(.fractionLength(0))))")
    default: fail(usage)
    }
} catch { fail(error.localizedDescription) }
