import Foundation

// Every number here comes out of a file someone else wrote. Swift traps on
// overflow and on out-of-range float conversion, and a trap inside a Quick
// Look extension is a crash for every file the process was serving. These
// helpers clamp instead.

extension FixedWidthInteger {
    /// `self + other`, pinned to `.max` / `.min` instead of trapping.
    public func saturatingAdd(_ other: Self) -> Self {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? (other > 0 ? .max : .min) : sum
    }
}

extension Int64 {
    /// Converts a `Double`, clamping to the representable range; `nil` for NaN.
    public init?(clamping value: Double) {
        guard !value.isNaN else { return nil }
        // 2^63 is the first Double that `Int64(_:)` would trap on.
        self = value >= 0x1p63 ? .max : value <= -0x1p63 ? .min : Int64(value)
    }
}

extension Double {
    /// Seconds from a file header that are safe to format as a timecode:
    /// finite, not negative, and below about 31 years. Anything else is a
    /// broken or hostile value, not a real duration.
    public var plausibleSeconds: Double? {
        guard isFinite, self >= 0, self < 1e9 else { return nil }
        return self
    }
}
