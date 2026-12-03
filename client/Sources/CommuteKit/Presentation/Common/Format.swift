import Foundation

/// Times, countdowns and durations as the card and list show them.
enum Format {
    static func time(_ date: Date) -> String {
        date.caltrainTime
    }

    static func day(_ date: Date, relativeTo now: Date) -> String {
        let calendar = Calendar.caltrain
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day
        switch offset {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        // Within the coming week the weekday is enough: "Monday".
        case let days? where (2...6).contains(days): return weekday(date)
        default: return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: calendar.timeZone))
        }
    }

    /// "7:12", without AM/PM, where space is short.
    static func shortTime(_ date: Date) -> String {
        shortTimeFormatter.string(from: date)
    }

    private static let shortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = Calendar.caltrain.timeZone
        formatter.dateFormat = "h:mm"
        return formatter
    }()

    /// "Saturday".
    static func weekday(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(timeZone: Calendar.caltrain.timeZone).weekday(.wide))
    }

    /// "Oct 24".
    static func shortDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(timeZone: Calendar.caltrain.timeZone).month(.abbreviated).day())
    }

    /// "8 min", "1h 52 min", "2h".
    static func minutes(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int((interval / 60).rounded()))
        if minutes < 60 {
            return "\(minutes) min"
        }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60) min"
    }

    /// Time left until `date`, rounded up so a countdown never reaches 0 early: "22 min", "1h 52 min",
    /// and "1 min" through the last minute.
    static func countdown(to date: Date, from now: Date) -> String {
        minutes(max(1, ceil(date.timeIntervalSince(now) / 60)) * 60)
    }

    /// "in 12 min", "now", "3 min ago".
    static func relative(_ date: Date, from now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if abs(seconds) < 60 {
            return "now"
        }
        if seconds > 0 {
            return "in \(countdown(to: date, from: now))"
        }
        return "\(minutes(-seconds)) ago"
    }
}
