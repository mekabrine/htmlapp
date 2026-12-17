import SwiftUI
import UIKit

// MARK: - iOS 15 → iOS 27 compatibility layer
//
// HTMLApp deploys to iOS 15 and is built with the iOS 26 SDK. Everything in
// this file picks the newest available presentation (Liquid Glass on iOS 26+)
// and falls back to an equivalent that compiles and runs on iOS 15.

// MARK: Navigation

/// `NavigationStack` on iOS 16+, a stack-style `NavigationView` on iOS 15.
struct CompatNavigationStack<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { content }
        } else {
            NavigationView { content }
                .navigationViewStyle(.stack)
        }
    }
}

/// A value-path navigation stack. iOS 16+ uses `NavigationStack(path:)` with
/// `navigationDestination(for:)`; iOS 15 drives chained, hidden
/// `NavigationLink(isActive:)` links from the same path array, so pushing and
/// popping by mutating `path` behaves the same on every version.
struct CompatPathNavigationStack<Element: Hashable, Root: View, Destination: View>: View {
    @Binding var path: [Element]
    private let root: Root
    private let destination: (Element) -> Destination

    init(path: Binding<[Element]>,
         @ViewBuilder root: () -> Root,
         @ViewBuilder destination: @escaping (Element) -> Destination) {
        _path = path
        self.root = root()
        self.destination = destination
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(path: $path) {
                root.navigationDestination(for: Element.self) { element in
                    destination(element)
                }
            }
        } else {
            NavigationView {
                LegacyPathLevel(path: $path, depth: 0, content: AnyView(root),
                                destination: { AnyView(destination($0)) })
            }
            .navigationViewStyle(.stack)
        }
    }
}

private struct LegacyPathLevel<Element: Hashable>: View {
    @Binding var path: [Element]
    let depth: Int
    let content: AnyView
    let destination: (Element) -> AnyView

    var body: some View {
        content.background(
            NavigationLink(
                destination: nextLevel,
                isActive: Binding(
                    get: { path.count > depth },
                    set: { active in
                        if !active, path.count > depth { path = Array(path.prefix(depth)) }
                    }
                )
            ) { EmptyView() }
            .hidden()
        )
    }

    @ViewBuilder private var nextLevel: some View {
        if path.count > depth {
            LegacyPathLevel(path: $path, depth: depth + 1,
                            content: destination(path[depth]), destination: destination)
        }
    }
}

// MARK: LabeledContent

/// `LabeledContent` on iOS 16+, an equivalent leading/trailing row on iOS 15.
struct CompatLabeledContent<Content: View, Label: View>: View {
    private let content: Content
    private let label: Label

    init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.content = content()
        self.label = label()
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            LabeledContent { content } label: { label }
        } else {
            HStack(alignment: .firstTextBaseline) {
                label
                Spacer(minLength: 12)
                content
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
    }
}

extension CompatLabeledContent where Label == Text, Content == Text {
    init(_ title: LocalizedStringKey, value: String) {
        self.init(content: { Text(verbatim: value) }, label: { Text(title) })
    }
}

extension CompatLabeledContent where Label == Text {
    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content, label: { Text(title) })
    }
}

// MARK: ViewThatFits

/// `ViewThatFits` on iOS 16+. iOS 15 uses the second (compact) layout, which
/// always fits.
struct CompatViewThatFits<Wide: View, Compact: View>: View {
    private let axis: Axis.Set
    private let wide: Wide
    private let compact: Compact

    init(in axis: Axis.Set = [.horizontal, .vertical],
         @ViewBuilder wide: () -> Wide,
         @ViewBuilder compact: () -> Compact) {
        self.axis = axis
        self.wide = wide()
        self.compact = compact()
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            ViewThatFits(in: axis) {
                wide
                compact
            }
        } else {
            compact
        }
    }
}

// MARK: ShareLink

/// `ShareLink` on iOS 16+, a button that opens the system share sheet on iOS 15.
struct CompatShareLink<Label: View>: View {
    private let items: [Any]
    private let label: Label
    private let shareLinkItem: ShareItem

    private enum ShareItem {
        case text(String)
        case url(URL)
    }

    init(item: String, @ViewBuilder label: () -> Label) {
        items = [item]
        shareLinkItem = .text(item)
        self.label = label()
    }

    init(item: URL, @ViewBuilder label: () -> Label) {
        items = [item]
        shareLinkItem = .url(item)
        self.label = label()
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            switch shareLinkItem {
            case .text(let text): ShareLink(item: text) { label }
            case .url(let url): ShareLink(item: url) { label }
            }
        } else {
            Button { HTMLAppShareSheet.present(items) } label: { label }
        }
    }
}

