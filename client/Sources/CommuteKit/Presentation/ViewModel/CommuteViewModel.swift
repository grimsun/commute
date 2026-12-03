import Foundation
import Observation
import SwiftUI

/// A planned train that just became too late, shown as "Missed it!" before the next one.
public struct MissedTrain: Sendable {
    public var direction: Direction
    public var option: TrainOption
    public var until: Date
}

/// Which plan a card or map shows: a commute direction, or the schedule mode's stations.
enum PlanKey: Hashable {
    case commute(Direction)
    case schedule
}

@MainActor
@Observable
public final class CommuteViewModel {
    public internal(set) var profile: CommuteProfile = .default
    /// Commute during the commute window on commute days, schedule otherwise, unless switched by hand.
    public internal(set) var mode: AppMode = .commute
    var schedulePick: String?
    /// Schedule mode on the next day running the other timetable (weekday vs weekend); `nil` is today.
    var scheduleKindChoice: ScheduleDay.Kind?
    /// Days from today to the day schedule mode shows; 0 for today.
    public internal(set) var scheduleDayOffset = 0
    /// The commute direction; schedule mode keeps its own stations in `scheduleRoute`.
    public internal(set) var direction: Direction
    /// Plans for both commute directions and the schedule stations, so switching never waits or flashes.
    var plans: [PlanKey: CommutePlan] = [:]
    public var plan: CommutePlan? { plans[currentKey] }
    /// Track and stop times of the train on each card, for the map.
    var paths: [PlanKey: TrainPath] = [:]
    public var trainPath: TrainPath? { paths[currentKey] }
    var currentKey: PlanKey { mode == .schedule ? .schedule : .commute(direction) }
    /// Set for `missedDisplay` when a refresh moves past a train that just became too late.
    public internal(set) var missedTrain: MissedTrain?
    static let missedDisplay: TimeInterval = 10
    public internal(set) var errorMessage: String?
    /// False until the saved profile is loaded; settings should not open before then.
    public internal(set) var isLoaded = false

    public internal(set) var timetableInfo: TimetableInfo?
    /// Which timetable runs on the day of the card's train ("Weekday schedule", holidays).
    public internal(set) var scheduleDay: ScheduleDay?
    public internal(set) var isUpdatingTimetable = false
    /// When background refresh should next re-plan the alerts; the app asks iOS for it on leaving.
    public internal(set) var nextBackgroundRefresh = Date().addingTimeInterval(LeaveAlertPlanner.refreshInterval)
    /// Whether iOS lets leave alerts show; Settings warns when they're on but blocked.
    public internal(set) var alertAuthorization: AlertAuthorization = .allowed
    public internal(set) var timetableError: String?

    /// Trips under way (and on which train) or ended by hand; saved in `departureLog`.
    var trips = TripRecord()
    /// Location shows the rider away from the trip's starting place (false when unknown).
    public internal(set) var isAwayFromStart = false
    var isWatchingLocation = false

    let profileStore: CommuteProfileStore
    let timetable: TimetableStore
    let factory: CommuteServiceFactory
    let traffic: TrafficProvider?
    let access: StationAccessProvider
    let departureLog: DepartureLog
    let location: LocationProviding?
    let liveActivity: LiveActivityUpdating?
    let now: () -> Date
    /// The mode-specific implementations; rebuilt when the data source changes.
    var services: CommuteServices
    /// Driving estimates by direction. They need Apple Maps, so they load after the plans show
    /// and are kept a few minutes instead of being asked for on every refresh.
    var didFinishLaunch = false
    var carEstimates: [Direction: (option: CarOption?, at: Date)] = [:]
    let weather: WeatherProviding?
    /// Forecasts at the home and work addresses.
    var forecasts = CommuteForecasts()
    /// Schedule mode: the forecast at its departure station, for the coming hours.
    var stationForecast: WeatherForecast?
    /// The day the weather strip covers, with its morning and evening plans; re-planned when the
    /// day or the profile changes.
    var weatherDay: (day: Int, profile: CommuteProfile, plans: [Direction: CommutePlan])?
    static let carEstimateLifetime: TimeInterval = 5 * 60
    /// A direction flipped by hand, kept until the current trip changes (see `CommuteWindow`).
    var directionOverride = ManualOverride<Direction, CommuteKey>()
    /// A mode switched by hand, kept while the automatic choice stays the same.
    var modeOverride = ManualOverride<AppMode, AppMode>()
    /// Trains the rider picked this session, by commute; dropped once they can't be caught.
    var picks: [CommuteKey: String] = [:]
    var refreshGeneration = 0
    var didLoadProfile = false

