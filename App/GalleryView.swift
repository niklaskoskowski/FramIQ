import Engine
import SwiftUI

/// All photos that match search and filter. A click opens a photo; while selecting, clicks pick photos.
struct GalleryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("gallerySize") private var size = 180.0
    /// Start of a range picked with the shift key.
    @State private var anchor: String?

    private struct Day: Identifiable { var id: Date?; var photoIDs: [String] }

    var body: some View {
        @Bindable var model = model
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size), spacing: 8)], spacing: 8, pinnedViews: .sectionHeaders) {
                    if model.order == .date && model.spansSeveralDays {
                        ForEach(days) { day in
                            Section { ForEach(day.photoIDs, id: \.self, content: cell) } header: {
                                Text(day.id?.formatted(date: .complete, time: .omitted) ?? "Ohne Datum").font(.headline)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).background(.background)
                            }
                        }
                    } else {
                        ForEach(model.visible, id: \.self, content: cell)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            .onAppear { if let id = model.photoID { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: model.groupID) { if let id = model.group?.photoIDs.first { proxy.scrollTo(id, anchor: .center) } }
        }
        .overlay { if model.visible.isEmpty { ContentUnavailableView("Keine passenden Fotos", systemImage: "magnifyingglass") } }
        .safeAreaInset(edge: .bottom) { if let selection = model.selection { bar(selection) } }
        .toolbar {
            ToolbarItem {
                Picker("Sortieren", selection: $model.order) { ForEach(AppModel.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.menu)
            }
            ToolbarItem {
                Slider(value: $size, in: 110...420) { Text("Größe der Vorschau") } minimumValueLabel: { Image(systemName: "square.grid.3x3") } maximumValueLabel: { Image(systemName: "square.grid.2x2") }
                    .labelsHidden().frame(width: 150).help("Größe der Vorschau")
            }
            ToolbarItem {
                Picker("Klick-Aktion", selection: $model.clickAction) {
                    Text(AppModel.ClickAction.open.title).tag(AppModel.ClickAction.open)
                    Divider()
                    ForEach([AppModel.ClickAction.verdict(.keep), .verdict(.reject)], id: \.self) { Text($0.title).tag($0) }
                    Divider()
                    ForEach(1...5, id: \.self) { Text(AppModel.ClickAction.stars($0).title).tag(AppModel.ClickAction.stars($0)) }
                    Divider()
                    ForEach(ColorLabel.allCases) { Text("Farbmarke \($0.title)").tag(AppModel.ClickAction.color($0)) }
                }
                .pickerStyle(.menu)
                .help("Was ein Klick auf ein Foto macht")
            }
            ToolbarItemGroup {
                Toggle("Fotos auswählen", systemImage: "checkmark.circle", isOn: Binding { model.selection != nil } set: { model.selection = $0 ? [] : nil })
                    .help("Mehrere Fotos auswählen (⌘-Klick)")
                Menu {
                    Button("Auto-Auswahl …") { model.sheet = .autoCull }
                    Button("Auswählen und bearbeiten …") { model.sheet = .automatic }.disabled(model.isBlocked)
                } label: { Label("Automatisch", systemImage: "wand.and.stars").accessibilityLabel("Automatisch") }
                    .disabled(!model.canAutoCull)
                    .help("Vorschläge für alle Serien ansehen oder in einem Durchgang auswählen, korrigieren und zuschneiden")
            }
        }
    }

    private var days: [Day] {
        var days: [Day] = []
        for id in model.visible {
            let day = model.photos[id]?.capturedAt.map { Calendar.current.startOfDay(for: $0) }
            if let last = days.indices.last, days[last].id == day { days[last].photoIDs.append(id) } else { days.append(Day(id: day, photoIDs: [id])) }
        }
        return days
    }

    private func cell(_ id: String) -> some View {
        let decision = model.decision(id), isPicked = model.selection?.contains(id) ?? false
        return Button { click(id) } label: {
            Thumbnail(photoID: id).aspectRatio(1.5, contentMode: .fit)
                .opacity(decision.verdict == .reject ? 0.4 : 1)
                .overlay(alignment: .bottom) {
                    HStack {
                        if let color = decision.color { ColorDot(label: color) }
                        if decision.stars > 0 { Label("\(decision.stars)", systemImage: "star.fill").foregroundStyle(.white).shadow(radius: 2) }
                        if model.photos[id]?.copyOf != nil {
                            Image(systemName: "square.on.square.fill").foregroundStyle(.white).shadow(radius: 2).help("Virtuelle Kopie").accessibilityLabel("Virtuelle Kopie")
                        }
                        Spacer()
                        if let warning = model.warnings[id], decision.verdict != .reject {
                            Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.palette).foregroundStyle(.black, .yellow)
                                .help(warning.text).accessibilityLabel(warning.text)
                        }
                        if let symbol = decision.verdict.symbol {
                            Image(systemName: symbol).symbolRenderingMode(.palette).foregroundStyle(.white, decision.verdict.color)
                        }
                    }
                    .padding(6)
                }
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 4).opacity(isPicked ? 1 : 0) }
        }
        .buttonStyle(.plain)
        .id(id)
        .accessibilityLabel("\(model.photos[id]?.baseName ?? "Foto"), \(decision.verdict.title)")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .contextMenu {
            // On a picked photo the menu applies to all picked ones.
            let targets = isPicked ? model.selection ?? [id] : [id]
            Button("Behalten") { model.decide(.keep, for: targets) }
            Button("Ablehnen") { model.decide(.reject, for: targets) }
            Button("Auswahl zurücknehmen") { model.decide(.undecided, for: targets) }
            Menu("Sterne") { ForEach(0...5, id: \.self) { stars in Button(stars == 0 ? "Keine" : "\(stars)") { model.rate(stars, for: targets) } } }
            Menu("Farbmarke") {
                ForEach(ColorLabel.allCases) { color in Button(color.title) { model.mark(color, for: targets) } }
                Divider()
                Button("Keine") { model.mark(nil, for: targets) }
            }
            Divider()
            if !model.presets.isEmpty { Menu("Vorgabe anwenden") { ForEach(model.presets) { preset in Button(preset.name) { model.apply(preset, to: targets) } } } }
            Group {
                Button("Automatisch gerade richten") { model.reframe(targets, straightens: true) }
                Menu("Auf Personen zuschneiden") { ForEach(PortraitCrop.allCases) { crop in Button(crop.title) { model.reframe(targets, portrait: crop) } } }
            }
            .disabled(model.isBlocked)
            Button("Nach links drehen") { model.turn(targets, clockwise: false) }
            Button("Nach rechts drehen") { model.turn(targets, clockwise: true) }
            Divider()
            Button("Virtuelle Kopie anlegen") { model.addCopies(of: targets) }
            if targets.contains(where: { model.photos[$0]?.copyOf != nil }) { Button("Virtuelle Kopie löschen …") { model.removeCopies(targets) } }
        }
    }

    private func click(_ id: String) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.shift), let anchor, let from = model.visible.firstIndex(of: anchor), let to = model.visible.firstIndex(of: id) {
            model.selection = (model.selection ?? []).union(model.visible[min(from, to)...max(from, to)])
        } else if model.selection != nil || keys.contains(.command) {
            model.selection = (model.selection ?? []).symmetricDifference([id])
            anchor = id
        } else {
            model.click(id)
        }
    }

    private func bar(_ selection: Set<String>) -> some View {
        HStack {
            Text(selection.count == 1 ? "1 Foto ausgewählt" : "\(selection.count) Fotos ausgewählt").monospacedDigit()
            Button("Alle auswählen") { model.selection = Set(model.visible) }.disabled(selection.count == model.visible.count)
            Spacer()
            Group {
                Button("Ablehnen") { model.decide(.reject, for: selection) }
                Button("Behalten") { model.decide(.keep, for: selection) }.buttonStyle(.borderedProminent)
            }
            .disabled(selection.isEmpty)
        }
        .padding(12)
        .background(.bar)
    }
}
