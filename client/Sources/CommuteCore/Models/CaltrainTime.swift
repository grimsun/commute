import Foundation

/// A wall-clock time in the Caltrain time zone, independent of date.
public struct TimeOfDay: Codable, Hashable, Comparable, Sendable {
    public var hour: Int
    public var minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = hour
        self.minute = minute
    }

    public init(date: Date, calendar: Calendar = .caltrain) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        self.init(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }

    public func date(on day: Date, calendar: Calendar = .caltrain) -> Date {
        let start = calendar.startOfDay(for: day)
        return calendar.date(byAdding: .minute, value: hour * 60 + minute, to: start) ?? start
    }

    public static func < (lhs: TimeOfDay, rhs: TimeOfDay) -> Bool {
        (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
    }
}

extension Calendar {
    /// Caltrain schedules are published in Pacific time regardless of where the phone is.
    public static var caltrain: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        return calendar
    }
}

extension Date {
    /// "8:20 AM", in Caltrain's time zone wherever the phone is.
    public var caltrainTime: String {
        formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: Calendar.caltrain.timeZone))
    }
}