    #if DEBUG
    /// Launch option for demos: marks the current commute's trip as taken on this train number,
    /// as if "On my way" had been tapped; "none" clears it and "ended" is "End trip".
    public var debugTripNumber: String?
    #endif

    /// Without home and work addresses there is no commute to plan: schedule only, no alerts.
    public var hasAddresses: Bool { profile.hasAddresses }

    /// Schedule mode's stations: the last ones looked up, else the current commute's.
    public var scheduleRoute: StationRoute {
        profile.scheduleRoute ?? StationRoute(
            originStationID: profile.originStationID(for: direction),
            destinationStationID: profile.destinationStationID(for: direction)
        )
    }

    /// The stations on screen.
    public var route: StationRoute {
        mode == .schedule ? scheduleRoute : StationRoute(
            originStationID: profile.originStationID(for: direction),
            destinationStationID: profile.destinationStationID(for: direction)
        )
    }

    /// The profile behind the card and map: in schedule mode the stations are both ends, with
    /// no travel to them, no buffer, and the next train from now.
    public var routeProfile: CommuteProfile {
        mode == .schedule ? profile.stationToStation(scheduleRoute, at: now()) : profile
    }

    public init(
        profileStore: CommuteProfileStore,
        timetable: TimetableStore,
        factory: CommuteServiceFactory,
        traffic: TrafficProvider?,
        access: StationAccessProvider,
        departureLog: DepartureLog = DepartureLog(),
        location: LocationProviding? = nil,
        liveActivity: LiveActivityUpdating? = nil,
        weather: WeatherProviding? = nil,
        savedProfile: CommuteProfile? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.weather = weather
        self.profileStore = profileStore
        self.timetable = timetable
        self.factory = factory
        self.traffic = traffic
        self.access = access
        self.departureLog = departureLog
        self.location = location
        self.liveActivity = liveActivity
        self.now = now
        // The saved profile when read ahead (see `run()`), so the first frame looks right.
        let profile = savedProfile ?? .default
        self.profile = profile
        self.direction = CommuteWindow.activeDirection(profile: profile, now: now())
        self.services = factory.services(for: profile.dataSource)
    }

    // MARK: Lifecycle

    /// Loads saved state, then refreshes every minute, and also the moment a planned train becomes
    /// too late so the card moves to the next one without waiting. Runs until the task is cancelled.
    public func run() async {
        if !didLoadProfile {
            didLoadProfile = true
            profile = await profileStore.loadProfile() ?? .default
            services = factory.services(for: profile.dataSource)
            // Settle the mode before anything shows, so the sheet opens at that mode's size.
            await updateMode(at: now())
            isLoaded = true
            timetableInfo = await timetable.info()
            #if DEBUG
            await applyDebugTrip()
            #endif
            await loadDepartures()
            await refresh()
            didFinishLaunch = true
            await updateAlertAuthorization()
            await rescheduleAlerts()
            await watchLocation()
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(nextRefreshDelay()))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    /// Called when the app returns to the foreground. Back from the background, it starts in the
    /// automatic mode again, like a fresh launch.
    public func becameActive(fromBackground: Bool = false) async {
        // The launch itself becomes active too; `run()` does that first refresh.
        guard didFinishLaunch else { return }
        if fromBackground {
            modeOverride.clear()
            scheduleKindChoice = nil
        }
        // Notifications may have been turned on or off in the Settings app meanwhile.
        await updateAlertAuthorization()
        await loadDepartures()
        await refresh()
        await rescheduleAlerts()
    }

    /// Background app refresh: re-plans the alerts from the timetable, with Caltrain's live delays
    /// when a trip is close, so they follow delays and stay a week ahead without opening the app.
    public func refreshInBackground() async {
        if !didLoadProfile {
            // Launched in the background: `run()` loads everything again once the app is opened.
            profile = await profileStore.loadProfile() ?? .default
            services = factory.services(for: profile.dataSource)
        }
        guard profile.leaveAlertsEnabled, profile.hasAddresses else { return }
        let date = now()
        await loadDepartures()
        if let feed = services.liveFeed, await isTripSoon(at: date) {
            await feed.refreshIfDue()
        }
        await updateForecasts()
        await rescheduleAlerts()
    }

    /// The current commute's train leaves within the live-data lead, or is under way.
    func isTripSoon(at date: Date) async -> Bool {
        let planner = CommutePlanner(transit: services.transit, traffic: nil)
        let active = CommuteWindow.activeDirection(profile: profile, now: date)
        guard let train = try? await planner.plan(profile: profile, direction: active, now: date).train?.train else { return false }
        return train.departureTime.timeIntervalSince(date) <= Self.liveDataLead && date < train.arrivalTime
    }

    /// `userInitiated` (the refresh button) may fetch live data sooner than the automatic cadence.
    public func refresh(userInitiated: Bool = false) async {
        let previousPicks = picks
        let date = now()
        await updateMode(at: date)
        updateDirection(at: date)
        scheduleDayOffset = await resolveScheduleDayOffset(at: date)
        // A pick is for one trip; once the window moves to the next, it no longer applies.
        picks = picks.filter { key, _ in key == CommuteWindow.key(for: key.direction, profile: profile, now: date) }

        // Later requests win; an older response that lands late is dropped.
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            var newPlans = try await computePlans(at: date)
            // Live delays only around a trip, and only as often as the feed allows; then re-plan with them.
            // Re-planned only when predictions changed since the plans above were made.
            if let feed = services.liveFeed, wantsLiveData(newPlans, at: date) {
                let used = await feed.latest()?.fetchedAt
                if plans.isEmpty {
                    // Nothing on screen yet (launch): show the timetable now rather than wait on the network.
                    guard generation == refreshGeneration else { return }
                    show(newPlans, at: date)
                }
                await feed.refreshIfDue(manual: userInitiated)
                if await feed.latest()?.fetchedAt != used {
                    newPlans = try await computePlans(at: date)
                }
            }
            guard generation == refreshGeneration else { return }
            show(newPlans, at: date)
            // A pick the planner no longer follows has departed or become uncatchable.
            if newPlans[.schedule]?.train?.isManual != true {
                schedulePick = nil
            }
            picks = picks.filter { key, _ in newPlans[.commute(key.direction)]?.train?.isManual == true }
        } catch {
            guard generation == refreshGeneration else { return }
            plans = [:]
            errorMessage = Self.message(for: error)
        }
        Task { await updateCarEstimates(at: date) }
        Task { await updateForecasts() }
        timetableInfo = await timetable.info()
        scheduleDay = await timetable.scheduleDay(for: plan?.train?.train.departureTime ?? date)
        await loadPaths()
        await syncLiveActivity()
        if generation == refreshGeneration, previousPicks != self.picks {
            await rescheduleAlerts()
        }
        await detectDeparture(at: date)
    }

