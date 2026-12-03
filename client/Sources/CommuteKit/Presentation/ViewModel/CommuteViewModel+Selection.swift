import Foundation
import SwiftUI

/// Mode, direction, schedule day and stations, and picked trains: what the card shows.
extension CommuteViewModel {
    /// Commute: shows the other direction. Schedule: swaps the two stations.
    public func toggleDirection() async {
        if mode == .schedule {
            await setScheduleRoute(scheduleRoute.reversed)
            return
        }
        // Both directions are already planned; just show the other one, crossfading.
        let active = activeCommute(at: now())
        withAnimation(.smooth(duration: 0.3)) {
            direction = direction.reversed
        }
        directionOverride.set(direction, automatic: active.direction, context: active)
        // "Away" is relative to this direction's starting place.
        await detectDeparture(at: now())
    }

    func updateDirection(at date: Date) {
        let active = activeCommute(at: date)
        direction = directionOverride.resolve(automatic: active.direction, context: active)
    }

    /// The trip from `CommuteWindow`, unless it is already done (the rider reached the door):
    /// then the next one, e.g. the evening trip once at work.
    func activeCommute(at date: Date) -> CommuteKey {
        let active = CommuteWindow.activeDirection(profile: profile, now: date)
        let key = CommuteWindow.key(for: active, profile: profile, now: date)
        guard isFinished(key, at: date) else { return key }
        return CommuteWindow.key(for: active.reversed, profile: profile, now: date)
    }

    func isFinished(_ key: CommuteKey, at date: Date) -> Bool {
        guard let plan = plans[.commute(key.direction)], plan.key == key else { return false }
        return trips.isComplete(key, in: plan, preferred: profile.preferredServices, now: date)
    }

    // MARK: Mode

    /// Switches between commute and schedule; the choice holds until the automatic one changes
    /// (the commute window opens or closes) or the app comes back from the background.
    public func toggleMode() async {
        guard profile.hasAddresses else { return }
        let automatic = await automaticMode(at: now())
        let newMode = mode.other
        modeOverride.set(newMode, automatic: automatic, context: automatic)
        withAnimation(.smooth(duration: 0.3)) {
            mode = newMode
        }
        await refresh()
    }

    func automaticMode(at date: Date) async -> AppMode {
        guard profile.hasAddresses else { return .schedule }
        let isHoliday = await timetable.scheduleDay(for: date)?.holidayName != nil
        return CommuteWindow.isCommuteTime(profile: profile, now: date, isHoliday: isHoliday) ? .commute : .schedule
    }

    func updateMode(at date: Date) async {
        let automatic = await automaticMode(at: date)
        let newMode = modeOverride.resolve(automatic: automatic, context: automatic)
        guard newMode != mode else { return }
        withAnimation(.smooth(duration: 0.3)) {
            mode = newMode
        }
    }

    /// Schedule mode: flips between the weekday and weekend timetables. The other one shows the
    /// next day running it, at the same time; flipping back returns to today.
    public func toggleScheduleKind() async {
        guard mode == .schedule, let shown = scheduleDay?.kind else { return }
        let target: ScheduleDay.Kind = shown == .weekday ? .weekend : .weekday
        let today = await timetable.scheduleDay(for: now())?.kind
        scheduleKindChoice = target == today ? nil : target
        schedulePick = nil
        await refresh()
    }

    /// The first day from today running the chosen timetable (holidays count as weekend days).
    func resolveScheduleDayOffset(at date: Date) async -> Int {
        guard let choice = scheduleKindChoice else { return 0 }
        for offset in 0..<14 {
            guard let day = Calendar.caltrain.date(byAdding: .day, value: offset, to: date),
                  let schedule = await timetable.scheduleDay(for: day) else { continue }
            if schedule.kind == choice && (choice == .weekend || schedule.holidayName == nil) {
                return offset
            }
        }
        return 0
    }

    /// The moment the card and list are relative to: now, or the same time on the chosen day.
    public func displayDate(for date: Date) -> Date {
        guard mode == .schedule, scheduleDayOffset != 0 else { return date }
        return Calendar.caltrain.date(byAdding: .day, value: scheduleDayOffset, to: date) ?? date
    }

    /// Schedule mode's stations; remembered for next time.
    public func setScheduleRoute(_ route: StationRoute) async {
        guard route.originStationID != route.destinationStationID,
              StationCatalog.station(id: route.originStationID) != nil,
              StationCatalog.station(id: route.destinationStationID) != nil,
              route != profile.scheduleRoute else { return }
        profile.scheduleRoute = route
        schedulePick = nil
        await profileStore.saveProfile(profile)
        await refresh()
    }

    // MARK: Picking a train

    /// Follows `train` for the current trip instead of the target-time train.
    public func pick(_ train: TrainDeparture) async {
        guard let plan, plan.upcoming.contains(where: { $0.id == train.id }),
              plan.isCatchable(train, at: now()), train.id != plan.train?.train.id else { return }
        if mode == .schedule {
            schedulePick = train.tripID
            await refresh()
            return
        }
        picks[plan.key] = train.tripID
        await refresh()
        await rescheduleAlerts()
    }

    /// Back to the train chosen from the target time.
    public func clearPick() async {
        if mode == .schedule {
            schedulePick = nil
            await refresh()
            return
        }
        picks = picks.filter { $0.key.direction != direction }
        await refresh()
        await rescheduleAlerts()
    }
}
