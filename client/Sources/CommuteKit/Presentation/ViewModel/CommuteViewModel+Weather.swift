import Foundation

/// The weather strip, rain warnings and the dry train suggestion.
extension CommuteViewModel {
    /// Fetches the home and work forecasts, and in schedule mode the departure station's; the
    /// provider caches them, so this is cheap to repeat.
    func updateForecasts() async {
        guard let weather, profile.weatherEnabled else { return }
        if mode == .schedule, let station = StationCatalog.station(id: scheduleRoute.originStationID) {
            let fetched = await weather.forecast(at: station.coordinate)
            if fetched != stationForecast {
                stationForecast = fetched
            }
        }
        @Sendable func fetch(_ coordinate: Coordinate?) async -> WeatherForecast? {
            guard let coordinate else { return nil }
            return await weather.forecast(at: coordinate)
        }
        async let home = fetch(profile.home.coordinate)
        async let work = fetch(profile.work.coordinate)
        let fetched = await CommuteForecasts(home: home, work: work)
        await updateWeatherDay()
        // Only on change, so an unchanged forecast doesn't redraw the card or re-plan the alerts.
        guard fetched != forecasts else { return }
        forecasts = fetched
        await rescheduleAlerts()
    }

    /// The day of the trip on the card, planned from three hours before each target like the
    /// alerts, so the strip shows that day's trains even once a trip is over.
    func updateWeatherDay() async {
        guard let departure = commutePlans[direction]?.train?.train.departureTime else { return }
        let day = DateKey.key(for: departure)
        guard weatherDay?.day != day || weatherDay?.profile != profile else { return }
        let planner = CommutePlanner(transit: services.transit, traffic: nil)
        var plans: [Direction: CommutePlan] = [:]
        for direction in Direction.allCases {
            let target = profile.targetLeave(for: direction).date(on: departure, calendar: .caltrain)
            plans[direction] = try? await planner.plan(profile: profile, direction: direction, now: target.addingTimeInterval(-3 * 3600))
        }
        weatherDay = (day, profile, plans)
    }

    /// Leaving home, getting to work, leaving work and getting home on the commute's day; in
    /// schedule mode, the next four hours at the departure station. Empty without a forecast.
    public var weatherMoments: [WeatherMoment] {
        guard profile.weatherEnabled else { return [] }
        if mode == .schedule {
            return stationForecast?.nextHours(after: now()) ?? []
        }
        guard profile.hasAddresses, let weatherDay else { return [] }
        let moments = forecasts.moments(toWork: weatherDay.plans[.homeToWork], toHome: weatherDay.plans[.workToHome])
        return moments.contains { $0.hour != nil } ? moments : []
    }

    /// Rain on the way to or from a station for the trip on the card, and for the trip back later
    /// that day, while the rider can still do something about it.
    public var rainWarnings: [RainWarning] {
        guard profile.weatherEnabled, mode == .commute, profile.hasAddresses else { return [] }
        let date = now()
        let plans = commutePlans
        guard let current = plans[direction], let day = current.train?.train.departureTime else { return [] }
        var trips = [current]
        if let back = plans[direction.reversed], let departure = back.train?.train.departureTime,
           departure > day, Calendar.caltrain.isDate(departure, inSameDayAs: day) {
            trips.append(back)
        }
        return trips.flatMap { forecasts.warnings(for: $0) }
        // A leg already behind the rider doesn't matter any more.
        .filter { $0.time.addingTimeInterval(30 * 60) > date }
    }

    /// With rain likely on the card's train, the closest train that keeps the rider dry; tapping it
    /// pins it. Only before setting off.
    public var dryTrain: TrainDeparture? {
        guard profile.weatherEnabled, mode == .commute, profile.hasAddresses,
              let plan = commutePlan, !trips.isUnderWay(plan.key), !isAwayFromStart else { return nil }
        return forecasts.dryTrain(for: plan, preferred: profile.preferredServices, now: now())
    }
}
