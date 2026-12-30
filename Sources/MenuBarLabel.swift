import Combine
import SwiftUI

struct MenuBarDisplay: Equatable {
    let value: String
    let caption: String
    let icon: MenuBarIconStyle
    let fraction: Double

    @MainActor
    init(clock: DayClock) {
        value = clock.menuBarValueText
        caption = clock.displayCaption
        icon = clock.menuBarIconStyle
        fraction = icon == .hourglass ? 0 : floor(clock.displayedProgress * 100 + 1e-9) / 100
    }
}

/// Keep clock ticks out of the App/Scene graph and publish only visible changes.
@MainActor
final class MenuBarDisplayModel: ObservableObject {
    @Published private(set) var display: MenuBarDisplay
    private var subscription: AnyCancellable?

    init(clock: DayClock) {
        display = MenuBarDisplay(clock: clock)
        subscription = clock.objectWillChange
            // @Published sends before the value changes. Read on the next run-loop turn.
            .receive(on: RunLoop.main)
            .sink { [weak self, weak clock] in
                guard let self, let clock else { return }
                let next = MenuBarDisplay(clock: clock)
                if next != self.display { self.display = next }
            }
    }
}

struct MenuBarLabel: View {
    @StateObject private var model: MenuBarDisplayModel

    init(clock: DayClock) {
        _model = StateObject(wrappedValue: MenuBarDisplayModel(clock: clock))
    }

    var body: some View {
        HStack(spacing: 4) {
            glyph.accessibilityHidden(true)
            Text(model.display.value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
        }
        .accessibilityLabel("\(model.display.caption) \(model.display.value)")
    }

    @ViewBuilder private var glyph: some View {
        let fraction = model.display.fraction
        switch model.display.icon {
        case .hourglass:
            Image(systemName: "hourglass")
                .font(.system(size: 11, weight: .medium))
        case .pie:
            ZStack {
                MenuPieSlice(fraction: fraction).fill(.primary)
                Circle().strokeBorder(.primary, lineWidth: 1)
            }.frame(width: 13, height: 13)
        case .ring:
            ZStack {
                Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 1.5)
                Circle().trim(from: 0, to: CGFloat(fraction))
                    .stroke(.primary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(0.75)
            }.frame(width: 13, height: 13)
        case .bar:
            ZStack(alignment: .leading) {
                Capsule().strokeBorder(.primary, lineWidth: 1)
                GeometryReader { geometry in
                    Capsule().fill(.primary)
                        .frame(width: geometry.size.width * CGFloat(fraction))
                }.padding(1.5)
            }.frame(width: 16, height: 6)
        case .clock:
            ZStack {
                Circle().strokeBorder(.primary, lineWidth: 1)
                MenuClockHands(fraction: fraction)
                    .stroke(.primary, style: StrokeStyle(lineWidth: 1, lineCap: .round))
            }.frame(width: 13, height: 13)
        }
    }
}

private struct MenuPieSlice: Shape {
    let fraction: Double
    func path(in rect: CGRect) -> Path {
        guard fraction > 0 else { return Path() }
        if fraction >= 1 { return Path(ellipseIn: rect) }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: center)
        path.addArc(center: center, radius: min(rect.width, rect.height) / 2,
                    startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        path.closeSubpath()
        return path
    }
}

private struct MenuClockHands: Shape {
    let fraction: Double
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.32
        let angle = CGFloat(fraction) * .pi * 2 - .pi / 2
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - radius))
        path.addLine(to: center)
        path.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
        return path
    }
}