    func show(_ newPlans: [PlanKey: CommutePlan], at date: Date) {
        noteMissedTrains(replacedBy: newPlans, at: date)
        // Animated so a train change (missed → next) slides in rather than snapping.
        withAnimation(.smooth(duration: 0.35)) {
            plans = newPlans
            errorMessage = nil
            // A trip that just ended hands over to the next one.
            updateDirection(at: date)
        }
    }

    /// Paths for the train each direction's card shows: the one being taken, else the planned one.
    func loadPaths() async {
        var loaded: [PlanKey: TrainPath] = [:]
        for (key, plan) in plans {
            var train = plan.train?.train
            if case .commute(let direction) = key {
                let elsewhere = direction == self.direction ? commuteElsewhereTrain : nil
                train = takenTrain(direction: direction, plan: plan) ?? elsewhere ?? train
            }
            guard let train else { continue }
            if let existing = paths[key], existing.tripID == train.tripID {
                loaded[key] = existing
            } else if let path = await timetable.path(for: train) {
                loaded[key] = path
            }
        }
        paths = loaded
    }

    /// Stops and times for any listed train, for the inline stop list.
    public func path(for train: TrainDeparture) async -> TrainPath? {
        await timetable.path(for: train)
    }

    /// Both commute directions (they also drive alerts, location and the Lock Screen) and the
    /// schedule stations. The schedule plan has no car or traffic lookups.
    func computePlans(at date: Date) async throws -> [PlanKey: CommutePlan] {
        // Trains only; driving estimates are attached from `carEstimates`.
        let planner = CommutePlanner(transit: services.transit, traffic: nil)
        let profile = profile
        let picks = picks
        let scheduleDate = Calendar.caltrain.date(byAdding: .day, value: scheduleDayOffset, to: date) ?? date
        let scheduleProfile = profile.stationToStation(scheduleRoute, at: scheduleDate)
        let toWorkPick = picks.first { $0.key.direction == .homeToWork }?.value
        let toHomePick = picks.first { $0.key.direction == .workToHome }?.value
        async let toWork = planner.plan(profile: profile, direction: .homeToWork, now: date, pickedTripID: toWorkPick)
        async let toHome = planner.plan(profile: profile, direction: .workToHome, now: date, pickedTripID: toHomePick)
        async let schedule = planner.plan(profile: scheduleProfile, direction: .homeToWork, now: scheduleDate, pickedTripID: schedulePick)
        var plans: [PlanKey: CommutePlan] = [:]
        // Each mode shows its own error; the other mode keeps working.
        switch mode {
        case .commute:
            plans[.commute(.homeToWork)] = try await toWork
            plans[.commute(.workToHome)] = try await toHome
            plans[.schedule] = try? await schedule
        case .schedule:
            plans[.schedule] = try await schedule
            plans[.commute(.homeToWork)] = try? await toWork
            plans[.commute(.workToHome)] = try? await toHome
        }
        for direction in Direction.allCases {
            plans[.commute(direction)]?.car = carEstimates[direction]?.option
        }
        return plans
    }

