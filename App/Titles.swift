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
        case .portrait: "Porträt"
        case .family: "Familie"
        case .newborn: "Neugeborene"
        case .boudoir: "Boudoir"
        case .school: "Schule"
        case .balanced: "Ausgewogen"
        case .concert: "Konzert"
        case .animals: "Tiere"
        case .sports: "Sport"
        }
    }
}

extension ColorLabel {
    var title: String {
        switch self {
        case .red: "Rot"
        case .yellow: "Gelb"
        case .green: "Grün"
        case .blue: "Blau"
        case .purple: "Violett"
        }
    }
    var color: Color {
        switch self {
        case .red: .red
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }
}

extension AppModel.ClickAction {
    var title: String {
        switch self {
        case .open: "Foto öffnen"
        case .verdict(.keep): "Behalten"
        case .verdict: "Ablehnen"
        case .stars(let stars): stars == 1 ? "1 Stern" : "\(stars) Sterne"
        case .color(let color): color.title
        }
    }
}

/// The color mark of a photo, wherever photos are shown small.
struct ColorDot: View {
    let label: ColorLabel
    var body: some View {
        Circle().fill(label.color).strokeBorder(.white, lineWidth: 1.5).frame(width: 14, height: 14)
            .shadow(radius: 1).accessibilityLabel("Farbmarke \(label.title)")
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

extension AdjustmentPart {
    var title: String {
        switch self {
        case .light: "Licht"
        case .whiteBalance: "Weißabgleich"
        case .color: "Farbe"
        case .detail: "Schärfe und Rauschen"
        case .look: "LUT und Look der Kamera"
        case .effects: "Vignette und Körnung"
        case .subject: "Motiv und Hintergrund"
        case .retouch: "Retusche"
        case .masks: "Gemalte Masken"
        case .framing: "Zuschnitt und Drehung"
        }
    }
    var contents: String {
        switch self {
        case .light: "Belichtung, Kontrast, Lichter, Tiefen, Weiß, Schwarz und Tonkurve"
        case .whiteBalance: "Temperatur und Tönung"
        case .color: "Dynamik, Sättigung, einzelne Farben und Farben für Tiefen, Mitten und Lichter"
        case .retouch: "Haut, Augen und Zähne, ohne einzelne Flecken"
        default: title
        }
    }
}

extension PortraitCrop {
    var title: String {
        switch self {
        case .close: "Kopf und Schultern"
        case .half: "Oberkörper"
        case .full: "Ganze Person"
        }
    }
}

extension WhiteBalance.Light {
    var title: String {
        switch self {
        case .tungsten: "Kunstlicht"
        case .fluorescent: "Leuchtstoffröhre"
        case .daylight: "Tageslicht"
        case .flash: "Blitz"
        case .cloudy: "Bewölkt"
        case .shade: "Schatten"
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
