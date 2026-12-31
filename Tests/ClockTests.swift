import AppKit
import Foundation
import Combine

@main
struct ClockTests {
    @MainActor
    static func main() async {
        let suite = "DayProgress.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var date = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
        let clock = DayClock(defaults: defaults, dateProvider: { date }, startsTimer: false)
        clock.timeZoneID = "UTC"
        clock.language = .english
        assert(clock.progress == 0.5)
        assert(clock.percentText == "50.0%")
        clock.progressMode = .remaining
        assert(clock.percentText == "50.0%")
        clock.percentPrecision = .integer
        assert(clock.percentText == "50%")
        clock.mode = .custom
        clock.customStartMinutes = 8 * 60
        clock.customEndMinutes = 12 * 60
        assert(clock.isWindowComplete)
        assert(clock.percentText == "0%")
        assert(clock.windowTitle.contains("08:00"))
        clock.timeZoneID = "Asia/Shanghai"
        assert(clock.todayTitle.contains("Oct"))
        clock.language = .chinese
        assert(clock.todayTitle.contains("10月"))
        clock.mode = .natural
        clock.timeZoneID = "UTC"
        clock.progressMode = .elapsed
        clock.percentPrecision = .decimal
        let model = MenuBarDisplayModel(clock: clock)
        var publications = 0
        let subscription = model.$display.dropFirst().sink { _ in publications += 1 }
        date = date.addingTimeInterval(10)
        clock.refresh()
        try! await Task.sleep(nanoseconds: 50_000_000)
        assert(publications == 0, "Unchanged menu text must not publish")
        date = date.addingTimeInterval(80)
        clock.refresh()
        try! await Task.sleep(nanoseconds: 50_000_000)
        assert(model.display.value == "50.1%")
        assert(publications == 1)
        clock.language = .english
        try! await Task.sleep(nanoseconds: 50_000_000)
        assert(model.display.caption == "Today elapsed")
        assert(publications == 2, "Accessibility caption must update with language")
        clock.timeZoneID = "Asia/Shanghai"
        try! await Task.sleep(nanoseconds: 50_000_000)
        assert(model.display.value == clock.percentText)
        assert(clock.todayTitle.contains("Oct"))
        withExtendedLifetime(subscription) {}
        weak var released: MenuBarDisplayModel?
        do {
            let transient = MenuBarDisplayModel(clock: clock)
            released = transient
        }
        assert(released == nil, "Clock subscription must not retain its display model")
        clock.timeZoneID = "UTC"
        clock.mode = .natural
        date = ISO8601DateFormatter().date(from: "2026-10-28T01:30:00Z")!
        clock.refresh()
        clock.menuBarValueStyle = .hours
        clock.progressMode = .elapsed
        assert(clock.menuBarValueText == "1.5 h")
        clock.progressMode = .remaining
        assert(clock.menuBarValueText == "22.5 h")
        clock.menuBarIconStyle = .pie
        assert(MenuBarDisplay(clock: clock).icon == .pie)
        assert(defaults.string(forKey: DayClock.Key.menuBarIconStyle) == "pie")
        assert(defaults.string(forKey: DayClock.Key.menuBarValueStyle) == "hours")
        clock.mode = .custom
        clock.customStartMinutes = 8 * 60
        clock.customEndMinutes = 12 * 60
        date = ISO8601DateFormatter().date(from: "2026-10-28T12:00:00Z")!
        clock.refresh()
        assert(clock.isWindowComplete)
        date = ISO8601DateFormatter().date(from: "2026-10-29T08:00:00Z")!
        clock.refresh()
        assert(!clock.isWindowComplete)
        clock.customStartMinutes = 22 * 60
        clock.customEndMinutes = 6 * 60
        date = ISO8601DateFormatter().date(from: "2026-10-29T05:00:00Z")!
        clock.refresh()
        assert(!clock.isWindowComplete)
        date = ISO8601DateFormatter().date(from: "2026-10-29T06:00:00Z")!
        clock.refresh()
        assert(clock.isWindowComplete)
        for style in [MenuBarIconStyle.pie, .ring, .bar, .clock] {
            func pixels(_ fraction: Double) -> Data {
                let context = MenuBarIconRenderer.bitmap(style: style, fraction: fraction)
                return Data(bytes: context.data!, count: context.bytesPerRow * context.height)
            }
            for fraction in [0.0, 0.11, 0.5, 1.0] {
                let bytes = pixels(fraction)
                assert(stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 0 }, "Empty icon for \(style) at \(fraction)")
                let image = MenuBarIconRenderer.image(style: style, fraction: fraction)
                assert(image.isTemplate && image.size == MenuBarIconRenderer.size(for: style))
            }
            assert(pixels(0.25) != pixels(0.75), "Icon must reflect progress for \(style)")
        }
        print("Clock boundary, precision, timezone, localization and menu bar rendering checks passed")
    }
}