    /// Asks for driving estimates that are missing or stale, then adds them to the shown plans.
    func updateCarEstimates(at date: Date) async {
        guard let traffic else { return }
        let stale = Direction.allCases.filter { direction in
            carEstimates[direction].map { date.timeIntervalSince($0.at) > Self.carEstimateLifetime || $0.at > date } ?? true
        }
        guard !stale.isEmpty else { return }
        let planner = CommutePlanner(transit: services.transit, traffic: traffic)
        let profile = profile
        // Marked first, so refreshes in the meantime don't ask again.
        for direction in stale {
            carEstimates[direction] = (carEstimates[direction]?.option, date)
        }
        await withTaskGroup(of: (Direction, CarOption?).self) { group in
            for direction in stale {
                group.addTask { (direction, await planner.carOption(profile: profile, direction: direction, now: date)) }
            }
            for await (direction, option) in group {
                carEstimates[direction] = (option, date)
                plans[.commute(direction)]?.car = option
            }
        }
    }

    /// How close a departure must be before live delays are worth a request.
    static let liveDataLead: TimeInterval = 90 * 60

    /// Live data matters only when the train on screen leaves soon or is being ridden.
    func wantsLiveData(_ plans: [PlanKey: CommutePlan], at date: Date) -> Bool {
        guard let plan = plans[currentKey] else { return false }
        let taken = mode == .commute ? takenTrain(direction: direction, plan: plan) : nil
        let train = taken ?? plan.train?.train ?? plan.upcoming.first { $0.departureTime > date }
        guard let train else { return false }
        return train.departureTime.timeIntervalSince(date) <= Self.liveDataLead && date < train.arrivalTime
    }

    /// Seconds until the next refresh: a minute, or just after the next too-late moment.
    func nextRefreshDelay() -> TimeInterval {
        let date = now()
        let deadlines = plans.values.compactMap { $0.train?.attempts.tooLateAt }.filter { $0 > date }
        guard let next = deadlines.min() else { return 60 }
        return min(60, max(1, next.timeIntervalSince(date) + 1))
    }

    /// A commute's planned train that the new plans dropped because it just became too late
    /// (not one the rider is taking) gets a moment on the card as "Missed it!".
    func noteMissedTrains(replacedBy newPlans: [PlanKey: CommutePlan], at date: Date) {
        for direction in Direction.allCases {
            guard let oldPlan = plans[.commute(direction)], let old = oldPlan.train,
                  newPlans[.commute(direction)]?.train?.train.id != old.train.id,
                  date > old.attempts.tooLateAt, date.timeIntervalSince(old.attempts.tooLateAt) < 60,
                  takenTrain(direction: direction, plan: oldPlan) == nil else { continue }
            missedTrain = MissedTrain(direction: direction, option: old, until: date.addingTimeInterval(Self.missedDisplay))
        }
    }

    /// The just-missed train for the card on screen, while its moment lasts.
    public func missedOption(at date: Date) -> TrainOption? {
        guard mode == .commute, let missedTrain, missedTrain.direction == direction, date < missedTrain.until else { return nil }
        return missedTrain.option
    }

    /// The view model's clock; views use it so countdowns agree with the plan.
    public func currentDate() -> Date {
        now()
    }

    // MARK: Current commute

    /// The trip on screen; late at night that is tomorrow morning's.
    var currentCommute: CommuteKey {
        commutePlan?.key ?? CommuteKey(date: now(), direction: direction)
    }

    /// The commute direction's plan, in either mode.
    var commutePlan: CommutePlan? {
        plans[.commute(direction)]
    }

    var commutePlans: [Direction: CommutePlan] {
        Dictionary(uniqueKeysWithValues: Direction.allCases.compactMap { direction in
            plans[.commute(direction)].map { (direction, $0) }
        })
    }

    static func message(for error: Error) -> String {
        switch error {
        case PlannerError.sameStation:
            "Home and work use the same station. Pick different stations in Settings."
        case PlannerError.unknownStation(let id), SampleTransitError.unknownStation(let id):
            "Unknown station “\(id)”. Pick a station in Settings."
        case is URLError, is TimetableSourceError, is ZipError, is GTFSError:
            "Couldn’t download the Caltrain timetable. Check your connection and tap Refresh to retry."
        default:
            "Couldn’t load trains. Tap Refresh to retry."
        }
    }
}