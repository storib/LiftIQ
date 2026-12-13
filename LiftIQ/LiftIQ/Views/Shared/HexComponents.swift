import SwiftUI
import UIKit

// Shared Hexbar components (design system spec, "Components"). Content sits
// directly on `liftBackground`; these are the only containers, and a rounded
// block never sits inside another one.

// MARK: - Quiet action

/// Text-only secondary action: Body Semibold in `liftText`, 44 pt tall.
/// Sits in a centred row under the primary button (see `QuietActionRow`).
struct QuietActionButtonStyle: ButtonStyle {
    var color: Color = .liftText
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, weight: .semibold))
            .foregroundStyle(color)
            .frame(minHeight: LiftLayout.minTouchTarget)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == QuietActionButtonStyle {
    static var quietAction: QuietActionButtonStyle { QuietActionButtonStyle() }
}

/// A centred row of quiet actions, 28 pt apart.
struct QuietActionRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 28) { content }
            .buttonStyle(.quietAction)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Section label

/// UP NEXT, THIS WEEK. Muted, or accent for the one live item.
struct SectionLabel: View {
    let text: String
    var isLive = false

    init(_ text: String, isLive: Bool = false) {
        self.text = text
        self.isLive = isLive
    }

    var body: some View {
        Text(text)
            .hexStyle(.label)
            .foregroundStyle(isLive ? Color.accentColor : Color.liftTextMuted)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Coach block

/// The coach speaking: plum block, radius 20, padding 20. COACH label in
/// accent, a Display M headline, one short paragraph in Body L. No icon.
/// Put key numbers in accent bold by passing an `AttributedString`, or use
/// `CoachText` markup (`**140 lb**` renders accent bold).
struct CoachBlock<Actions: View>: View {
    let headline: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space12) {
            Text("Coach")
                .hexStyle(.coachLabel)
                .foregroundStyle(Color.accentColor)
            Text(headline)
                .hexStyle(.displayM)
                .foregroundStyle(Color.liftText)
                .fixedSize(horizontal: false, vertical: true)
            CoachText(message)
            actions
        }
        .padding(LiftLayout.blockPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.liftCoach)
        .clipShape(RoundedRectangle(cornerRadius: LiftLayout.blockRadius))
        .accessibilityElement(children: .contain)
    }
}

extension CoachBlock where Actions == EmptyView {
    init(headline: String, message: String) {
        self.init(headline: headline, message: message) { EmptyView() }
    }
}

/// Coach body text in Body L. `**…**` spans render in accent bold, so key
/// numbers stand out without the caller building attributed strings.
struct CoachText: View {
    let raw: String

    init(_ raw: String) { self.raw = raw }

    var body: some View {
        Text(Self.attributed(raw))
            .hexStyle(.bodyL)
            .foregroundStyle(Color.liftText)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func attributed(_ raw: String) -> AttributedString {
        var result = AttributedString()
        let parts = raw.components(separatedBy: "**")
        for (index, part) in parts.enumerated() {
            var run = AttributedString(part)
            if index % 2 == 1 {
                run.swiftUI.foregroundColor = .liftAccent
                run.swiftUI.font = .system(.body, weight: .bold)
            }
            result += run
        }
        return result
    }
}

// MARK: - Coach toast

/// One line of coach feedback: plum, radius 16, an orange check. Slides in
/// from the top, stays 3.5 s, never blocks input. Present with
/// `.coachToast(message:)`.
struct CoachToast: View {
    let message: String
    var systemImage = "checkmark"

    var body: some View {
        HStack(spacing: LiftLayout.space12) {
            Image(systemName: systemImage)
                .font(.system(.subheadline, weight: .bold))
                .foregroundStyle(Color.accentColor)
            Text(CoachText.attributed(message))
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(Color.liftText)
                .lineLimit(3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LiftLayout.space16)
        .padding(.vertical, LiftLayout.space12)
        .background(Color.liftCoach)
        .clipShape(RoundedRectangle(cornerRadius: LiftLayout.controlRadius))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message.replacingOccurrences(of: "**", with: ""))
    }
}

private struct CoachToastModifier: ViewModifier {
    @Binding var message: String?
    var duration: Duration = .seconds(3.5)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let message {
                CoachToast(message: message)
                    .padding(.horizontal, LiftLayout.workoutMargin)
                    .padding(.top, LiftLayout.space8)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .onTapGesture { self.message = nil }
                    .task(id: message) {
                        UIAccessibility.post(notification: .announcement, argument: message.replacingOccurrences(of: "**", with: ""))
                        try? await Task.sleep(for: duration)
                        if self.message == message { self.message = nil }
                    }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.75), value: message)
    }
}

