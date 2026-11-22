import XCTest
@testable import CommuteCore

final class WeatherTests: XCTestCase {
    private let calendar = Calendar.caltrain

    override func tearDown() {
        StubURLProtocol.handler = nil
        super.tearDown()
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// Open-Meteo's shape: each value covers the hour before its timestamp.
    private func forecastJSON() -> Data {
        let times = [at(19, 8), at(19, 9), at(19, 10)].map { Int($0.timeIntervalSince1970) }
        return Data("""
        {"latitude":37.79,"longitude":-122.41,"hourly_units":{"time":"unixtime"},
         "hourly":{"time":\(times),"precipitation_probability":[10,70,null],"precipitation":[0.0,0.8,null],
                   "weather_code":[2,63,null],"temperature_2m":[11.5,10.2,null],"is_day":[0,1,1]}}
        """.utf8)
    }

    func testParsesHourlyRainAsTheHourBefore() throws {
        let forecast = try OpenMeteoWeather.parse(forecastJSON(), fetchedAt: at(19, 6))

        XCTAssertEqual(forecast.hours.map(\.start), [at(19, 7), at(19, 8), at(19, 9)])
        XCTAssertEqual(forecast.hours.map(\.probability), [10, 70, 0])
        XCTAssertEqual(forecast.hours[1].millimeters, 0.8)
        XCTAssertEqual(forecast.hours.map(\.isRainLikely), [false, true, false])
        XCTAssertEqual(forecast.hours.map(\.condition), [.partlyCloudy, .rain, nil])
        XCTAssertEqual(forecast.hours[0].temperature, 11.5)
        XCTAssertEqual(forecast.hours.map(\.isDaylight), [false, true, true])
    }

    func testFourMomentsFromTheDaysPlans() async throws {
        var profile = CommuteProfile.default
        profile.homeStationMinutes = 10
        profile.workStationMinutes = 10
        let planner = { (trains: [TrainDeparture]) in CommutePlanner(transit: FixedTransitProvider(departures: trains), traffic: nil, calendar: self.calendar) }
        // Morning 8:20 → 9:00; evening 17:45 → 18:25.
        let morning = TrainDeparture(tripID: "103", trainNumber: "103", service: .local, scheduledDeparture: at(19, 8, 20), scheduledArrival: at(19, 9))
        let evening = TrainDeparture(tripID: "150", trainNumber: "150", service: .local, scheduledDeparture: at(19, 17, 45), scheduledArrival: at(19, 18, 25))
        let toWork = try await planner([morning]).plan(profile: profile, direction: .homeToWork, now: at(19, 6))
        let toHome = try await planner([evening]).plan(profile: profile, direction: .workToHome, now: at(19, 15))
        let home = try OpenMeteoWeather.parse(forecastJSON(), fetchedAt: at(19, 6)) // 7–10 AM

        let moments = CommuteForecasts(home: home).moments(toWork: toWork, toHome: toHome)
        XCTAssertEqual(moments.map(\.kind), [.leaveHome, .arriveWork, .leaveWork, .arriveHome])
        XCTAssertEqual(moments.map(\.time), [at(19, 8, 7), at(19, 9, 10), at(19, 17, 32), at(19, 18, 35)])
        XCTAssertEqual(moments[0].hour?.condition, .rain, "leaving home 8:07, in the 8–9 hour")
        XCTAssertNil(moments[1].hour, "no work forecast")
        XCTAssertNil(moments[3].hour, "home forecast ends at 10")
    }

    func testRainOnlyInOverlappingHours() throws {
        let forecast = try OpenMeteoWeather.parse(forecastJSON(), fetchedAt: at(19, 6))

        XCTAssertNil(forecast.rain(from: at(19, 7, 40), to: at(19, 7, 55)))
        XCTAssertEqual(forecast.rain(from: at(19, 7, 55), to: at(19, 8, 5))?.start, at(19, 8))
        XCTAssertNil(forecast.rain(from: at(19, 9), to: at(19, 9, 10)))
    }

    func testWarnsForEachOutdoorLeg() async throws {
        var profile = CommuteProfile.default
        profile.homeStationMinutes = 10
        profile.workStationMinutes = 10
        // 8:20 train, leave at 8:07; arrives 9:00, at work 9:10.
        let train = TrainDeparture(tripID: "103", trainNumber: "103", service: .local, scheduledDeparture: at(19, 8, 20), scheduledArrival: at(19, 9))
        let plan = try await CommutePlanner(transit: FixedTransitProvider(departures: [train]), traffic: nil, calendar: calendar)
            .plan(profile: profile, direction: .homeToWork, now: at(19, 6))
        let wet = try OpenMeteoWeather.parse(forecastJSON(), fetchedAt: at(19, 6)) // rain 8–9
        let dry = WeatherForecast(hours: [], fetchedAt: at(19, 6))

        let leaving = RainWarning.warnings(for: plan, origin: wet, destination: dry)
        XCTAssertEqual(leaving, [RainWarning(direction: .homeToWork, leg: .toStation, time: at(19, 8, 7), probability: 70)])

        // At work 9:00–9:10, after the rain.
        XCTAssertTrue(RainWarning.warnings(for: plan, origin: dry, destination: wet).isEmpty)
        XCTAssertTrue(RainWarning.warnings(for: plan, origin: nil, destination: nil).isEmpty)
    }

    func testSuggestsTheClosestDryTrain() async throws {
        var profile = CommuteProfile.default
        profile.homeStationMinutes = 10
        profile.workStationMinutes = 10
        let trains = [7, 8, 9].map { hour in
            TrainDeparture(tripID: "\(hour)", trainNumber: "\(hour)", service: .local, scheduledDeparture: at(19, hour, 20), scheduledArrival: at(19, hour + 1))
        }
        let plan = try await CommutePlanner(transit: FixedTransitProvider(departures: trains), traffic: nil, calendar: calendar)
            .plan(profile: profile, direction: .homeToWork, now: at(19, 6))
        XCTAssertEqual(plan.train?.train.trainNumber, "8")
        func forecast(until end: Int, rainAt rainy: Int? = nil) -> WeatherForecast {
            WeatherForecast(hours: (5..<end).map { WeatherForecast.Hour(start: at(19, $0), probability: $0 == rainy ? 80 : 0, millimeters: 0) }, fetchedAt: at(19, 5))
        }
        // Rain at home 8–9: leaving at 7:07 or 9:07 is dry; the earlier one is listed first.
        let forecasts = CommuteForecasts(home: forecast(until: 12, rainAt: 8), work: forecast(until: 12))
        XCTAssertEqual(forecasts.dryTrain(for: plan, preferred: profile.preferredServices, now: at(19, 6))?.trainNumber, "7")
        // Too late for the 7:20: the later one.
        XCTAssertEqual(forecasts.dryTrain(for: plan, preferred: profile.preferredServices, now: at(19, 7, 30))?.trainNumber, "9")
        // A forecast that ends before 9:07 doesn't count as dry.
        let short = CommuteForecasts(home: forecast(until: 9, rainAt: 8), work: forecast(until: 12))
        XCTAssertNil(short.dryTrain(for: plan, preferred: profile.preferredServices, now: at(19, 7, 30)))
        // No rain on the planned train: nothing to suggest.
        XCTAssertNil(CommuteForecasts(home: forecast(until: 12), work: forecast(until: 12)).dryTrain(for: plan, preferred: profile.preferredServices, now: at(19, 6)))
    }

    func testNextHoursStartOnTheHour() {
        let forecast = WeatherForecast(hours: (5..<12).map { WeatherForecast.Hour(start: at(19, $0), probability: 0, millimeters: 0) }, fetchedAt: at(19, 5))

        let moments = forecast.nextHours(after: at(19, 8, 46))
        XCTAssertEqual(moments.map(\.time), [at(19, 9), at(19, 10), at(19, 11), at(19, 12)])
        XCTAssertEqual(moments.map { $0.hour != nil }, [true, true, true, false], "past the forecast's end")
        XCTAssertEqual(Set(moments.map(\.id)).count, 4)
        XCTAssertTrue(forecast.nextHours(after: at(19, 13)).isEmpty)
    }

    func testCachesForecastsAndKeepsThemThroughFailures() async {
        nonisolated(unsafe) var requests = 0
        nonisolated(unsafe) var clock = at(19, 6)
        let body = forecastJSON()
        StubURLProtocol.handler = { request in
            requests += 1
            XCTAssertEqual(request.url?.host, "api.open-meteo.com")
            return requests == 1 ? (200, body) : (500, Data())
        }
        let weather = OpenMeteoWeather(session: session(), now: { clock })
        let home = Coordinate(latitude: 37.7880, longitude: -122.4075)

        let first = await weather.forecast(at: home)
        XCTAssertEqual(first?.hours.count, 3)
        clock = at(19, 6, 20)
        _ = await weather.forecast(at: home)
        XCTAssertEqual(requests, 1, "cached for 30 min")

        clock = at(19, 6, 40)
        let failed = await weather.forecast(at: home)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(failed, first, "the last good forecast stays")
    }
}
