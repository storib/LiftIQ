import SwiftUI
import UIKit

/// Hexbar colour tokens ("Ember"), from the Hexbar design system spec.
/// The app runs in dark mode only (`UIUserInterfaceStyle = Dark` in
/// project.yml), so each token is a single value. Contrast measured on
/// `liftBackground` unless noted.
///
/// One accent does the work: orange marks the thing to do next and the
/// thing that changed; plum means the coach is speaking; everything else is
/// charcoal and off-white.
///
/// - `AccentColor` (asset, #F27D45, 7.0:1) — accent text and icons,
///   progress, suggested numbers, selected tab. **Never put white text on
///   it**; filled buttons use `liftButtonFill`.
/// - `liftButtonFill` (#C2491C) — the fill behind white text (4.9:1). At
///   most one filled orange button per screen.
/// - `liftCoach` (#451D57) — only for the coach block and coach toast
///   (12.0:1 with `liftText`, 5.0:1 with accent). Never generic cards.
/// - Completed work and personal records use accent, not green.
/// - No pale lavender text anywhere: it read as generic assistant styling.
///
/// Colours that only distinguish things (superset groups, the tutorial's
/// page tints, guidance chips) are deliberately left as system hues.
extension Color {
    // MARK: Surfaces

    /// Screen background and tab bar. #121013.
    static let liftBackground = hex(0x121013)
    /// The one card level: current-set panel, inset controls. #1C191D.
    static let liftSurface = hex(0x1C191D)
    /// Sheets, rest timer, Finish pill. #262127.
    static let liftSurfaceRaised = hex(0x262127)
    /// Hairlines, empty progress track, stepper borders. #332D35.
    static let liftLine = hex(0x332D35)

    // MARK: Text

    /// Primary text. #F6F1EE, 16.9:1.
    static let liftText = hex(0xF6F1EE)
    /// Secondary text, labels, completed rows. #A59DA5, 7.2:1.
    static let liftTextMuted = hex(0xA59DA5)

    // MARK: Accent and roles

    static let liftPrimary = Color.accentColor
    /// Accent as a literal, for places that can't read the asset (the
    /// widget extension, UIKit appearance). Same value as `AccentColor`.
    static let liftAccent = hex(0xF27D45)
    /// Fill behind white text on the primary button. #C2491C, 4.9:1 with white.
    static let liftButtonFill = hex(0xC2491C)
    /// The coach's voice: coach block and coach toast only. #451D57.
    static let liftCoach = hex(0x451D57)
    /// Small non-coach highlights: Apple Health dot, "adjusted" note,
    /// selected RPE. #CF8FE0, 7.8:1.
    static let liftSecondary = hex(0xCF8FE0)
    /// Destructive actions such as Abandon workout. #FF6B6B, 5.7:1 on
    /// `liftSurfaceRaised`.
    static let liftDanger = hex(0xFF6B6B)

    // MARK: Legacy names, mapped onto Ember

    /// The previous card colour; the same surface as `liftSurface`.
    static let liftCardBackground = liftSurface
    /// Completed work is orange, not green.
    static let liftSuccess = liftAccent
    /// Personal records use accent too.
    static let liftPR = liftAccent
    static let liftWarning = liftAccent
    /// Fill behind white text for attention actions (Resume, Finish at last set).
    static let liftWarningFill = liftButtonFill
    /// Background of an attention card.
    static let liftWarningSurface = liftSurfaceRaised

    static let warmUpSet = liftTextMuted
    static let workingSet = liftText

    private static func hex(_ value: UInt32) -> Color {
        Color(UIColor(hex: value))
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Spacing, shape and size tokens from the Hexbar spec. Content sits on the
/// background separated by space and hairlines; a rounded block never sits
/// inside another one.
enum LiftLayout {
    // Space scale: every gap comes from these.
    static let space4: CGFloat = 4
    static let space8: CGFloat = 8
    static let space12: CGFloat = 12
    static let space16: CGFloat = 16
    static let space24: CGFloat = 24
    static let space32: CGFloat = 32
    static let space40: CGFloat = 40

    /// Left and right content edge on Today.
    static let screenMargin: CGFloat = 24
    /// Left and right content edge in workout mode.
    static let workoutMargin: CGFloat = 20
    /// Between major blocks on Today (32 to 40).
    static let sectionGap: CGFloat = 32

    /// Primary button, toast.
    static let controlRadius: CGFloat = 16
    /// Coach block and other blocks.
    static let blockRadius: CGFloat = 20
    /// Current-set panel.
    static let panelRadius: CGFloat = 24
    /// Rest timer bar.
    static let floatingRadius: CGFloat = 22
    /// Bottom sheets, top corners only.
    static let sheetRadius: CGFloat = 28
    /// The legacy `.liftCard()` shape; now the block radius.
    static let cardRadius: CGFloat = blockRadius
    static let cardPadding: CGFloat = 16
    static let blockPadding: CGFloat = 20

    /// Row separators and section dividers, drawn in `liftLine`.
    static let hairline: CGFloat = 1
    /// Every tappable control.
    static let minTouchTarget: CGFloat = 44
    /// Start workout, Complete set.
    static let primaryButtonHeight: CGFloat = 58
}

extension View {
    /// Standard neutral card. An attention surface (`.liftWarningSurface`)
    /// only for things that need action now — a session left running, not a
    /// suggestion.
    func liftCard(attention surface: Color? = nil) -> some View {
        padding(LiftLayout.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surface ?? Color.liftCardBackground)
            .clipShape(RoundedRectangle(cornerRadius: LiftLayout.cardRadius))
    }
}

extension View {
    /// Puts a List or Form on `liftBackground` instead of the system's
    /// grouped near-black, so it doesn't sit next to the Hexbar surfaces as
    /// a slightly different black.
    func hexListBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.liftBackground)
    }
}

/// The primary button: full width, 58 pt, radius 16, white Body L Bold on
/// `liftButtonFill` (or another fill that clears 4.5:1 with white). Scales
/// to 98% while pressed. At most one per screen.
struct LiftFilledButtonStyle: ButtonStyle {
    var fill: Color = .liftButtonFill
    var font: Font = .system(.body, weight: .bold)
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .frame(maxWidth: .infinity, minHeight: LiftLayout.primaryButtonHeight)
            .background(fill)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: LiftLayout.controlRadius))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.5)
    }
}

extension ButtonStyle where Self == LiftFilledButtonStyle {
    static var liftFilled: LiftFilledButtonStyle { LiftFilledButtonStyle() }
    static func liftFilled(fill: Color, font: Font = .system(.body, weight: .bold)) -> LiftFilledButtonStyle {
        LiftFilledButtonStyle(fill: fill, font: font)
    }
}

/// Secondary full-width button: accent text on a 12% accent tint (4.8:1
/// light, 5.4:1 dark). For actions inside supporting cards, so they never
/// out-shout the screen's one filled button.
struct LiftTintedButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.accentColor.opacity(0.12))
            .foregroundStyle(Color.accentColor)
            .clipShape(RoundedRectangle(cornerRadius: LiftLayout.controlRadius))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
    }
}

extension ButtonStyle where Self == LiftTintedButtonStyle {
    static var liftTinted: LiftTintedButtonStyle { LiftTintedButtonStyle() }
}
