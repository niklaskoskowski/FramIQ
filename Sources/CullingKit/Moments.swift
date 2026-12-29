import Foundation
import FramIQCore

/// What was going on, recognized from the contents of many photos in a row.
public enum Moment: String, Sendable, CaseIterable {
    case preparation = "Vorbereitung", ceremony = "Zeremonie", party = "Feier", meal = "Essen", stage = "Bühne"
    case racing = "Rennen", sport = "Sport", camp = "Camping", landscape = "Landschaft", city = "Stadt"

    /// Names of Apple's image classifier.
    public var labels: Set<String> {
        switch self {
        case .preparation: []
        case .ceremony: ["ceremony", "wedding", "bride", "groom", "bridesmaid", "wedding_dress", "graduation"]
        case .party: ["celebration", "dancing", "nightclub", "disco_ball", "deejay", "wedding_cake", "birthday_cake", "fireworks"]
        case .meal: ["restaurant", "food", "dessert", "tableware", "wine"]
        case .stage: ["concert", "performance", "entertainer", "singer", "orchestra", "musical_instrument", "auditorium", "theater"]
        case .racing: ["formula_one_car", "motorsport", "grand_prix", "nascar", "go_kart"]
        case .sport: ["athletics", "soccer", "football", "cycling", "skiing", "swimming", "gymnastics", "snowboarding"]
        case .camp: ["tent", "camping"]
        case .landscape: ["mountain", "hill", "lake", "ocean", "beach", "forest", "waterfall", "sunset_sunrise", "cliff", "shore"]
        case .city: ["cityscape", "street", "skyscraper", "storefront", "alley", "crosswalk"]
        }
    }

    /// Landscape and streets are in the background of nearly everything, so an event wins over them.
    var weight: Double { self == .landscape || self == .city ? 0.8 : 1 }
}

public struct MomentSection: Sendable, Hashable {
    /// `nil` where nothing typical was recognized.
    public var moment: Moment?
    public var photoIDs: [String]
}

public enum Moments {
    /// Splits a shoot into moments. Single photos that do not fit are smoothed out: a change of moment
    /// has to be backed by several photos, unless there was a break anyway.
    public static func sections(photos: [Photo], contents: [String: PhotoContent]) -> [MomentSection] {
        let photos = photos.filter { $0.capturedAt != nil }.sorted { ($0.capturedAt!, $0.id) < ($1.capturedAt!, $1.id) }
        guard !photos.isEmpty else { return [] }
        let states: [Moment?] = [nil] + Moment.allCases.filter { !$0.labels.isEmpty }
        // A shoot does not start in the middle of a moment for free, or the time before it would be swallowed.
        var sums = states.map { $0 == nil ? 0 : -1.0 }, origins: [[Int]] = []
        for (index, photo) in photos.enumerated() {
            let gap = index == 0 ? 3600 : photo.capturedAt!.timeIntervalSince(photos[index - 1].capturedAt!)
            let cost = gap > 3 * 3600 ? 0.5 : gap > 20 * 60 ? 1 : 2
            let labels = Set(contents[photo.id]?.labels ?? []), best = sums.indices.max { sums[$0] < sums[$1] }!
            var origin: [Int] = [], next: [Double] = []
            for (state, moment) in states.enumerated() {
                let stays = sums[state] >= sums[best] - cost
                origin.append(stays ? state : best)
                let evidence = moment.map { $0.labels.isDisjoint(with: labels) ? -0.3 : $0.weight } ?? 0
                next.append((stays ? sums[state] : sums[best] - cost) + evidence)
            }
            sums = next
            origins.append(origin)
        }
        var state = sums.indices.max { sums[$0] < sums[$1] }!, path = [Int](repeating: 0, count: photos.count)
        for index in photos.indices.reversed() { path[index] = state; state = origins[index][state] }

        var sections: [MomentSection] = [], starts: [Date] = [], ends: [Date] = []
        for (index, photo) in photos.enumerated() {
            let moment = states[path[index]], time = photo.capturedAt!
            if let last = sections.last, last.moment == moment, let end = ends.last, time.timeIntervalSince(end) <= 3 * 3600 {
                sections[sections.count - 1].photoIDs.append(photo.id)
                ends[ends.count - 1] = time
            } else {
                sections.append(MomentSection(moment: moment, photoIDs: [photo.id]))
                starts.append(time)
                ends.append(time)
            }
        }
        // No label shows someone getting ready, but what comes right before the first ceremony of a day is just that.
        for index in sections.indices.dropFirst() where sections[index].moment == .ceremony && sections[index - 1].moment == nil {
            if starts[index].timeIntervalSince(ends[index - 1]) < 3 * 3600, !sections[..<(index - 1)].indices.contains(where: { sections[$0].moment == .ceremony && starts[index].timeIntervalSince(ends[$0]) < 12 * 3600 }) {
                sections[index - 1].moment = .preparation
            }
        }
        return sections
    }
}
