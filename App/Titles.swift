import Engine
import SwiftUI

extension Verdict {
    var symbol: String? {
        switch self {
        case .undecided: nil
        case .keep: "checkmark.circle.fill"
        case .reject: "xmark.circle.fill"
        }
    }
    var color: Color { self == .keep ? .green : .red }
    var title: String {
        switch self {
        case .undecided: "Offen"
        case .keep: "Behalten"
        case .reject: "Abgelehnt"
        }
    }
}

extension GenreProfile {
    var title: String {
        switch self {
        case .wedding: "Hochzeit"
        case .balanced: "Ausgewogen"
        case .concert: "Konzert"
        case .animals: "Tiere"
        case .sports: "Sport"
        }
    }
}

extension DevicePlan.Processor {
    var title: String {
        switch self {
        case .neuralEngine: "Neural Engine"
        case .gpu: "GPU"
        case .cpu: "CPU"
        }
    }
}

extension LUTInput {
    var title: String {
        switch self {
        case .rec709: "Rec.709 (normale Fotos)"
        case .fLog2: "Fujifilm F-Log2"
        case .sLog3: "Sony S-Log3 (S-Gamut3.Cine)"
        }
    }
}

extension HueBand {
    var title: String {
        switch self {
        case .red: "Rot"
        case .orange: "Orange"
        case .yellow: "Gelb"
        case .green: "Grün"
        case .aqua: "Türkis"
        case .blue: "Blau"
        case .purple: "Violett"
        case .magenta: "Magenta"
        }
    }
}

extension SkinCast {
    var text: String {
        switch self {
        case .pink: "Hauttöne wirken rosa"
        case .yellow: "Hauttöne wirken zu gelb"
        case .green: "Hauttöne wirken grünlich"
        case .blue: "Hauttöne wirken bläulich"
        }
    }
}

extension LensCorrection.Source {
    var help: String {
        switch self {
        case .file: "Entfernt Verzeichnung, Farbsäume und dunkle Ecken mit den Daten aus dem RAW."
        case .database(let lens): "Entfernt Verzeichnung, Farbsäume und dunkle Ecken mit den Messdaten für das \(lens)."
        }
    }
}
