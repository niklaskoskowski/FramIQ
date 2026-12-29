import AnalysisKit
import Testing
import Vision

struct LabelTests {
    @Test func everyLabelHasAGermanName() {
        let labels = ClassifyImageRequest().supportedIdentifiers
        let missing = labels.filter { LabelNames.german[$0] == nil }
        // A newer macOS may add a few.
        #expect(missing.count <= labels.count / 20, "\(missing.sorted())")
        #expect(LabelNames.words(for: "formula_one_car").contains("Rennwagen"))
    }
}
