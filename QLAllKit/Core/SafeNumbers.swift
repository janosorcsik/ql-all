import Foundation

// Numbers from untrusted files: clamp instead of trapping, since a trap
// crashes the extension for every file it serves.

extension FixedWidthInteger {
    public func saturatingAdd(_ other: Self) -> Self {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? (other > 0 ? .max : .min) : sum
    }
}

extension Int64 {
    /// `nil` for NaN.
    public init?(clamping value: Double) {
        guard !value.isNaN else { return nil }
        // 2^63 is the first Double that `Int64(_:)` would trap on.
        self = value >= 0x1p63 ? .max : value <= -0x1p63 ? .min : Int64(value)
    }
}

extension Double {
    /// Finite, non-negative and under ~31 years; anything else is broken or hostile.
    public var plausibleSeconds: Double? {
        guard isFinite, self >= 0, self < 1e9 else { return nil }
        return self
    }
}
