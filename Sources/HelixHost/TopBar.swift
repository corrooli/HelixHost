import AppKit
import SwiftUI

enum Theme {
    static let bg = Color(red: 0.055, green: 0.055, blue: 0.065)
    static let barTop = Color(red: 0.115, green: 0.115, blue: 0.13)
    static let barBottom = Color(red: 0.075, green: 0.075, blue: 0.085)
    static let hair = Color.white.opacity(0.07)
    static let ember = Color(red: 1.0, green: 0.27, blue: 0.18)
    static let amber = Color(red: 1.0, green: 0.62, blue: 0.16)
    static let mint = Color(red: 0.2, green: 0.86, blue: 0.47)
    static let fire = LinearGradient(colors: [ember, amber], startPoint: .bottomLeading, endPoint: .topTrailing)
}

// MARK: - Top bar

struct TopBar: View {
    @ObservedObject var model: HostModel
    @ObservedObject var meters: MeterModel

    var body: some View {
        ZStack {
            HStack(spacing: 8) {
                Color.clear.frame(width: 70)          // traffic lights
                RoutePill(icon: "guitars.fill", role: "INPUT", title: model.inputLabel, detail: model.inputRouteLabel,
                          meter: meters.input, menu: model.inputMenu)
                RoutePill(icon: "hifispeaker.2.fill", role: "OUTPUT", title: model.outputLabel, detail: model.outputRouteLabel,
                          meter: meters.output, menu: model.outputMenu)
                if let msg = model.message ?? model.pluginError {
                    StatusNote(text: msg)
                }
                Spacer(minLength: 8)
                StatPill(value: model.sampleRate > 0 ? HostModel.rateText(model.sampleRate) : "—", unit: "kHz",
                         menu: model.rateMenu)
                StatPill(value: model.bufferFrames > 0 ? "\(model.bufferFrames)" : "—",
                         unit: model.running ? String(format: "%.1f ms", model.latencyMs) : "smp",
                         menu: model.bufferMenu)
                PowerButton(on: model.settings.powered, running: model.running) { model.togglePower() }
                    .padding(.leading, 2)
            }
            .padding(.horizontal, 12)
        }
        .frame(height: MainWindow.barHeight)
        .background(DragArea())
        .background(
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Theme.barTop, Theme.barBottom], startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: [Theme.ember.opacity(0.07), .clear, Theme.amber.opacity(0.04)],
                               startPoint: .leading, endPoint: .trailing)
                VStack(spacing: 0) {
                    Color.white.opacity(0.06).frame(height: 1)
                    Spacer()
                    Color.black.opacity(0.6).frame(height: 1)
                }
            }
        )
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Pieces

struct RoutePill: View {
    let icon: String
    let role: String
    let title: String
    let detail: String
    let meter: MeterModel.Channel
    let menu: () -> NSMenu

    @State private var hover = false
    @State private var anchor = MenuAnchor()

