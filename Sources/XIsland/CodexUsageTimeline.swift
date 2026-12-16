import Foundation

enum CodexUsageTimeline {
    static let localDayCount = 2

    /// Account date keys use the Gregorian calendar regardless of the user's
    /// preferred display calendar. Keep local time zones (including DST) while
    /// sharing that date-key convention across every usage source.
    static func calendar(timeZone: TimeZone = .autoupdatingCurrent) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func lastHoursIncludingCurrent(count: Int, now: Date, calendar: Calendar) -> [Date] {
        guard count > 0, let current = calendar.dateInterval(of: .hour, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap {
            calendar.date(byAdding: .hour, value: -$0, to: current)
        }
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        String(format: "%04ld-%02ld-%02ld",
               calendar.component(.year, from: date),
               calendar.component(.month, from: date),
               calendar.component(.day, from: date))
    }

    private static func addTokens(_ total: Int64, _ tokens: Int64) -> Int64 {
        let (sum, overflow) = total.addingReportingOverflow(max(0, tokens))
        return overflow ? .max : sum
    }

    static func displayedTodayTokens(
        account: [DailyUsageBucket], local: Int64?, now: Date = Date(),
        calendar: Calendar = CodexUsageTimeline.calendar()
    ) -> Int64? {
        let today = dayKey(now, calendar: Self.calendar(timeZone: calendar.timeZone))
        var total: Int64?
        for bucket in account where bucket.startDate == today {
            total = addTokens(total ?? 0, bucket.tokens)
        }
        guard let local else { return total }
        return max(total ?? 0, local)
    }

    static func lastDaysIncludingToday(
        from buckets: [DailyUsageBucket],
        todayTokens: Int64? = nil,
        localDailyBuckets: [DailyUsageBucket] = [],
        count: Int = 30,
        now: Date = Date(),
        calendar inputCalendar: Calendar = .autoupdatingCurrent
    ) -> [DailyUsageBucket] {
        guard count > 0 else { return [] }

        let calendar = Self.calendar(timeZone: inputCalendar.timeZone)
        let today = calendar.startOfDay(for: now)
        guard let firstDay = calendar.date(
            byAdding: .day,
            value: -(count - 1),
            to: today
        ) else {
            return []
        }

        let todayKey = dayKey(today, calendar: calendar)
        let firstKey = dayKey(firstDay, calendar: calendar)
        var tokenByDate = buckets.reduce(into: [String: Int64]()) { result, bucket in
            guard bucket.startDate >= firstKey && bucket.startDate <= todayKey else { return }
            result[bucket.startDate] = addTokens(result[bucket.startDate] ?? 0, bucket.tokens)
        }

        // Only yesterday and today can use local data, even across a midnight
        // refresh when the last snapshot still contains an older day.
        let localStart = calendar.date(byAdding: .day, value: 1 - localDayCount, to: today) ?? today
        let firstLocalKey = dayKey(localStart, calendar: calendar)
        for bucket in localDailyBuckets where bucket.startDate >= firstLocalKey && bucket.tokens > 0 {
            tokenByDate[bucket.startDate] = max(
                tokenByDate[bucket.startDate] ?? 0,
                bucket.tokens
            )
        }
        if let todayTokens {
            tokenByDate[todayKey] = max(tokenByDate[todayKey] ?? 0, todayTokens)
        }

        return (0..<count).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: firstDay) else {
                return nil
            }
            let dateKey = dayKey(date, calendar: calendar)
            return DailyUsageBucket(
                startDate: dateKey,
                tokens: tokenByDate[dateKey] ?? 0
            )
        }
    }
}
