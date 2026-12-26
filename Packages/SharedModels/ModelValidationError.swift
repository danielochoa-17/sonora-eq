/// Describes why a model value was rejected.
public enum ModelValidationError: Error, Equatable, Sendable {
    case notFinite(field: String)
    case outOfRange(field: String, value: Double, allowed: ClosedRange<Double>)
    case emptyName
}

func validate(_ value: Double, field: String, in allowed: ClosedRange<Double>) throws {
    guard value.isFinite else {
        throw ModelValidationError.notFinite(field: field)
    }
    guard allowed.contains(value) else {
        throw ModelValidationError.outOfRange(field: field, value: value, allowed: allowed)
    }
}
