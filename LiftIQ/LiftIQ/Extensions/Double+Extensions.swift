import Foundation

extension Double {
    func formatted(decimals: Int = 1) -> String {
        // Judge "whole" at the printed precision: a pound weight that went
        // through kg comes back as 375.00000000000006 and must read "375".
        let scale = pow(10, Double(decimals))
        let shown = (self * scale).rounded() / scale
        if shown == floor(shown) {
            return String(format: "%.0f", shown)
        }
        return String(format: "%.\(decimals)f", self)
    }

    /// Formats a kg value in the given unit system, delegating the conversion
    /// to `UnitConversionService` (the single source of truth for factors).
    func asWeight(unit: UnitSystem) -> String {
        let value = UnitConversionService.convertWeight(self, to: unit)
        return "\(value.formatted()) \(UnitConversionService.weightLabel(for: unit))"
    }
}
