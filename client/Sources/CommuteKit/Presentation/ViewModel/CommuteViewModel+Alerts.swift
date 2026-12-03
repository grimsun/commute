import Foundation

/// Leave alerts: permission, the test alert and scheduling.
extension CommuteViewModel {
    public func updateAlertAuthorization() async {
        alertAuthorization = await services.alerts.authorization()
    }

    /// Settings' test button: the current commute's leave now alert, a few seconds from now.
    public func sendTestAlert() async {
        await requestAlertAuthorization()
        await services.alerts.showSoon(LeaveAlertPlanner.testAlert(plan: commutePlans[direction], now: now()))
    }

    /// Shows the system prompt the first time alerts are turned on; afterwards it only reads the
    /// current answer, which the rider changes in the Settings app.
    public func requestAlertAuthorization() async {
        if await services.alerts.authorization() == .notDetermined {
            _ = await services.alerts.requestAuthorization()
        }
        alertAuthorization = await services.alerts.authorization()
    }

    /// The week's leave alerts, and on board a heads-up before the rider's stop; replaces what was scheduled.
    func rescheduleAlerts() async {
        let scheduler = services.alerts
        guard scheduler.schedulesOnDevice else { return }
        guard profile.leaveAlertsEnabled, profile.hasAddresses else {
            await scheduler.replaceAlerts(with: [])
            return
        }
        let date = now()
        let leaving = await LeaveAlertPlanner(transit: services.transit)
            .alerts(profile: profile, now: date, skipping: trips.departed, picks: picks, forecasts: profile.weatherEnabled ? forecasts : nil)
        // On board: a heads-up just before the rider's stop.
        let arriving = LeaveAlertPlanner.arrivingAlerts(trips: trips, plans: commutePlans, preferred: profile.preferredServices, now: date)
        await scheduler.replaceAlerts(with: leaving + arriving)
        nextBackgroundRefresh = LeaveAlertPlanner.nextRefresh(after: leaving, now: date)
    }
}
