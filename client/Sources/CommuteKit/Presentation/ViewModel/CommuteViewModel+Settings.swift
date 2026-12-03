import Foundation

/// Profile changes from Settings, the timetable download and travel time estimates.
extension CommuteViewModel {
    public func updateProfile(_ newProfile: CommuteProfile) async {
        guard newProfile != profile else { return }
        let previous = profile
        profile = newProfile
        // Places or the traffic threshold may have changed.
        carEstimates = [:]
        // A moved home or work keeps no forecast for the old address meanwhile.
        if newProfile.home.coordinate != previous.home.coordinate || newProfile.work.coordinate != previous.work.coordinate {
            forecasts = CommuteForecasts()
        }

        if newProfile.dataSource != previous.dataSource {
            // Clear alerts the old implementation scheduled before switching.
            await services.alerts.replaceAlerts(with: [])
            services = factory.services(for: newProfile.dataSource)
        }
        if newProfile.usesLocation, !previous.usesLocation {
            await watchLocation()
        }
        // Alerts stay on even if iOS blocks them: they're scheduled anyway and start showing once
        // notifications are allowed; Settings says so meanwhile.
        if newProfile.leaveAlertsEnabled, !previous.leaveAlertsEnabled, services.alerts.schedulesOnDevice {
            await requestAlertAuthorization()
        }

        await profileStore.saveProfile(profile)
        await refresh()
        await rescheduleAlerts()
    }

    public func refreshTimetable() async {
        isUpdatingTimetable = true
        timetableError = nil
        defer { isUpdatingTimetable = false }
        do {
            timetableInfo = try await timetable.refresh()
        } catch {
            timetableError = "Couldn’t download the Caltrain timetable. Check your connection and try again."
            return
        }
        await refresh()
        await rescheduleAlerts()
    }

    /// Door-to-platform minutes suggested by routing, rounded up.
    public func estimateMinutes(from place: Place, stationID: String, mode: AccessMode, bikeSpeedKph: Double) async -> Int? {
        guard let from = place.coordinate, let station = StationCatalog.station(id: stationID) else { return nil }
        let seconds: TimeInterval
        do {
            seconds = try await access.travelTime(from: from, to: station.coordinate, mode: mode, bikeSpeedKph: bikeSpeedKph)
        } catch {
            guard let fallback = try? await StraightLineAccessProvider().travelTime(from: from, to: station.coordinate, mode: mode, bikeSpeedKph: bikeSpeedKph) else { return nil }
            seconds = fallback
        }
        // Plus a couple of minutes to lock up or reach the platform.
        return Int((seconds / 60).rounded(.up)) + 2
    }
}