    var body: some View {
        Button { anchor.pop(menu()) } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0.04)],
                                             startPoint: .top, endPoint: .bottom))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(.white.opacity(0.08), lineWidth: 1))
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(role)
                            .foregroundStyle(.white.opacity(0.38))
                        Text(detail)
                            .foregroundStyle(Theme.amber.opacity(0.85))
                    }
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .tracking(0.9)
                    .fixedSize()

                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.94))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 170, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(.white.opacity(hover ? 0.75 : 0.3))
                    }
                }
            }
            .padding(.leading, 5)
            .padding(.trailing, 12)
            .frame(height: 38)
            .background(PillBackground(hover: hover))
            .overlay(alignment: .bottom) {
                MeterBar(channel: meter)
                    .frame(height: 2.5)
                    .padding(.leading, 41)
                    .padding(.trailing, 12)
                    .padding(.bottom, 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .background(AnchorView(anchor: anchor))
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

struct StatPill: View {
    let value: String
    let unit: String
    let menu: () -> NSMenu

    @State private var hover = false
    @State private var anchor = MenuAnchor()

    var body: some View {
        Button { anchor.pop(menu()) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                Text(unit)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(PillBackground(hover: hover))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .background(AnchorView(anchor: anchor))
        .animation(.easeOut(duration: 0.15), value: hover)
    }
}

struct StatusNote: View {
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .bold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(Theme.amber)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(Theme.amber.opacity(0.1))
            .overlay(Capsule().strokeBorder(Theme.amber.opacity(0.25), lineWidth: 1)))
        .frame(maxWidth: 260, alignment: .leading)
        .help(text)
    }
}

struct PowerButton: View {
    let on: Bool
    let running: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(on ? AnyShapeStyle(Theme.fire) : AnyShapeStyle(Color.white.opacity(hover ? 0.1 : 0.06)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(on ? 0.35 : 0.1), lineWidth: 1))
                    .overlay(
                        Circle().fill(LinearGradient(colors: [.white.opacity(on ? 0.35 : 0.08), .clear],
                                                     startPoint: .top, endPoint: .center))
                            .padding(1.5)
                    )
                    .shadow(color: on ? Theme.ember.opacity(running ? 0.7 : 0.35) : .clear, radius: 9)
                Image(systemName: "power")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(on ? .white : .white.opacity(0.45))
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(PressStyle())
        .onHover { hover = $0 }
        .help(on ? "Audio on — click for standby" : "Standby — click to turn audio on")
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: on)
    }
}

struct MeterBar: View {
    let channel: MeterModel.Channel

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(LinearGradient(stops: [
                        .init(color: Theme.mint, location: 0),
                        .init(color: Theme.mint, location: 0.62),
                        .init(color: Color(red: 1, green: 0.84, blue: 0.2), location: 0.82),
                        .init(color: Theme.ember, location: 1),
                    ], startPoint: .leading, endPoint: .trailing))
                    .frame(width: w)
                    .mask(alignment: .leading) { Rectangle().frame(width: w * channel.level) }
                if channel.peak > 0.01 {
                    Rectangle().fill(Color.white.opacity(0.85))
                        .frame(width: 1.5)
                        .offset(x: max(0, w * channel.peak - 1.5))
                }
            }
            .clipShape(Capsule())
            .overlay(alignment: .trailing) {
                Circle().fill(Theme.ember)
                    .frame(width: 4, height: 4)
                    .shadow(color: Theme.ember, radius: 3)
                    .offset(x: 7)
                    .opacity(channel.clip ? 1 : 0)
            }
        }
    }
}

struct PillBackground: View {
    let hover: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(Color.white.opacity(hover ? 0.085 : 0.05))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(hover ? 0.16 : 0.1), .white.opacity(0.03)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Placeholder (while loading / if missing)

struct PluginPlaceholder: View {
    @ObservedObject var model: HostModel
    @State private var spin = false

    var body: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.13, green: 0.09, blue: 0.08), Theme.bg],
                           center: .center, startRadius: 10, endRadius: 520)
            VStack(spacing: 18) {
                switch model.plugin {
                case .loading, .ready:
                    Circle()
                        .trim(from: 0, to: 0.7)
                        .stroke(Theme.fire, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .frame(width: 34, height: 34)
                        .rotationEffect(.degrees(spin ? 360 : 0))
                        .onAppear {
                            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { spin = true }
                        }
                    Text("Starting Helix Native…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                case .failed(let msg):
                    Image(systemName: "bolt.horizontal.circle")
                        .font(.system(size: 40, weight: .thin))
                        .foregroundStyle(Theme.fire)
                    Text(msg)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Install Helix Native from Line 6, then relaunch.")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - AppKit bridges

final class MenuAnchor {
    weak var view: NSView?

    func pop(_ menu: NSMenu) {
        menu.appearance = NSAppearance(named: .darkAqua)
        if let v = view {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -6), in: v)
        } else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }
}

struct AnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> NSView {
        let v = PassthroughView()
        anchor.view = v
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
}

final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Empty bar areas drag the window.
struct DragArea: NSViewRepresentable {
    final class V: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
