import Accelerate
import FramIQCore

public enum Similarity {
    /// Cosine similarity, 0 when the vectors do not match in size.
    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let norm = (vDSP.sumOfSquares(a) * vDSP.sumOfSquares(b)).squareRoot()
        return norm > 0 ? Double(vDSP.dot(a, b) / norm) : 0
    }

    /// Share of equal bits in two 64-bit image hashes.
    public static func hash(_ a: UInt64, _ b: UInt64) -> Double {
        1 - Double((a ^ b).nonzeroBitCount) / 64
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let norm = vDSP.sumOfSquares(v).squareRoot()
        return norm > 0 ? vDSP.divide(v, norm) : v
    }
}
