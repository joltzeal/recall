import AppKit
import SwiftUI
import SwiftStreamingMarkdown

extension Color {
    init(rgb: UInt32) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }

    init(rgb: UInt32, increasedContrast: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let value = switch appearance.name {
            case .accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua,
                 .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark:
                increasedContrast
            default: rgb
            }
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

/// The six swatches come from the same colors used by the workspace, including status indicators.
struct ColorPreset: Identifiable, Sendable {
    let id: String
    private let nameKey: String
    var name: String { L10n.text(nameKey) }
    let canvas, surface, modal, input, toast: Color
    let ink, secondary, muted, dim, nav: Color
    let accent, focus, primary: Color
    let link, success, warning, lilac, gold, orange, sky: Color
    let panelHighlight: Color
    var action: Color { ink.opacity(0.09) }
    var hover: Color { ink.opacity(0.065) }
    var selected: Color { focus.opacity(0.14) }
    var outline: Color { ink.opacity(0.14) }
    var mediaInk: Color { .white }

    var swatches: [Color] { [surface, focus, success, warning, lilac, ink] }
    var keywords: String { L10n.searchTerms(nameKey) + " " + id.replacingOccurrences(of: "-", with: " ") }

    static func matching(_ query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return builtins.filter { preset in
            words.allSatisfy { preset.keywords.localizedStandardContains(String($0)) }
        }
    }

    static func selected(_ id: String) -> Self {
        builtins.first { $0.id == id } ?? graphite
    }

    static let graphite = Self("graphite", "石墨（默认）", surface: 0x151617, ink: 0xe6e6e7, muted: 0x999a9f,
                               focus: 0xa6aeff, success: 0x73c6a6, warning: 0xff9999, lilac: 0xc19df1,
                               link: 0x76c5cf, gold: 0xe8b94f)

    static let builtins: [Self] = [
        graphite,
        Self("turquoise", "松石", surface: 0x102221, ink: 0xe1f4ee, muted: 0x9bb8b4,
             focus: 0x66e0c5, success: 0xa3da8d, warning: 0xff968e, lilac: 0xb9afff,
             link: 0x72ccee, gold: 0xf3c872),
        Self("amber", "琥珀", surface: 0x261f19, ink: 0xf6ebdc, muted: 0xbda994,
             focus: 0xffc272, success: 0xb9d28d, warning: 0xff9381, lilac: 0xd8a3d9,
             link: 0x85cbd1, gold: 0xe6d27e),
        Self("sakura", "晚樱", surface: 0x281e28, ink: 0xf8e9ef, muted: 0xc0a6b4,
             focus: 0xffa7c9, success: 0x90deba, warning: 0xff9385, lilac: 0xc6a3ff,
             link: 0x88cee5, gold: 0xf7c581),
        Self("aquarium", "Aquarium", surface: 0x252632, ink: 0xd9dfeb, muted: 0xa6adbf,
             focus: 0xc3d6fa, success: 0xb2daa3, warning: 0xf4afaf, lilac: 0xf6bce2,
             link: 0x99d3df, gold: 0xefce98),
        Self("catppuccin", "Catppuccin", surface: 0x1e1e2e, ink: 0xcdd6f4, muted: 0xa6adc8,
             focus: 0xcba6f7, success: 0xa6e3a1, warning: 0xf38ba8, lilac: 0xf5c2e7,
             link: 0x89dceb, gold: 0xf9e2af),
        Self("everforest", "Everforest", surface: 0x24312f, ink: 0xe2dfc9, muted: 0xadb8ab,
             focus: 0xa7c080, success: 0x83c6ae, warning: 0xec8c8c, lilac: 0xd699b6,
             link: 0x8ac4ce, gold: 0xe1c384),
        Self("gruvbox", "Gruvbox", surface: 0x282828, ink: 0xebdbb2, muted: 0xbdae93,
             focus: 0xfeac60, success: 0xb8bb5c, warning: 0xfb8374, lilac: 0xd799b3,
             link: 0x83c5ae, gold: 0xfabd2f),
        Self("nord", "Nord", surface: 0x242d3b, ink: 0xe5e9f0, muted: 0xa7b6ca,
             focus: 0x88c0d0, success: 0xa3be8c, warning: 0xe9919d, lilac: 0xc3a5c3,
             link: 0x98b9ee, gold: 0xebcb8b),
        Self("rose-pine", "Rosé Pine", surface: 0x191724, ink: 0xe0def4, muted: 0xaaa7bf,
             focus: 0xebbcba, success: 0x9ccfd8, warning: 0xef809e, lilac: 0xc4a7e7,
             link: 0x8bc8df, gold: 0xf6c177),
        Self("tokyo-night", "Tokyo Night", surface: 0x191d2e, ink: 0xcbd6ff, muted: 0x9daacf,
             focus: 0x80aaff, success: 0x9ece6a, warning: 0xff829c, lilac: 0xbb9af7,
             link: 0x7dcfff, gold: 0xe0af68),
        Self("midnight", "Midnight", surface: 0x0c0d10, ink: 0xf0f1f5, muted: 0xa1a4b0,
             focus: 0xe2e6f0, success: 0x9fceb5, warning: 0xf09d9d, lilac: 0xc5b7df,
             link: 0x99bfdf, gold: 0xe1ca94)
    ]

    private init(_ id: String, _ name: String, surface: UInt32, ink: UInt32, muted: UInt32,
                 focus: UInt32, success: UInt32, warning: UInt32, lilac: UInt32, link: UInt32, gold: UInt32) {
        self.id = id
        self.nameKey = name
        // Mix in sRGB once, keeping the same steps between surfaces for every preset.
        func mix(_ a: UInt32, _ b: UInt32, _ amount: Double) -> UInt32 {
            func channel(_ shift: Int) -> UInt32 {
                let start = Double((a >> shift) & 255)
                let end = Double((b >> shift) & 255)
                return UInt32((start + (end - start) * amount).rounded()) << shift
            }
            return channel(16) | channel(8) | channel(0)
        }

        self.canvas = Color(rgb: mix(surface, 0, 0.28))
        self.surface = Color(rgb: surface)
        self.modal = Color(rgb: mix(surface, ink, 0.026))
        self.input = Color(rgb: mix(surface, ink, 0.06))
        self.toast = Color(rgb: mix(surface, ink, 0.09))
        self.panelHighlight = Color(rgb: mix(surface, focus, 0.11))
        self.ink = Color(rgb: ink, increasedContrast: 0xffffff)
        let secondary = mix(muted, ink, 0.52)
        self.secondary = Color(rgb: secondary, increasedContrast: ink)
        self.muted = Color(rgb: muted, increasedContrast: secondary)
        self.dim = Color(rgb: mix(muted, surface, 0.06), increasedContrast: secondary)
        self.nav = Color(rgb: mix(muted, ink, 0.14), increasedContrast: ink)
        self.accent = Color(rgb: mix(focus, surface, 0.16))
        self.focus = Color(rgb: focus, increasedContrast: mix(focus, 0xffffff, 0.55))
        self.primary = Color(rgb: mix(focus, 0xffffff, 0.20))
        self.link = Color(rgb: link)
        self.success = Color(rgb: success)
        self.warning = Color(rgb: warning)
        self.lilac = Color(rgb: lilac)
        self.gold = Color(rgb: gold)
        self.orange = Color(rgb: mix(gold, warning, 0.48))
        self.sky = Color(rgb: mix(0x79acff, focus, 0.24))
    }
}

extension EnvironmentValues {
    @Entry var recallTheme = ColorPreset.graphite
}

// Store the color role in view state and chart data. SwiftUI resolves it in the
// drawing window's environment, even when the content was loaded before a switch.
struct ThemeColor: ShapeStyle, View {
    private let role: KeyPath<ColorPreset, Color> & Sendable
    private let alpha: Double

    nonisolated init(_ role: KeyPath<ColorPreset, Color> & Sendable, alpha: Double = 1) {
        self.role = role
        self.alpha = alpha
    }

    nonisolated static let clear = ThemeColor(\.surface, alpha: 0)

    nonisolated func opacity(_ amount: Double) -> Self {
        Self(role, alpha: alpha * amount)
    }

    nonisolated func resolve(in environment: EnvironmentValues) -> Color {
        color(in: environment.recallTheme)
    }

    nonisolated func color(in preset: ColorPreset) -> Color {
        let color = preset[keyPath: role]
        return alpha == 1 ? color : color.opacity(alpha)
    }

    var body: some View { Rectangle().fill(self) }
}

enum Palette {
    static let canvas = ThemeColor(\.canvas)
    static let surface = ThemeColor(\.surface)
    static let ink = ThemeColor(\.ink)
    static let muted = ThemeColor(\.muted)
    static let dim = ThemeColor(\.dim)
    static let nav = ThemeColor(\.nav)
    static let glassInk = ink
    static let glassLabel = ink.opacity(0.82)
    static let glassShade = canvas.opacity(0.68)
    static let sidebarContrastShade = Color.black.opacity(0.38)
    static let railShade = Color.black.opacity(0.16)
    static let glassSelection = primary.opacity(0.96)
    static let sidebarHighlight = ink.opacity(0.08)
    static let glassSelectedInk = canvas
    static let secondary = ThemeColor(\.secondary)
    static let icon = secondary
    static let divider = ink.opacity(0.08)
    static let hover = ThemeColor(\.hover)
    static let conversationHover = ThemeColor(\.mediaInk, alpha: 0.15)
    static let pressed = focus.opacity(0.23)
    static let selected = ThemeColor(\.selected)
    static let action = ThemeColor(\.action)
    static let primary = ThemeColor(\.primary)
    static let section = ink.opacity(0.04)
    static let folderBack = ink.opacity(0.115)
    static let folderRim = ink.opacity(0.18)
    static func folderFace(_ theme: ColorPreset) -> LinearGradient {
        LinearGradient(stops: [
            .init(color: theme.surface.opacity(0.24), location: 0),
            .init(color: theme.surface.opacity(0.78), location: 0.48),
            .init(color: theme.surface.opacity(0.94), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
    static let accent = ThemeColor(\.accent)
    static let gold = ThemeColor(\.gold)
    static let toast = ThemeColor(\.toast)
    static let modal = ThemeColor(\.modal)
    static func floatingPanel(_ theme: ColorPreset) -> LinearGradient {
        LinearGradient(colors: [theme.panelHighlight, theme.modal, theme.surface],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let floatingRim = LinearGradient(
        colors: [Color.white.opacity(0.27), Color.white.opacity(0.12)],
        startPoint: .top, endPoint: .bottom
    )
    static let writingSurface = LinearGradient(
        colors: [Color.white.opacity(0.064), Color.white.opacity(0.028)],
        startPoint: .top, endPoint: .bottom
    )
    static let input = ThemeColor(\.input)
    static let outline = ThemeColor(\.outline)
    static let focus = ThemeColor(\.focus)
    static let warning = ThemeColor(\.warning)
    static let modalScrim = Color.black.opacity(0.42)
    static let mediaScrim = Color.black.opacity(0.94)
    static let mediaControl = Color.black.opacity(0.60)
    static let mediaInk = ThemeColor(\.mediaInk)
    static let mediaShade = Color.black
    static let railSurface = Color.black.opacity(0.19)
    static let railLabel = glassLabel
    static let railIndicator = primary
    static let keyOnLight = canvas.opacity(0.10)
    static let link = ThemeColor(\.link)
    static let tones = [link, ThemeColor(\.lilac), ThemeColor(\.success)]
}

enum IslandTheme {
    static let background = Color(rgb: 0x000000)
    static let indicator = Color.white.opacity(0.86)
    static let width: CGFloat = 422
    static let wing: CGFloat = 93
    static let actions: CGFloat = 36
    static let actionGap: CGFloat = 5
    static let rowInset: CGFloat = 10
    static let height: CGFloat = 30
    static let radius: CGFloat = 22
    static let shoulder: CGFloat = 6
    static let maxRows = 7
    static let previewRows = 2
    static let controlsHeight: CGFloat = 162 // Header, footer, three lines of feedback and insets.
    static let appIcon: CGFloat = 19
    static let buttonIcon: CGFloat = 13
    static let row: CGFloat = 54
    static let inset: CGFloat = 14
    static let signal = CGSize(width: 44, height: 18)
    static let fur = Color(rgb: 0xfff2dc)
    static let tabby = Color(rgb: 0xf7b366)
    static let puppy = Color(rgb: 0xc88a5b)
    static let nose = Color(rgb: 0xff8999)
    static let running = Color(red: 0.42, green: 0.91, blue: 0.98)
    static let approval = Color(red: 1, green: 0.73, blue: 0.32)
    static let done = Color(red: 0.46, green: 0.92, blue: 0.67)
    static let stopped = Color(red: 1, green: 0.46, blue: 0.46)
    static let idle = Color.white.opacity(0.55)
    static func schedule(paused: Bool, resting: Bool) -> AnimationTimelineSchedule {
        .animation(minimumInterval: resting ? 1.0 / 4 : 1.0 / 12, paused: paused)
    }
    static let hoverIn = Duration.milliseconds(110)
    static let hoverOut = Duration.milliseconds(190)
    static let actionIn = Duration.milliseconds(85)
    static let actionMotion = Animation.smooth(duration: 0.22)
    @MainActor static let actionReveal = AnyTransition.opacity.combined(with: .offset(y: -5))
    static let previewOut = Duration.milliseconds(600)
    static let captureDelay = Duration.milliseconds(450)
    static let expand = Animation.spring(response: 0.38, dampingFraction: 0.88)
    static let collapse = Animation.spring(response: 0.34, dampingFraction: 1)
    static let resize = Animation.spring(response: 0.42, dampingFraction: 0.96)
    @MainActor static let reveal = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.07)),
        removal: .opacity.animation(.easeOut(duration: 0.09)))
}

enum DashboardTheme {
    static let panel = Palette.section
    static let mint = Palette.tones[2]
    static let lilac = Palette.tones[1]
    static let cyan = Palette.link
    static let rose = Palette.warning
    static let amber = Palette.gold
    static let orange = ThemeColor(\.orange)
    static let sky = ThemeColor(\.sky)
    static let series = [orange, mint, sky, lilac, amber, rose]
    static let number = Font.system(size: 22, weight: .medium, design: .monospaced)
    static let clock = Font.system(size: 15, weight: .medium, design: .monospaced)
    static let radius: CGFloat = 18
    static let inset: CGFloat = 16
    static let metricHeight: CGFloat = 120
    static let metricNumber = Font.system(size: 30, weight: .semibold, design: .rounded)
    static let chartSize = CGSize(width: 112, height: 30)
    static let tallCardHeight: CGFloat = 400
    static let progressDiameter: CGFloat = 80
    static let tallProgressDiameter: CGFloat = 110
    static let countdownNumber = Font.system(size: 44, weight: .medium, design: .rounded)
    static let scheduleCompactWidth: CGFloat = 290
    static let inlineTimerHeight: CGFloat = 78
    static let timerColumn: CGFloat = 196
    static let timerRingLimit: CGFloat = 280
    static let timerStroke: CGFloat = 8
    static func timerDigits(_ size: CGFloat) -> Font {
        .system(size: size, weight: .medium, design: .rounded)
    }
    static let maxClockDiameter: CGFloat = 180
    static let clockCaptionHeight: CGFloat = 84
    static let clockGridRow: CGFloat = 180
    static let compactClockColumn: CGFloat = 106
    static let listClockDiameter: CGFloat = 52
    static let clockRow: CGFloat = 48
    static let clockColumn: CGFloat = 144
    static let dragTitleWidth: CGFloat = 108
    static let dragTitleHeight: CGFloat = 42
    static let dragEdge: CGFloat = 12
    static let resizeEdge: CGFloat = 7
    static let scrollInset: CGFloat = 5
    static let dragLabelWidth: CGFloat = 180
    static let insertionWidth: CGFloat = 3
}

enum SiteTheme {
    static let tile = Palette.input
    static let tileMinimum: CGFloat = 158
    static let spark = CGSize(width: 60, height: 20)
    static let mark: CGFloat = 32
    static let dot: CGFloat = 7
    static let readingWidth: CGFloat = 106
    static let availabilityWidth: CGFloat = 74
    static let modeWidth: CGFloat = 180
    static let editorWidth: CGFloat = 440
    static let chartHeight: CGFloat = 124
    static let historyHeight: CGFloat = 22
}

enum NoteTheme {
    static let columnWidth: CGFloat = 820
    static let sideInset: CGFloat = 66
    static let title = Font.system(size: 34, weight: .medium)
    static let compactTitle = Font.system(size: 28, weight: .medium)
    static let titleGap: CGFloat = 24
    static let paragraphGap: CGFloat = 8
    static let lineSpacing: CGFloat = 5
    static let headingGap: CGFloat = 22
    static let headingFonts = [26, 22, 20, 18, 16, 16].map { Font.system(size: CGFloat($0), weight: .medium) }
    static let blockGap: CGFloat = 16
    static let quoteRule: CGFloat = 4
    static let quoteInset: CGFloat = 12
    static let quoteFill = Palette.focus.opacity(0.09)
    static let codeFont = Font.system(size: 14, design: .monospaced)
    static let codeGutter: CGFloat = 46
    static let codeGutterGap: CGFloat = 14
    static let codeHeader: CGFloat = 32
    static let blockRadius: CGFloat = 8
    static let tableTop: CGFloat = 29.5
    static let tableBottom: CGFloat = 22
    static let cellWidth: CGFloat = 86
    static let cellInset = EdgeInsets(top: 10, leading: 13, bottom: 10, trailing: 13)
    static let gridLine: CGFloat = 1
    static let commandWidth: CGFloat = 218
    static let commandRows = 6
    static let commandGap: CGFloat = 6
    static let inlineLimit: CGFloat = 360
    static let inlineMinHeight: CGFloat = 30
    static var inlineBody: NSFont { .systemFont(ofSize: 16) }
    static let captionHeight: CGFloat = 20
    static let captionGap: CGFloat = 6
    static let treeRow: CGFloat = 30
    static let treeGap: CGFloat = 1
    static let treeIndent: CGFloat = 20
}

enum AssistantTheme {
    static let conversationWidth: CGFloat = 760
    // Leave room for the full AppKit overlay hit area, including its expanded state.
    static let minimumConversationInset: CGFloat = 20
    static let diffHeight: CGFloat = 144
    static let attachmentHeight: CGFloat = 46
    static let messageSpacing: CGFloat = 22
    static let transcriptInset: CGFloat = 20
    static let followThreshold: CGFloat = 32
    static let compactLines = 1...5
    static let regularLines = 2...8

    static func markdown(_ preset: ColorPreset, animate: Bool) -> MarkdownRenderConfig {
        let fonts = MarkdownRenderConfig.defaultTableStyle.textFonts
        let heading = MarkdownRenderConfig.defaultHeadingStyle
        return MarkdownRenderConfig(
            shouldAnimateText: animate,
            blockQuoteStyle: .init(textFonts: fonts, textColor: preset.secondary),
            headingStyle: .init(h1Font: heading.h1Font, h2Font: heading.h2Font, h3Font: heading.h3Font,
                                h4Font: heading.h4Font, h5Font: heading.h5Font, h6Font: heading.h6Font,
                                textColor: preset.ink),
            orderedListStyle: .init(textFonts: fonts, textColor: preset.secondary),
            paragraphStyle: .init(textFonts: fonts, textColor: preset.ink),
            tableStyle: .init(textFonts: fonts, headerTextColor: preset.ink, regularTextColor: preset.ink,
                              headerBackgroundColor: preset.input, borderColor: preset.outline, actionButtonColor: preset.focus),
            inlineStyle: .init(boldTextColor: preset.ink, linkTextFont: fonts.normal, linkTextColor: preset.link,
                               codeTextFont: ContentFont.editorCode, codeTextColor: preset.ink,
                               codeBackgroundColor: preset.input, codeUnderlineColor: preset.outline),
            codeBlockConfig: .init(backgroundColor: preset.canvas, foregroundColor: preset.secondary),
            blockSpacing: ControlMetrics.popoverInset,
            thematicBreakColor: preset.outline,
            imageConfig: .init(enabled: true, allowedImageTypes: [.remote(allowedDomains: [])]))
    }
}

public extension View {
    func recallAppearance() -> some View {
        modifier(RecallAppearance())
    }
}

private struct RecallAppearance: ViewModifier {
    @ShortcutPreference private var shortcuts
    private var preference = ColorPreference()

    func body(content: Content) -> some View {
        let preset = preference.preset
        content.font(ContentFont.record).foregroundStyle(Palette.ink)
            .tint(preset.accent).preferredColorScheme(.dark)
            .buttonStyle(FlatButton())
            // Reserve no track space during SwiftUI layout. ScrollStyle adds
            // the draggable AppKit overlay once each viewport has a size.
            .scrollIndicators(.never)
            .background(ScrollStyle())
            .environment(\.recallShortcuts, shortcuts)
            .environment(\.recallTheme, preset)
            .environment(\.colorScheme, .dark)
            .environment(\.locale, AppLanguage.current.locale)
    }
}

struct Metrics {
    let size: CGSize
    var noteFocus = false
    var externalNote = false
    var sidebarWidth: CGFloat { noteFocus ? 0 : rail + menu }
    var mainWidth: CGFloat { max(0, size.width - sidebarWidth) }
    // Keep the transcript aligned with the composer while the scroll view spans the pane.
    var conversationInset: CGFloat {
        max(AssistantTheme.minimumConversationInset, inset, (mainWidth - AssistantTheme.conversationWidth) / 2)
    }
    var narrow: Bool { mainWidth < 640 }
    var boardGap: CGFloat { compact ? ControlMetrics.inset : ControlMetrics.boardGap }
    func boardColumnWidth(available: CGFloat, columns: Int) -> CGFloat {
        guard columns > 0 else { return 0 }
        let fit = (available - CGFloat(columns - 1) * boardGap) / CGFloat(columns)
        // Ease into scrolling without a jump in card width at the four-column breakpoint.
        let shortfall = max(0, ControlMetrics.boardMinColumn - fit)
        return max(fit, min(ControlMetrics.boardNarrowColumn, ControlMetrics.boardMinColumn + shortfall))
    }
    var rowMargin: CGFloat { inset - ControlMetrics.inset }
    var planCalendarWidth: CGFloat { min(ControlMetrics.popoverWidth, max(264, mainWidth - 494)) }
    var splitPlan: Bool { mainWidth - planCalendarWidth >= 470 }
    var dailyProgressWidth: CGFloat { narrow ? 88 : 132 }
    var agendaProjectWidth: CGFloat { compact ? 110 : 155 }
    var noteRow: CGFloat { short ? 51 : 56 }
    var noteListWidth: CGFloat { min(304, max(184, (mainWidth / 4).rounded())) }
    var noteEditorWidth: CGFloat { externalNote ? mainWidth - noteListWidth - ControlMetrics.hairline : mainWidth }
    var compactNoteList: Bool { (externalNote ? noteListWidth : menu) < 220 }
    var noteReadingInset: CGFloat {
        let margin = min(NoteTheme.sideInset, max(ControlMetrics.readingGap, (noteEditorWidth - 480) / 4))
        return max(margin, (noteEditorWidth - NoteTheme.columnWidth) / 2)
    }
    var compactNoteEditor: Bool { noteEditorWidth < 440 }
    var noteToolbarGap: CGFloat { compactNoteEditor ? 2 : 12 }
    var splitNote: Bool { noteEditorWidth >= 640 }
    var collectionListWidth: CGFloat { min(256, max(208, mainWidth * 0.24)) }
    var fitsCollectionList: Bool {
        mainWidth - collectionListWidth - 1 >= ControlMetrics.collectionReaderMinimum + 2 * ControlMetrics.readingGap
    }
    var short: Bool { size.height <= 720 }
    var small: Bool { size.width <= 900 }
    var compact: Bool { size.width <= 1050 }
    var rail: CGFloat { min(60, max(54, (menu / 4).rounded())) }
    var menu: CGFloat { min(240, max(168, (size.width * 0.20).rounded())) }
    private var gutter: CGFloat {
        let delta = size.width - 1015
        return min(88, max(30, 42 + (delta / (delta < 0 ? 21 : 12)).rounded()))
    }
    var top: CGFloat { min(56, max(24, (size.height * 0.08 - 18).rounded())) }
    var row: CGFloat { short ? 36 : 40 }
    var navRow: CGFloat { short ? 30 : 34 }
    var navSpacing: CGFloat { short ? 3 : 5 }
    var navHeading: CGFloat { short ? 44 : 48 }
    var navInset: CGFloat { min(11, max(8, (menu * 0.05).rounded())) }
    var settingsSize: CGSize {
        CGSize(width: min(980, max(0, size.width - 2 * gutter)),
               height: min(720, max(0, size.height - 2 * (short ? inset : 42))))
    }
    var settingsSidebar: CGFloat { min(210, menu) }
    var inset: CGFloat { min(22, max(16, (16 + (size.width - 1015) / 44).rounded())) }
    var titleWidth: CGFloat { min(180, max(114, (mainWidth * 0.21).rounded())) }
}

struct Glyph: View {
    let name: String
    let size: CGFloat
    init(_ name: String, _ size: CGFloat = 15) {
        self.name = name
        self.size = size
    }

    /// Content and section icons share one neutral treatment. Action icons inherit their control state.
    static func mark(_ name: String, _ size: CGFloat = 16) -> some View {
        Glyph(name, size).foregroundStyle(Palette.icon)
    }

    private static let assets: [String: NSImage] = {
        let files = Bundle.module.urls(forResourcesWithExtension: "png", subdirectory: nil) ?? []
        var images = [String: NSImage]()
        for url in files { images[url.deletingPathExtension().lastPathComponent] = NSImage(contentsOf: url) }
        return images
    }()

    static let recallImage: NSImage = assets["Recall"] ?? NSApplication.shared.applicationIconImage
    static let dshImage = assets["DSH"]
    static let recallLogo = Image(nsImage: recallImage).renderingMode(.original)

    var body: some View {
        Group {
            if let image = Self.assets[name] {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high)
            } else {
                Image(systemName: name).renderingMode(.template).resizable().scaledToFit().symbolRenderingMode(.monochrome)
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}

enum ContentFont {
    static let projectTitle = Font.system(size: 26, weight: .medium)
    static let display = Font.system(size: 23, weight: .semibold)
    static let section = Font.system(size: 18, weight: .medium)
    static let panelTitle = Font.system(size: 17, weight: .semibold)
    static let title = Font.system(size: 15, weight: .medium)
    static let fieldTitle = Font.system(size: 21)
    static let lead = Font.system(size: 16)
    private static let readingSize: CGFloat = 15
    private static let codeSize: CGFloat = 13
    private static let captionSize: CGFloat = 12
    static let reading = Font.system(size: readingSize)
    static var editorBody: NSFont { .systemFont(ofSize: readingSize) }
    static var editorBold: NSFont { .systemFont(ofSize: readingSize, weight: .bold) }
    static var editorCode: NSFont { .monospacedSystemFont(ofSize: codeSize, weight: .regular) }
    static var captionMeasurement: NSFont { .systemFont(ofSize: captionSize) }

    static func editorHeading(_ level: Int) -> NSFont {
        NSFont.systemFont(ofSize: level == 1 ? 22 : level == 2 ? 19 : 16, weight: .semibold)
    }

    static let body = Font.system(size: 14)
    static let small = Font.system(size: 11)
    static let badge = Font.system(size: 10, weight: .medium)
    static let code = Font.system(size: codeSize, design: .monospaced)
    static let codeCaption = Font.system(size: captionSize, design: .monospaced)
    static let artwork = Font.system(size: 34, weight: .semibold, design: .rounded)

    static func markdownHeading(_ level: Int, compact: Bool) -> Font {
        let sizes: [CGFloat] = compact ? [21, 18, 15] : [25, 20, 17]
        return .system(size: sizes[min(2, max(0, level - 1))], weight: .semibold)
    }

    static let heading = Font.system(size: 13, weight: .medium)
    static let recordSize: CGFloat = 13
    static let record = Font.system(size: recordSize)
    static var nativeRecord: NSFont { .systemFont(ofSize: recordSize) }
    static let caption = Font.system(size: captionSize)
}

enum CollectionCardSize: String, CaseIterable {
    case compact = "紧凑"
    case standard = "标准"
    case spacious = "宽松"

    var minimum: CGFloat {
        switch self {
        case .compact: 220
        case .standard: 280
        case .spacious: 360
        }
    }
}

enum ControlMetrics {
    static let sidebarNameWidth: CGFloat = 144
    static let paletteCardMinimum: CGFloat = 146
    static let paletteCardHeight: CGFloat = 68
    static let swatchSize: CGFloat = 12
    static let swatchGap: CGFloat = 4
    static let readingWidth: CGFloat = 760
    static let hairline: CGFloat = 0.5
    static let panelHeader: CGFloat = 52
    static let panelInset: CGFloat = 16
    static let fieldGroupInset: CGFloat = 20
    static let formHeight: CGFloat = 390
    static let readingBottom: CGFloat = 32
    static let readingGap: CGFloat = 24
    static let noteThumbnail: CGFloat = 44
    static let noteImageHeight: CGFloat = 320
    static let noteVerticalInset: CGFloat = 3
    static let noteToolbarHeight: CGFloat = 48
    static let noteItemGap: CGFloat = 4
    static let temporaryNoteWidth: CGFloat = 420
    static let temporaryNoteMaxHeight: CGFloat = 360
    static let temporaryNoteEditorLimit = temporaryNoteMaxHeight - tabBar - floatingInset - 2 * fieldVertical
    static let boardMinColumn: CGFloat = 168
    static let boardNarrowColumn: CGFloat = 196
    static let boardGap: CGFloat = 12
    static let boardRadius: CGFloat = 12
    static let boardCardInset: CGFloat = 10
    static let boardCardRadius: CGFloat = 8
    static let detailIcon: CGFloat = 36
    static let projectIconColumn: CGFloat = 23
    static let projectCardMinimum: CGFloat = 232
    static let collectionReaderMinimum: CGFloat = 680
    static let collectionReaderGap: CGFloat = 20
    static let collectionLineSpacing: CGFloat = 5
    static let collectionInfoSize = CGSize(width: 420, height: 440)
    static let collectionListHeight: CGFloat = 400
    static let collectionThumbnailSize = CGSize(width: 184, height: 110)
    static let collectionMediaHeight: CGFloat = 420
    static let postPreviewAspect: CGFloat = 1.45
    static let postPreviewHeight: CGFloat = 320
    static let postPreviewListSize = CGSize(width: 108, height: 80)
    static let postPreviewLines = 4
    static let postQuoteLines = 3
    static let postTileGap: CGFloat = 2
    static let collectionAudioHeight: CGFloat = 220
    static func collectionReaderInset(_ width: CGFloat) -> CGFloat {
        width < collectionReaderMinimum + 2 * readingGap ? panelInset : readingGap
    }
    static let liftShadow: CGFloat = 14
    static let collectionCardGap: CGFloat = 14
    static let collectionFolderMinimum: CGFloat = 190
    static let collectionFolderMaximum: CGFloat = 254
    static let collectionFolderAspect: CGFloat = 300 / 218
    static let collectionFolderRadius: CGFloat = 16
    static let collectionFolderThumbnailRadius: CGFloat = 9
    static let collectionFolderDragSize: CGFloat = 88
    static let collectionFolderShadow: CGFloat = 4
    static let collectionFolderInset: CGFloat = 12
    static let projectCardInset: CGFloat = 14
    static let projectCardHeight: CGFloat = 136
    static let resourceCardHeight: CGFloat = 162
    static let resourceThumbnail: CGFloat = 72
    static let activityTimeWidth: CGFloat = 58
    static let taskDateWidth: CGFloat = 44
    static let dragThreshold: CGFloat = 4
    static let dragScrollEdge: CGFloat = 36
    static let resizeHitWidth: CGFloat = 18
    static let resizeGrip = CGSize(width: 4, height: 28)
    static let progressWidth: CGFloat = 60
    static let ganttLabelWidth: CGFloat = 210
    static let ganttTickWidth: CGFloat = 46
    static let ganttDayWidth: CGFloat = 30
    static let ganttRowHeight: CGFloat = 54
    static let ganttBarHeight: CGFloat = 16
    static let ganttMinimumBar: CGFloat = 6
    static let inset: CGFloat = 8
    static let height: CGFloat = 28
    static let compactHeight: CGFloat = 24
    static let radius: CGFloat = 6
    static let sectionHeight: CGFloat = 36
    static let tabBar: CGFloat = 44
    static let contentTop: CGFloat = 12
    static let sectionGap: CGFloat = 16
    static let fieldVertical: CGFloat = 6
    static let checkSize: CGFloat = 16
    static let chipInset: CGFloat = 6
    static let chipRemoveWidth: CGFloat = 24
    static let compactPillInset: CGFloat = 9
    static let labelSpacing: CGFloat = 6
    static let arrowSpacing: CGFloat = 6
    static let arrowSize: CGFloat = 11
    static let dropdownGap: CGFloat = 5
    static let dropdownRadius: CGFloat = 12
    static func dropdownWidth(for titles: [String]) -> CGFloat {
        var width: CGFloat = 160
        for title in titles {
            let text = (title as NSString).size(withAttributes: [.font: ContentFont.captionMeasurement]).width
            width = max(width, ceil(text * 1.1) + 54)
            if width >= popoverWidth { return popoverWidth }
        }
        return width
    }

    static let choiceWidth: CGFloat = 146
    static let fieldHeight: CGFloat = 32
    static let fieldInset: CGFloat = 10
    static let quickHeight: CGFloat = 38
    static let tabInset: CGFloat = 11
    static let toolbarHeight: CGFloat = 30
    static let navRadius: CGFloat = 8
    static let titleBar: CGFloat = 56
    static let windowButtons: CGFloat = 88
    static let windowButtonHeight: CGFloat = 26
    static let sidebarHeaderBottom: CGFloat = 14
    static let sidebarLightHeight: CGFloat = 265
    static let railButton: CGFloat = 34
    static let menuBarIconSize = CGSize(width: 20, height: 20)
    static let navIcon: CGFloat = 15
    static let navPadding: CGFloat = 11
    static let navGap: CGFloat = 10
    static let screenshotWidth: CGFloat = 448
    static let screenshotHeight: CGFloat = 260
    static let disclosureWidth: CGFloat = 32
    static let popoverInset: CGFloat = 12
    static let popoverWidth: CGFloat = 304
    static let listPopoverWidth: CGFloat = 370
    static let previewPopoverWidth: CGFloat = 410
    static let menuInset: CGFloat = 6
    static let panelRadius: CGFloat = 16
    static let floatingRadius: CGFloat = 22
    static let floatingInset: CGFloat = 10
    static let floatingBar: CGFloat = 56
    static let rowRadius: CGFloat = 8
    static let toastRadius: CGFloat = 12
    static let toastMargin: CGFloat = 26
    static let toastMaxWidth: CGFloat = 480
    static let actionToastWidth: CGFloat = 368
    static let skeletonHeight: CGFloat = 10
    static let skeletonSpacing: CGFloat = 8
    static let skeletonEnd: CGFloat = 0.62
}

enum Motion {
    static let liftedCardScale: CGFloat = 1.035
    static let folderTargetScale: CGFloat = 0.96
    static let folderReveal = Animation.spring(duration: 0.38, bounce: 0.12)
    static let shimmerPeriod = 1.45
    static let shimmerFrame = 1.0 / 30
    static let eraseTime = 0.23
    static let typeTime = 1.15
    static let characterTime = 0.075
    static let textFrame = Duration.milliseconds(16)
    static let loadingDelay = Duration.milliseconds(120)
    static let hover = Animation.easeOut(duration: 0.10)
    static let press = Animation.smooth(duration: 0.10)
    static let selection = Animation.smooth(duration: 0.15)
    static let reveal = Animation.easeOut(duration: 0.16)
    @MainActor static let check = AnyTransition.opacity.combined(with: .scale(scale: 0.80))
    @MainActor static let toast = AnyTransition.opacity.combined(with: .offset(y: 6))

    static func pressScale(pressed: Bool, reduceMotion: Bool) -> CGFloat {
        pressed && !reduceMotion ? 0.98 : 1
    }

    static let change = Animation.easeInOut(duration: 0.17)
    static let slide = Animation.smooth(duration: 0.23)
}

extension View {
    func recallAnimation<Value: Equatable>(_ animation: Animation = Motion.change, value: Value) -> some View {
        modifier(RecallAnimation(animation: animation, value: value))
    }

    func recallPanelEntrance() -> some View {
        modifier(PanelEntrance())
    }

    func recallHelp(_ title: String, shortcut: String? = nil) -> some View {
        help(Text(verbatim: title + (shortcut.map { "  " + $0 } ?? "")))
    }
}

// Fade the surface once per presentation. Search results and panel resizing reuse the same view.
private struct PanelEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    func body(content: Content) -> some View {
        content.opacity(visible || reduceMotion ? 1 : 0.72)
            .recallAnimation(Motion.hover, value: visible)
            .onAppear { visible = true }
    }
}

private struct RecallAnimation<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

extension View {
    func modalSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: ControlMetrics.panelRadius, style: .continuous)
        return background(Palette.modal, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.outline).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.43), radius: 24, y: 12)
    }
}