enum HTMLAppShareSheet {
    @MainActor
    static func present(_ items: [Any]) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }
}

// MARK: Multiline text field

/// `TextField(axis: .vertical)` on iOS 16+, a growing single-line field on iOS 15.
struct CompatMultilineTextField: View {
    private let title: String
    @Binding private var text: String
    private let lines: ClosedRange<Int>

    init(_ title: String, text: Binding<String>, lines: ClosedRange<Int> = 1...4) {
        self.title = title
        _text = text
        self.lines = lines
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            TextField(title, text: $text, axis: .vertical)
                .lineLimit(lines)
        } else {
            TextField(title, text: $text)
        }
    }
}

// MARK: View modifiers

enum CompatSheetDetent: Hashable {
    case medium, large
}

extension View {
    /// `.lineLimit(range)` on iOS 16+, `.lineLimit(upperBound)` on iOS 15.
    @ViewBuilder
    func compatLineLimit(_ range: ClosedRange<Int>) -> some View {
        if #available(iOS 16.0, *) {
            lineLimit(range)
        } else {
            lineLimit(range.upperBound)
        }
    }

    /// Sheet detents on iOS 16+. iOS 15 shows a regular full-height sheet.
    @ViewBuilder
    func compatPresentationDetents(_ detents: Set<CompatSheetDetent>, dragIndicatorHidden: Bool = false) -> some View {
        if #available(iOS 16.0, *) {
            presentationDetents(Set(detents.map { $0 == .medium ? PresentationDetent.medium : .large }))
                .presentationDragIndicator(dragIndicatorHidden ? .hidden : .automatic)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollContentBackgroundHidden() -> some View {
        if #available(iOS 16.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollDismissesKeyboard() -> some View {
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollDisabled(_ disabled: Bool) -> some View {
        if #available(iOS 16.0, *) {
            scrollDisabled(disabled)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatOpacityContentTransition() -> some View {
        if #available(iOS 16.0, *) {
            contentTransition(.opacity)
        } else {
            self
        }
    }

    /// Numbers that roll instead of cross-fade where supported.
    @ViewBuilder
    func compatNumericTransition() -> some View {
        if #available(iOS 17.0, *) {
            contentTransition(.numericText())
        } else if #available(iOS 16.0, *) {
            contentTransition(.interpolate)
        } else {
            self
        }
    }

    /// `.pickerStyle(.navigationLink)` on iOS 16+, `.menu` on iOS 15.
    @ViewBuilder
    func compatNavigationLinkPickerStyle() -> some View {
        if #available(iOS 16.0, *) {
            pickerStyle(.navigationLink)
        } else {
            pickerStyle(.menu)
        }
    }

    /// Location-aware tap. Uses `SpatialTapGesture` on iOS 16+ and a
    /// zero-distance drag (which reports its end location) on iOS 15.
    @ViewBuilder
    func compatSpatialTap(_ action: @escaping (CGPoint) -> Void) -> some View {
        if #available(iOS 16.0, *) {
            gesture(SpatialTapGesture().onEnded { action($0.location) })
        } else {
            gesture(DragGesture(minimumDistance: 0).onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height)
                if moved < 10 { action(value.location) }
            })
        }
    }

    /// Semibold weight for any view (`fontWeight` is iOS 16+ on View).
    @ViewBuilder
    func compatFontWeight(_ weight: Font.Weight) -> some View {
        if #available(iOS 16.0, *) {
            fontWeight(weight)
        } else {
            font(.body.weight(weight))
        }
    }
}

// MARK: - Liquid Glass (iOS 26+) with material fallbacks

enum HTMLAppGlass {
    /// True when the running system draws Liquid Glass.
    static var isAvailable: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }
}

extension View {
    /// Liquid Glass in `shape` on iOS 26+, a translucent material on iOS 15–25.
    /// Glass is interactive by default, so it stretches and squishes under a
    /// touch like system glass does.
    @ViewBuilder
    func htmlGlass<S: Shape>(in shape: S, interactive: Bool = true, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(glassStyle(interactive: interactive, tint: tint), in: shape)
        } else {
            background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint.opacity(0.18)) }
                    shape.strokeBorderCompat(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
            }
        }
    }

    /// Capsule glass, the most common control shape.
    func htmlGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        htmlGlass(in: Capsule(), interactive: interactive, tint: tint)
    }

    /// Rounded-rectangle glass card.
    func htmlGlassCard(cornerRadius: CGFloat = 22, interactive: Bool = true, tint: Color? = nil) -> some View {
        htmlGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                  interactive: interactive, tint: tint)
    }

    /// `.buttonStyle(.glass)` on iOS 26+; earlier, a material capsule with the
    /// same stretchy press.
    @ViewBuilder
    func htmlGlassButtonStyle(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            buttonStyle(HTMLStretchyGlassButtonStyle(prominent: prominent))
        }
    }

    @available(iOS 26.0, *)
    private func glassStyle(interactive: Bool, tint: Color?) -> Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint.opacity(0.35)) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}

