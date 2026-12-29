import Engine
import SwiftUI

struct PeopleSidebar: View {
    @Environment(AppModel.self) private var model
    /// `List` needs a value for the first row.
    private static let everyone = ""

    var body: some View {
        List(selection: Binding { model.personID ?? Self.everyone } set: { model.personID = $0 == Self.everyone ? nil : $0 }) {
            Label("Alle Personen", systemImage: "person.2").tag(Self.everyone)
            ForEach(model.people) { summary in
                HStack(spacing: 10) {
                    FacePicture(face: summary.cover).frame(width: 32, height: 32)
                    PersonName(person: summary.person)
                }
                .padding(.vertical, 2)
                .tag(summary.id)
            }
        }
        .safeAreaInset(edge: .bottom) { JobStatus() }
    }
}

private struct PersonName: View {
    let person: Person
    var body: some View {
        Text(person.name ?? "Ohne Namen").foregroundStyle(person.name == nil ? .secondary : .primary).lineLimit(1)
    }
}

struct PeopleView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let summary = model.summary(model.personID) {
            PersonDetail(summary: summary).id(summary.id)
        } else if !model.data.info.recognizesPeople {
            ContentUnavailableView {
                Label("Personen erkennen", systemImage: "person.crop.square")
            } description: {
                Text(FaceModel.isInstalled
                     ? "Gesichter in diesem Projekt werden gruppiert. Die Gesichtsdaten bleiben auf diesem Mac."
                     : "Gesichter in diesem Projekt werden gruppiert. Die Gesichtsdaten bleiben auf diesem Mac. Einmalig wird ein Modell mit 39 MB geladen.")
            } actions: {
                Button("Personen erkennen") { model.turnOnPeople() }.buttonStyle(.borderedProminent)
            }
        } else if model.people.isEmpty && model.rarePeople.isEmpty {
            if model.isWorking { ProgressView() } else { ContentUnavailableView("Keine Personen gefunden", systemImage: "person.slash") }
        } else {
            PeopleGrid()
        }
    }
}

private struct PeopleGrid: View {
    @Environment(AppModel.self) private var model
    @State private var showsRare = false
    @State private var showsHidden = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                grid(model.people)
                if !model.rarePeople.isEmpty {
                    DisclosureGroup("Nur auf einem Foto (\(model.rarePeople.count))", isExpanded: $showsRare) { grid(model.rarePeople).padding(.top, 16) }
                }
                if !model.hiddenPeople.isEmpty {
                    DisclosureGroup("Ausgeblendet (\(model.hiddenPeople.count))", isExpanded: $showsHidden) { grid(model.hiddenPeople).padding(.top, 16) }
                }
            }
            .padding(24)
        }
    }

    private func grid(_ people: [PersonSummary]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 20, alignment: .top)], spacing: 24) {
            ForEach(people) { PersonTile(summary: $0) }
        }
    }
}

/// Dropping one person on another merges them.
private struct PersonTile: View {
    @Environment(AppModel.self) private var model
    let summary: PersonSummary
    @State private var isTargeted = false

    var body: some View {
        let hasKept = summary.photoIDs.contains { model.decision($0).verdict == .keep }
        Button { model.personID = summary.id } label: {
            VStack(spacing: 6) {
                FacePicture(face: summary.cover).frame(width: 110, height: 110)
                    .overlay { Circle().strokeBorder(.tint, lineWidth: 4).opacity(isTargeted ? 1 : 0) }
                PersonName(person: summary.person)
                // Only worth a warning once the selection has begun.
                if !hasKept, !model.kept.isEmpty {
                    Label("Kein Foto behalten", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                } else {
                    Text(summary.photoIDs.count == 1 ? "1 Foto" : "\(summary.photoIDs.count) Fotos").foregroundStyle(.secondary).font(.caption)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .draggable(summary.id) { FacePicture(face: summary.cover).frame(width: 80, height: 80).environment(model) }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, id != summary.id, model.data.people[id] != nil else { return false }
            model.merge(id, into: summary.id)
            return true
        } isTargeted: { isTargeted = $0 }
        .contextMenu { PersonActions(summary: summary) }
    }
}

private struct PersonActions: View {
    @Environment(AppModel.self) private var model
    let summary: PersonSummary

    var body: some View {
        let others = model.people.filter { $0.id != summary.id && $0.person.name != nil }
        Menu("Zusammenführen mit") {
            ForEach(others) { other in Button(other.person.name ?? "") { model.merge(summary.id, into: other.id) } }
        }
        .disabled(others.isEmpty)
        if !model.searchTokens.isEmpty, !model.searchTokens.contains(where: { $0.id == summary.id }) {
            Button("Zum Personenfilter hinzufügen") { model.addToFilter(summary.person) }
        }
        Button(summary.person.isHidden ? "Einblenden" : "Ausblenden") { model.setHidden(!summary.person.isHidden, summary.person) }
    }
}

private struct PersonDetail: View {
    @Environment(AppModel.self) private var model
    let summary: PersonSummary
    @State private var name = ""
    @State private var retouch = 100.0
    @FocusState private var isNaming: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 16) {
                    FacePicture(face: summary.cover).frame(width: 72, height: 72)
                    TextField("Name", text: $name, prompt: Text("Name hinzufügen"))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .font(.title)
                        .focused($isNaming)
                        .onSubmit { model.rename(summary.person, to: name) }
                    Spacer()
                    Button("In der Auswahl zeigen") { model.filterCull(by: summary.person) }
                    Menu("Weitere Aktionen", systemImage: "ellipsis") { PersonActions(summary: summary) }
                        .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                }
                HStack(spacing: 32) {
                    LabeledContent("Retusche") {
                        Slider(value: $retouch, in: 0...100) { if !$0 { model.setRetouch(retouch, summary.person) } }.labelsHidden()
                        Text((retouch / 100).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    .frame(width: 240)
                    .help("Wie stark die Gesichtsretusche bei dieser Person wirkt")
                    let minimum = summary.person.minimumKept
                    Stepper(minimum.map { "Mindestens \($0) behalten" } ?? "Keine eigene Mindestzahl", value: Binding { minimum ?? 0 } set: { model.setMinimum($0 > 0 ? $0 : nil, summary.person) }, in: 0...summary.photoIDs.count)
                        .monospacedDigit()
                        .help("So viele Fotos dieser Person behält die Auto-Auswahl")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
                    ForEach(summary.photoIDs, id: \.self) { id in
                        Button { model.showInCull(id) } label: {
                            Thumbnail(photoID: id).aspectRatio(1.5, contentMode: .fit)
                                .overlay(alignment: .bottomTrailing) {
                                    let verdict = model.decision(id).verdict
                                    if let symbol = verdict.symbol {
                                        Image(systemName: symbol).symbolRenderingMode(.palette).foregroundStyle(.white, verdict.color).padding(6)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help("In der Auswahl öffnen")
                        .accessibilityLabel(model.photos[id]?.baseName ?? "Foto")
                        .contextMenu { Button("Nicht diese Person") { model.detach(id, from: summary.id) }.disabled(summary.photoIDs.count < 2) }
                    }
                }
            }
            .padding(24)
        }
        .onAppear { name = summary.person.name ?? ""; retouch = summary.person.retouch ?? 100 }
        .onChange(of: summary.person.name) { _, new in name = new ?? "" }
        .onChange(of: summary.person.retouch) { _, new in retouch = new ?? 100 }
        .onChange(of: isNaming) { _, focused in if !focused { model.rename(summary.person, to: name) } }
    }
}
