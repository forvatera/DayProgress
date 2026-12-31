import AppKit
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
        if model.display.icon == .hourglass {
            Image(systemName: "hourglass")
                .font(.system(size: 11, weight: .medium))
        } else {
            Image(nsImage: MenuBarIconRenderer.image(style: model.display.icon, fraction: model.display.fraction))
                .renderingMode(.template)
        }
    }
}

/// MenuBarExtra reliably hosts Image labels. Draw template images at Retina resolution.
enum MenuBarIconRenderer {
    static func size(for style: MenuBarIconStyle) -> CGSize {
        style == .bar ? CGSize(width: 17, height: 9) : CGSize(width: 15, height: 15)
    }

    static func image(style: MenuBarIconStyle, fraction: Double) -> NSImage {
        let bitmap = bitmap(style: style, fraction: fraction)
        let result = NSImage(cgImage: bitmap.makeImage()!, size: size(for: style))
        result.isTemplate = true
        return result
    }

    static func bitmap(style: MenuBarIconStyle, fraction: Double) -> CGContext {
        let size = size(for: style)
        let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                                bitsPerComponent: 8, bytesPerRow: Int(size.width * 2) * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.scaleBy(x: 2, y: 2)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        let f = min(max(fraction, 0), 1)
        let white = CGColor(gray: 1, alpha: 1)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius: CGFloat = 6
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let start = CGFloat.pi / 2
        let end = start - CGFloat(f) * .pi * 2
        switch style {
        case .hourglass:
            break // The original SF Symbol is used for this style.
        case .pie:
            context.setFillColor(white)
            if f >= 1 {
                context.fillEllipse(in: circle)
            } else if f > 0 {
                context.move(to: center)
                context.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)
                context.closePath()
                context.fillPath()
            }
            context.setStrokeColor(white)
            context.setLineWidth(1)
            context.strokeEllipse(in: circle)
        case .ring:
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
            context.setLineWidth(1.7)
            context.strokeEllipse(in: circle)
            if f > 0 {
                context.setStrokeColor(white)
                if f >= 1 { context.strokeEllipse(in: circle) }
                else {
                    context.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)
                    context.strokePath()
                }
            }
        case .bar:
            let bar = CGRect(x: 1, y: 1.5, width: 15, height: 6)
            let outline = CGPath(roundedRect: bar, cornerWidth: 3, cornerHeight: 3, transform: nil)
            context.setStrokeColor(white)
            context.setLineWidth(1)
            context.addPath(outline)
            context.strokePath()
            if f > 0 {
                context.saveGState()
                context.addPath(outline)
                context.clip()
                context.setFillColor(white)
                context.fill(CGRect(x: 2, y: 2.5, width: 13 * CGFloat(f), height: 4))
                context.restoreGState()
            }
        case .clock:
            context.setStrokeColor(white)
            context.setLineWidth(1)
            context.strokeEllipse(in: circle)
            context.setLineWidth(1.2)
            context.move(to: CGPoint(x: center.x, y: center.y + 4))
            context.addLine(to: center)
            context.addLine(to: CGPoint(x: center.x + cos(end) * 4, y: center.y + sin(end) * 4))
            context.strokePath()
        }
        return context
    }
}
