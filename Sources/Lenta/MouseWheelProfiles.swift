import LentaCore

enum WheelPreset: String, CaseIterable {
    case precise, balanced, smooth, fast

    var title: String {
        switch self {
        case .precise: L10n.tr("Точный")
        case .balanced: L10n.tr("Сбалансированный")
        case .smooth: L10n.tr("Плавный")
        case .fast: L10n.tr("Быстрый")
        }
    }

    var tuning: WheelInputTap.Profile {
        .init(reverse: false, smooth: self != .precise,
              response: WheelTuning.response(forDuration: self == .smooth ? 3 : 2), speed: 1,
              minimumStep: self == .precise ? 0 : 24, acceleratesSeries: self == .fast)
    }
}

enum ApplicationWheelProfile: String, CaseIterable, Codable {
    case inherit, precise, balanced, smooth, fast, reverseOnly, system

    var preset: WheelPreset? { WheelPreset(rawValue: rawValue) }
    var title: String {
        if let preset { return preset.title }
        switch self {
        case .inherit: return L10n.tr("Как в общих настройках")
        case .reverseOnly: return L10n.tr("Только реверс")
        case .system: return L10n.tr("Системная прокрутка")
        default: return rawValue
        }
    }
}

extension MouseScrollController {
    var selectedPreset: WheelPreset? {
        WheelPreset.allCases.first { preset in
            let tuning = preset.tuning
            return smooth == tuning.smooth && speed == tuning.speed && minimumStep == tuning.minimumStep
                && response == tuning.response && acceleratesSeries == tuning.acceleratesSeries
        }
    }

    func applyPreset(_ preset: WheelPreset) {
        let tuning = preset.tuning
        response = tuning.response
        speed = tuning.speed
        minimumStep = tuning.minimumStep
        smooth = tuning.smooth
        acceleratesSeries = tuning.acceleratesSeries
    }

    func effectiveWheelProfile(for bundleID: String?) -> WheelInputTap.Profile {
        let override = bundleID.flatMap { applicationProfiles[$0] } ?? .inherit
        let reversed = override == .reverseOnly || (reverse && override != .system)
        if temporarilyPrecise && override != .system {
            var tuning = WheelPreset.precise.tuning
            tuning.reverse = reversed
            return tuning
        }
        if var tuning = override.preset?.tuning {
            tuning.reverse = reverse
            return tuning
        }
        return .init(reverse: reversed, smooth: smooth && override == .inherit,
                     response: response, speed: speed, minimumStep: minimumStep,
                     acceleratesSeries: acceleratesSeries && override == .inherit)
    }
}