extension View {
    /// Shows a coach toast while `message` is non-nil, then clears it.
    func coachToast(message: Binding<String?>) -> some View {
        modifier(CoachToastModifier(message: message))
    }
}

// MARK: - List row

/// Number in Numeral M muted, name in Body, detail in Secondary, hairline
/// below. The whole row is the tap target when wrapped in a Button.
struct HexListRow<Trailing: View>: View {
    var number: String?
    let title: String
    var detail: String?
    var showsHairline = true
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: LiftLayout.space16) {
                if let number {
                    Text(number)
                        .hexStyle(.numeralM)
                        .foregroundStyle(Color.liftTextMuted)
                        .frame(minWidth: 24, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .hexStyle(.body)
                        .foregroundStyle(Color.liftText)
                    if let detail {
                        Text(detail)
                            .hexStyle(.secondary)
                            .foregroundStyle(Color.liftTextMuted)
                    }
                }
                Spacer(minLength: LiftLayout.space8)
                trailing
            }
            .padding(.vertical, LiftLayout.space12)
            .frame(minHeight: LiftLayout.minTouchTarget)
            if showsHairline { Hairline() }
        }
        .contentShape(Rectangle())
    }
}

extension HexListRow where Trailing == EmptyView {
    init(number: String? = nil, title: String, detail: String? = nil, showsHairline: Bool = true) {
        self.init(number: number, title: title, detail: detail, showsHairline: showsHairline) { EmptyView() }
    }
}

/// 1 pt divider in `liftLine`.
struct Hairline: View {
    var body: some View {
        Rectangle()
            .fill(Color.liftLine)
            .frame(height: LiftLayout.hairline)
            .accessibilityHidden(true)
    }
}

// MARK: - Bottom sheet

/// Sheet content shell: raised surface, Display M title, rows of 56 pt with
/// hairlines. Present inside `.sheet` and apply `.hexSheet()` to the sheet.
struct HexSheet<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: LiftLayout.space16) {
            Text(title)
                .hexStyle(.displayM)
                .foregroundStyle(Color.liftText)
                .padding(.top, LiftLayout.space24)
            content
        }
        .padding(.horizontal, LiftLayout.workoutMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A 56 pt tappable row for sheets.
struct HexSheetRow: View {
    let title: String
    var systemImage: String?
    var detail: String?
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            VStack(spacing: 0) {
                HStack(spacing: LiftLayout.space12) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .frame(width: 24)
                            .foregroundStyle(role == .destructive ? Color.liftDanger : Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .hexStyle(.bodyL)
                            .foregroundStyle(role == .destructive ? Color.liftDanger : Color.liftText)
                        if let detail {
                            Text(detail)
                                .hexStyle(.secondary)
                                .foregroundStyle(Color.liftTextMuted)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 56)
                Hairline()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Raised surface, grabber and 28 pt top corners for a bottom sheet.
    func hexSheet() -> some View {
        self
            .presentationBackground(Color.liftSurfaceRaised)
            .presentationCornerRadius(LiftLayout.sheetRadius)
            .presentationDragIndicator(.visible)
    }
}

// MARK: - Tab bar

enum HexAppearance {
    /// Background tab bar with a hairline on top; selected tab in accent,
    /// others in `liftTextMuted`. UIKit appearance, so it covers every
    /// TabView. Call once at launch.
    static func apply() {
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(Color.liftBackground)
        tab.shadowColor = UIColor(Color.liftLine)
        let muted = UIColor(Color.liftTextMuted)
        let accent = UIColor(Color.liftAccent)
        let font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        for item in [tab.stackedLayoutAppearance, tab.inlineLayoutAppearance, tab.compactInlineLayoutAppearance] {
            item.normal.iconColor = muted
            item.normal.titleTextAttributes = [.foregroundColor: muted, .font: font]
            item.selected.iconColor = accent
            item.selected.titleTextAttributes = [.foregroundColor: accent, .font: font]
        }
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab

        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(Color.liftBackground)
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.foregroundColor: UIColor(Color.liftText)]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor(Color.liftText)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
    }
}
