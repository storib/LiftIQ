import SwiftUI
import CoreText

/// Hexbar type: Barlow Condensed (bundled, SIL Open Font License, see
/// Resources/BarlowCondensed-OFL.txt) for headlines and numbers, the system
/// font for everything else. Every style scales with Dynamic Type through
/// `relativeTo:`. The display face is for short lines only: headlines,
/// numbers, the coach label. Never set a paragraph in it.
///
/// Apply a style with `.hexStyle(.displayXL)`, which also sets the case,
/// tracking, digit spacing and Dynamic Type cap the spec calls for. The bare
/// fonts (`Font.hexDisplay(_:relativeTo:)`) are there for one-offs.
enum HexFonts {
    static let displayBold = "BarlowCondensed-Bold"
    static let displaySemiBold = "BarlowCondensed-SemiBold"

    private static let files = ["BarlowCondensed-Bold", "BarlowCondensed-SemiBold"]

    /// Runs once per process (static initialisers are lazy and thread-safe).
    private static let registration: Void = {
        for name in files {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else {
                assertionFailure("Missing bundled font \(name).ttf")
                continue
            }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    /// Registers the bundled display faces for this process. Runtime
    /// registration keeps the Info.plist generated (no UIAppFonts list to
    /// keep in sync). Safe to call more than once.
    static func register() {
        _ = registration
    }
}

extension Font {
    /// Barlow Condensed Bold at `size`, scaling like `textStyle`.
    static func hexDisplay(_ size: CGFloat, relativeTo textStyle: Font.TextStyle) -> Font {
        .custom(HexFonts.displayBold, size: size, relativeTo: textStyle)
    }

    /// Barlow Condensed SemiBold at `size`, scaling like `textStyle`.
    static func hexDisplaySemiBold(_ size: CGFloat, relativeTo textStyle: Font.TextStyle) -> Font {
        .custom(HexFonts.displaySemiBold, size: size, relativeTo: textStyle)
    }
}

/// The eleven text styles of the Hexbar spec.
enum HexTextStyle: CaseIterable {
    /// 64, display bold, uppercase. Workout name on Today, celebration headline.
    case displayXL
    /// 72, display bold, tabular. Weight and reps of the current set.
    case numeralXL
    /// 40, display bold, uppercase. Active exercise name.
    case displayL
    /// 34, display bold, uppercase. Coach headline, stat numbers, sheet titles.
    case displayM
    /// 22, display semibold, tabular. Set table values, small figures.
    case numeralM
    /// 15, display bold, uppercase, 16% tracking. The word COACH.
    case coachLabel
    /// 17, system medium. Coach text; button labels use `.bold()`.
    case bodyL
    /// 15, system medium. List rows; quiet actions use `.semibold`.
    case body
    /// 13, system regular. Supporting lines, units, hints.
    case secondary
    /// 12, system semibold, uppercase, 12% tracking. UP NEXT, THIS WEEK.
    case label
    /// 11, system semibold. Tab bar labels.
    case tab

    var font: Font {
        switch self {
        case .displayXL: return .hexDisplay(64, relativeTo: .largeTitle)
        case .numeralXL: return .hexDisplay(72, relativeTo: .largeTitle)
        case .displayL: return .hexDisplay(40, relativeTo: .title)
        case .displayM: return .hexDisplay(34, relativeTo: .title2)
        case .numeralM: return .hexDisplaySemiBold(22, relativeTo: .title3)
        case .coachLabel: return .hexDisplay(15, relativeTo: .subheadline)
        case .bodyL: return .system(.body, weight: .medium)
        case .body: return .system(.subheadline, weight: .medium)
        case .secondary: return .system(.footnote)
        case .label: return .system(.caption, weight: .semibold)
        case .tab: return .system(.caption2, weight: .semibold)
        }
    }

    /// Point size, used to turn the spec's percentage tracking into points.
    var size: CGFloat {
        switch self {
        case .displayXL: return 64
        case .numeralXL: return 72
        case .displayL: return 40
        case .displayM: return 34
        case .numeralM: return 22
        case .coachLabel: return 15
        case .bodyL: return 17
        case .body: return 15
        case .secondary: return 13
        case .label: return 12
        case .tab: return 11
        }
    }

    var isUppercase: Bool {
        switch self {
        case .displayXL, .displayL, .displayM, .coachLabel, .label: return true
        default: return false
        }
    }

    /// Letter spacing as a fraction of the size.
    var trackingFraction: CGFloat {
        switch self {
        case .coachLabel: return 0.16
        case .label: return 0.12
        default: return 0
        }
    }

    /// Numbers that change in place must not jitter.
    var usesTabularDigits: Bool {
        switch self {
        case .numeralXL, .numeralM, .displayM: return true
        default: return false
        }
    }

    /// The two giant styles stop growing at xxLarge so they can't break
    /// the layout.
    var capsDynamicType: Bool {
        self == .displayXL || self == .numeralXL
    }

    /// Display XL sets tight (0.95). SwiftUI has no line-height control, so
    /// this is negative line spacing for multi-line headlines.
    var lineSpacing: CGFloat {
        self == .displayXL ? -size * 0.05 : 0
    }
}

private struct HexStyleModifier: ViewModifier {
    let style: HexTextStyle

    func body(content: Content) -> some View {
        content
            .font(style.font)
            .tracking(style.size * style.trackingFraction)
            .textCase(style.isUppercase ? .uppercase : nil)
            .lineSpacing(style.lineSpacing)
            .modifier(TabularDigits(enabled: style.usesTabularDigits))
            .modifier(DynamicTypeCap(enabled: style.capsDynamicType))
    }
}

private struct TabularDigits: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.monospacedDigit() } else { content }
    }
}

private struct DynamicTypeCap: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.dynamicTypeSize(...DynamicTypeSize.xxLarge) } else { content }
    }
}

extension View {
    /// Applies a Hexbar text style: font, case, tracking, digit spacing and
    /// Dynamic Type cap.
    func hexStyle(_ style: HexTextStyle) -> some View {
        modifier(HexStyleModifier(style: style))
    }
}
