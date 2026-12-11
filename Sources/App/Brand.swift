import AppKit
import SwiftUI

enum Brand {
    static let night = Color(hex: 0x111C49)
    static let indigo = Color(hex: 0x483ED5)
    static let sky = Color(hex: 0x66B7FF)
    static let mint = Color(hex: 0x48D4A3)
    static let amber = Color(hex: 0xFFD091)
    static let text = Color(hex: 0xF5F6FF)
    static let muted = Color(hex: 0xB9C1E5)
    static let glass = Color.white.opacity(0.085)
    static let stroke = Color.white.opacity(0.145)

    static func color(_ phase: Phase) -> Color {
        switch phase {
        case .connected: mint
        case .starting, .checking, .switching: sky
        case .off, .paused: muted
        default: amber
        }
    }

    static func image(_ name: String) -> Image {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"), let asset = NSImage(contentsOf: url) {
            Image(nsImage: asset)
        } else {
            Image(systemName: "a.circle")
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
}

struct BrandBackground: View {
    var body: some View {
        GeometryReader { area in
            ZStack {
                LinearGradient(stops: [
                    .init(color: Brand.night, location: 0),
                    .init(color: Color(hex: 0x252576), location: 0.53),
                    .init(color: Brand.indigo, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                Brand.image("amelia_watermark").resizable().scaledToFit()
                    .frame(width: min(area.size.width * 0.88, 680))
                    .opacity(0.11).offset(x: area.size.width * 0.06, y: area.size.height * 0.15)
                    .accessibilityHidden(true)
            }
            .clipped()
        }
        .ignoresSafeArea()
    }
}

struct GlassPanel: ViewModifier {
    var padding: CGFloat = 17
    var tone = Brand.glass
    func body(content: Content) -> some View {
        content.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tone, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.stroke, lineWidth: 1))
    }
}

struct GlassButton: ButtonStyle {
    var tint = Brand.glass
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(tint.opacity(enabled ? 1 : 0.55), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Brand.stroke, lineWidth: 1))
            .overlay {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08))
                }
            }
            .foregroundStyle(Brand.text.opacity(enabled ? 1 : 0.53))
            .scaleEffect(configuration.isPressed && !reducedMotion ? 0.985 : 1)
            .animation(reducedMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

struct AccentButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .frame(minHeight: 40).padding(.horizontal, 15)
            .background(LinearGradient(colors: [Color(hex: 0x3278C9), Brand.indigo],
                                       startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Brand.sky.opacity(0.33), lineWidth: 1))
            .foregroundStyle(.white)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.48)
    }
}

struct PowerControl: View {
    let phase: Phase
    let requested: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.isEnabled) private var enabled
    private let size: CGFloat = 217

    var body: some View {
        let tone = Brand.color(phase)
        let lit = requested && (phase.progressing || phase == .connected)
        let label = requested ? "Отключить" : "Подключить"
        Button(action: action) {
            ZStack {
                Circle().fill(tone.opacity(0.10))
                TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                        paused: reducedMotion || (!phase.progressing && phase != .connected))) { context in
                    let seconds = context.date.timeIntervalSinceReferenceDate
                    if phase.progressing {
                        Circle().trim(from: 0, to: 0.24)
                            .stroke(tone, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .padding(6).rotationEffect(.degrees(reducedMotion ? -55 : seconds * 320))
                    } else {
                        let alpha = phase == .connected && !reducedMotion ? 0.66 + 0.17 * sin(seconds * 3) : 0.5
                        Circle().strokeBorder(tone.opacity(alpha), lineWidth: 3).padding(5)
                    }
                }.accessibilityHidden(true)
                Circle()
                    .fill(LinearGradient(colors: lit ? [tone.opacity(0.82), Brand.indigo] :
                        [Color(hex: 0x303975), Color(hex: 0x1A2058)], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(tone.opacity(0.72), lineWidth: 2))
                    .frame(width: 165, height: 165)
                VStack(spacing: 10) {
                    Image(systemName: "power")
                        .font(.system(size: 50, weight: .medium))
                        .foregroundStyle(lit ? Color.white : Brand.sky)
                        .accessibilityHidden(true)
                    Text(label).font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.text)
                }
            }
            .frame(width: size, height: size)
            .opacity(enabled ? 1 : 0.6)
            .contentShape(Circle())
        }
        .buttonStyle(PowerStyle())
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.25), value: phase)
        .accessibilityLabel(label)
        .accessibilityValue(phase.title)
        .help(label + " · ⌘↩")
    }
}

private struct PowerStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reducedMotion ? 0.96 : 1)
            .animation(reducedMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

struct SectionName: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.text)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SecondaryText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true) }
}
