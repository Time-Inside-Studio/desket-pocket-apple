import Foundation

nonisolated enum WidgetAvatarMode: String, CaseIterable, Codable {
    case large, bust, full
    var label: String {
        switch self {
        case .large: "大头像"
        case .bust: "上半身"
        case .full: "全身"
        }
    }

    /// Height in pixels from the top of the nontransparent bounds. Ratios are height / width.
    func cropHeight(width: Int, height: Int) -> Int {
        let aspect = Float(height) / Float(width)
        let targetAspect: Float
        switch self {
        case .large:
            // Only legacy snapshots and Live Activities need this fallback.
            guard aspect > 1.45 else { return height }
            targetAspect = 1.25
        case .bust:
            guard aspect > 1 else { return height }
            targetAspect = 0.85
        case .full:
            return height
        }
        return max(1, Int((Float(width) * targetAspect).rounded()))
    }
}
