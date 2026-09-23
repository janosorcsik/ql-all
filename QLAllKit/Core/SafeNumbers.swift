import Foundation

// Every number here comes out of a file someone else wrote. Swift traps on
// overflow and on out-of-range float conversion, and a trap inside a Quick
// Look extension is a crash for every file the process was serving. These
// helpers clamp instead.

extension Int64 {
    /// `self + other`, pinned to `Int64.max` / `Int64.min` instead of trapping.
    public func saturatingAdd(_ other: Int64) -> Int64 {
        let (sum, overflow) = addingReportingOverflow(other)
        guard overflow else { return sum }
        return other > 0 ? .max : .min
    }

    /// Converts a `Double`, clamping to the representable range; `nil` for NaN.
    public init?(clamping value: Double) {
        guard !value.isNaN else { return nil }
        if value >= 9.2e18 { self = .max }
        else if value <= -9.2e18 { self = .min }
        else { self = Int64(value) }
    }
}

extension Int {
    /// `self + other`, pinned to `Int.max` / `Int.min` instead of trapping.
    public func saturatingAdd(_ other: Int) -> Int {
        let (sum, overflow) = addingReportingOverflow(other)
        guard overflow else { return sum }
        return other > 0 ? .max : .min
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