/// Pre-iOS 26 stand-in for the glass button styles: a translucent (or tinted)
/// capsule that squashes and stretches on press, like Liquid Glass.
struct HTMLStretchyGlassButtonStyle: ButtonStyle {
    var prominent: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && !HTMLAppMotion.reduceMotion
        let destructive = configuration.role == .destructive
        return configuration.label
            .foregroundColor(prominent ? .white : (destructive ? .red : nil))
            .padding(.horizontal, padding.width)
            .padding(.vertical, padding.height)
            .background {
                if prominent {
                    Capsule().fill(destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint))
                } else {
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                }
            }
            .contentShape(Capsule())
            .brightness(configuration.isPressed ? (prominent ? -0.06 : 0.04) : 0)
            .scaleEffect(x: pressed ? 1.05 : 1, y: pressed ? 0.94 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(HTMLAppMotion.stretch, value: configuration.isPressed)
    }

    private var padding: CGSize {
        switch controlSize {
        case .mini: return CGSize(width: 8, height: 4)
        case .small: return CGSize(width: 11, height: 6)
        case .large: return CGSize(width: 20, height: 13)
        default: return CGSize(width: 15, height: 8)
        }
    }
}

/// Groups neighbouring glass shapes so they blend and morph on iOS 26+.
struct HTMLGlassGroup<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

private extension Shape {
    /// `strokeBorder` exists only on `InsettableShape`; a plain stroke is close
    /// enough for a hairline highlight.
    func strokeBorderCompat(_ color: Color, lineWidth: CGFloat) -> some View {
        stroke(color, lineWidth: lineWidth)
    }
}

// MARK: - Fluid motion

enum HTMLAppMotion {
    /// The default interface spring: quick, soft landing, no overshoot jitter.
    static let fluid = Animation.spring(response: 0.42, dampingFraction: 0.86, blendDuration: 0.12)
    /// A livelier spring for selections and toggles.
    static let bouncy = Animation.spring(response: 0.38, dampingFraction: 0.72, blendDuration: 0.1)
    /// Fast, for small state changes such as counters and badges.
    static let snappy = Animation.spring(response: 0.26, dampingFraction: 0.9, blendDuration: 0.05)
    /// Slow ambient motion for subtle looping illustrations.
    static let ambient = Animation.easeInOut(duration: 2.4).repeatForever(autoreverses: true)
    /// Elastic press response for glass: overshoots a little, then settles.
    static let stretch = Animation.spring(response: 0.28, dampingFraction: 0.55, blendDuration: 0.05)

    static var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    /// `fluid`, or nil when the user asked to reduce motion.
    static var preferred: Animation? { reduceMotion ? nil : fluid }
}

extension AnyTransition {
    /// Rise + fade + slight scale; the standard insertion for cards and rows.
    static var htmlRise: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.96)).combined(with: .offset(y: 12)),
            removal: .opacity.combined(with: .scale(scale: 0.98))
        )
    }

    /// Slide from the trailing edge with fade; used for step changes.
    static var htmlAdvance: AnyTransition {
        .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity)
        )
    }
}

/// Fades and lifts content in the first time it appears.
struct HTMLAppearAnimation: ViewModifier {
    var delay: Double = 0
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .scaleEffect(shown ? 1 : 0.985)
            .onAppear {
                guard !shown else { return }
                if HTMLAppMotion.reduceMotion { shown = true; return }
                withAnimation(HTMLAppMotion.fluid.delay(delay)) { shown = true }
            }
    }
}

/// Springy press feedback for tappable cards; never blocks the tap.
struct HTMLPressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !HTMLAppMotion.reduceMotion ? scale : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(HTMLAppMotion.stretch, value: configuration.isPressed)
    }
}

extension View {
    func htmlAppear(delay: Double = 0) -> some View {
        modifier(HTMLAppearAnimation(delay: delay))
    }
}

/// Icon tile on the left; eyebrow and a title that wraps to two lines on the
/// right. Used by onboarding and What's New so the space beside the icon
/// isn't wasted.
struct HTMLIconTitleHeader: View {
    let symbol: String
    let tint: Color
    var eyebrow: String? = nil
    let title: String
    var iconSize: CGFloat = 76

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: iconSize * 0.46, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(tint, in: RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let eyebrow, !eyebrow.isEmpty {
                    Text(eyebrow)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(title)
                    .font(.title.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
