import AppKit
import SwiftUI

// Use system appearance, accent, typography and focus behavior. Brand color
// belongs to the application icon; status colors convey state, not decoration.
enum TunletColor {
    static let accent = Color.accentColor
    static let connected = Color(nsColor: .systemGreen)
    static let warn = Color(nsColor: .systemOrange)
    static let danger = Color(nsColor: .systemRed)
}

func tunletDisplayHost(_ raw: String) -> String {
    var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = host.lowercased()
    if lower.hasPrefix("https://") {
        host = String(host.dropFirst("https://".count))
    } else if lower.hasPrefix("http://") {
        host = String(host.dropFirst("http://".count))
    }
    while host.hasSuffix("/") { host.removeLast() }
    return host
}

struct TunletIconBadge: View {
    enum Tone { case neutral, accent, connected, proxy, proxySolid, warn, danger }
    enum Size { case compact, regular, large }
    let systemImage: String
    var tone: Tone = .neutral
    var size: Size = .regular

    private var foreground: Color {
        switch tone {
        case .neutral: return .secondary
        case .accent, .proxy, .proxySolid: return .accentColor
        case .connected: return TunletColor.connected
        case .warn: return TunletColor.warn
        case .danger: return TunletColor.danger
        }
    }

    var body: some View {
        Image(systemName: systemImage)
            .font(size == .large ? .system(size: 28) : .body)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(foreground)
            .frame(width: size == .large ? 40 : 20, height: size == .large ? 40 : 20)
            .accessibilityHidden(true)
    }
}

struct TunletInsetGroup<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(12)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct TunletInsetDivider: View {
    var leadingInset: CGFloat = 28
    var body: some View {
        Divider().padding(.leading, leadingInset)
    }
}

struct TunletInsetRow<Leading: View, Center: View, Trailing: View>: View {
    var minHeight: CGFloat = 32
    var verticalPadding: CGFloat = 5
    @ViewBuilder let leading: Leading
    @ViewBuilder let center: Center
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            leading
            center.frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, verticalPadding)
        .frame(minHeight: minHeight)
    }
}

extension TunletInsetRow where Trailing == EmptyView {
    init(minHeight: CGFloat = 32, verticalPadding: CGFloat = 5,
         @ViewBuilder leading: () -> Leading, @ViewBuilder center: () -> Center) {
        self.init(minHeight: minHeight, verticalPadding: verticalPadding,
                  leading: leading, center: center, trailing: { EmptyView() })
    }
}

// Status is a label, not a clickable pill.
struct TunletStatusPill: View {
    enum Tone { case neutral, accent, connected, warn, danger }
    let title: String
    var dotColor: Color? = nil
    var systemImage: String? = nil
    var tone: Tone = .neutral

    var body: some View {
        HStack(spacing: 5) {
            if let dotColor {
                Circle().fill(dotColor).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            if let systemImage {
                Image(systemName: systemImage).accessibilityHidden(true)
            }
            Text(title).lineLimit(1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct TunletNoticeStrip<Trailing: View>: View {
    enum Tone { case neutral, warn, danger, connected }
    var systemImage: String? = nil
    var showsSpinner = false
    let message: String
    var tone: Tone = .neutral
    @ViewBuilder let trailing: Trailing

    private var iconColor: Color {
        switch tone {
        case .neutral: return .secondary
        case .warn: return TunletColor.warn
        case .danger: return TunletColor.danger
        case .connected: return TunletColor.connected
        }
    }
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if showsSpinner {
                ProgressView().controlSize(.small)
            } else if let systemImage {
                Image(systemName: systemImage).foregroundStyle(iconColor)
                    .accessibilityHidden(true)
            }
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.vertical, 4)
    }
}

extension TunletNoticeStrip where Trailing == EmptyView {
    init(systemImage: String? = nil, showsSpinner: Bool = false, message: String, tone: Tone = .neutral) {
        self.init(systemImage: systemImage, showsSpinner: showsSpinner, message: message, tone: tone, trailing: { EmptyView() })
    }
}

@MainActor
final class TunletFlashFlag: ObservableObject {
    @Published private(set) var active = false
    private var timer: Timer?
    func trigger(duration: TimeInterval = 1.4) {
        timer?.invalidate()
        active = true
        timer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.active = false }
        }
    }
}

struct TunletCopyPill: View {
    let text: String
    @StateObject private var copied = TunletFlashFlag()
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied.trigger()
        } label: {
            Image(systemName: copied.active ? "checkmark" : "doc.on.doc")
                .frame(width: 18)
                .accessibilityLabel(copied.active ? "已复制" : "复制地址")
        }
        .tunletSecondaryButton(controlSize: .small)
        .help("复制 \(text)")
    }
}

// Liquid Glass is reserved for controls rather than the content underneath.
struct TunletActions<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) { content }
            }
        } else {
            HStack(spacing: 8) { content }
        }
    }
}

extension View {
    @ViewBuilder
    func tunletPrimaryButton(controlSize: ControlSize = .regular) -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(controlSize)
        } else {
            self.buttonStyle(.borderedProminent).controlSize(controlSize)
        }
    }

    @ViewBuilder
    func tunletSecondaryButton(controlSize: ControlSize = .regular) -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(controlSize)
        } else {
            self.buttonStyle(.bordered).controlSize(controlSize)
        }
    }

    func tunletDestructiveButton(controlSize: ControlSize = .regular) -> some View {
        self.tunletPrimaryButton(controlSize: controlSize).tint(TunletColor.danger)
    }
}


// A small monochrome version of the app icon; AppKit tints template images
// to match the menu bar in both appearance modes.
enum TunletMenuIcon {
    static func image(connected: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 18), flipped: false) { _ in
            func arch(left: CGFloat, right: CGFloat, spring: CGFloat, base: CGFloat) -> NSBezierPath {
                let center = (left + right) / 2
                let radius = (right - left) / 2
                let k = radius * 0.5522847498
                let path = NSBezierPath()
                path.move(to: NSPoint(x: left, y: base))
                path.line(to: NSPoint(x: left, y: spring))
                path.curve(to: NSPoint(x: center, y: spring + radius),
                           controlPoint1: NSPoint(x: left, y: spring + k),
                           controlPoint2: NSPoint(x: center - k, y: spring + radius))
                path.curve(to: NSPoint(x: right, y: spring),
                           controlPoint1: NSPoint(x: center + k, y: spring + radius),
                           controlPoint2: NSPoint(x: right, y: spring + k))
                path.line(to: NSPoint(x: right, y: base))
                return path
            }
            NSColor.black.setStroke()
            NSColor.black.setFill()
            if connected {
                let outer = arch(left: 1.8, right: 17.2, spring: 8.3, base: 2)
                outer.close()
                let opening = arch(left: 5, right: 14, spring: 8.3, base: 2)
                opening.close()
                outer.append(opening)
                outer.windingRule = .evenOdd
                outer.fill()
                NSBezierPath(ovalIn: NSRect(x: 8, y: 5, width: 3, height: 3)).fill()
            } else {
                let path = arch(left: 2.5, right: 16.5, spring: 8.3, base: 2.8)
                path.lineWidth = 1.7
                path.lineCapStyle = .round
                path.stroke()
                let inner = arch(left: 6.5, right: 12.5, spring: 8.3, base: 2.8)
                inner.lineWidth = 1.35
                inner.lineCapStyle = .round
                inner.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
