import Foundation
import SwiftUI

/// Trips under way: by hand, from a notification or noticed with location; the Lock Screen countdown follows them.
extension CommuteViewModel {
    /// The Lock Screen countdown follows the current trip, not a direction flipped by hand.
    func syncLiveActivity() async {
        guard let liveActivity else { return }
        let date = now()
        var trip: LiveTrip?
        if profile.liveActivityEnabled, profile.hasAddresses {
            let active = activeCommute(at: date).direction
            let taken = plans[.commute(active)].flatMap { takenTrain(direction: active, plan: $0) }
            // Away and not travelling: a "leave in" countdown would be wrong, so none.
            let elsewhere = isAwayFromStart && active == direction && taken == nil
            if let plan = plans[.commute(active)], !elsewhere {
                trip = LiveTrip.current(plan: plan, departedTrain: taken, now: date)
            }
        }
        await liveActivity.sync(trip)
    }

    /// Starts location (asking once) and checks for departure on every new fix; only when the
    /// rider allows it in Settings.
    func watchLocation() async {
        guard let location, profile.usesLocation, !isWatchingLocation else { return }
        isWatchingLocation = true
        await location.start()
        let updates = await location.locationUpdates()
        Task { [weak self] in
            for await _ in updates {
                guard let self else { return }
                await self.detectDeparture(at: self.now())
            }
        }
    }

    /// With location access, notices the rider has left the starting place for the trip on
    /// screen and silences that trip's remaining alerts. Without it, nothing changes.
    func detectDeparture(at date: Date) async {
        guard profile.usesLocation, let plan = commutePlan,
              let origin = profile.origin(for: direction).coordinate,
              let fix = await location?.currentLocation() else {
            if isAwayFromStart {
                withAnimation(.smooth(duration: 0.3)) {
                    isAwayFromStart = false
                }
                await loadPaths()
            }
            return
        }
        let away = DepartureDetection.isAway(from: origin, fix: fix)
        if away != isAwayFromStart {
            withAnimation(.smooth(duration: 0.3)) {
                isAwayFromStart = away
            }
            await loadPaths()
        }
        // Only a commute day's trip counts as leaving for it; any other time it's just elsewhere.
        let weekday = Calendar.caltrain.component(.weekday, from: plan.targetLeave)
        guard !trips.isUnderWay(currentCommute), !trips.ended.contains(currentCommute),
              profile.commuteDays.contains(weekday) else { return }
        // Already at the trip's destination: nothing to leave for (e.g. home before the evening trip).
        if let destination = profile.destination(for: direction).coordinate,
           !DepartureDetection.isAway(from: destination, fix: fix) { return }

        // Well past the station: on a train if one is running where the rider is (app opened
        // mid-ride), else just somewhere else. Otherwise the rider is heading for the planned train.
        if DepartureDetection.isBeyondStation(origin: origin, station: plan.originStation.coordinate, fix: fix) {
            if let riding = await ridingTrain(in: plan, near: fix, now: date),
               DepartureDetection.hasLeft(origin: origin, fix: fix, targetLeave: plan.targetLeave, trainDeparture: riding.arrivalTime, now: date) {
                await markDeparted(on: riding)
            }
        } else if let train = plan.train?.train,
                  DepartureDetection.hasLeft(origin: origin, fix: fix, targetLeave: plan.targetLeave, trainDeparture: train.departureTime, now: date) {
            await markDeparted(on: train)
        }
    }

    /// Of the trains running right now, the closest one whose timetable position is near the
    /// rider; `nil` when none is, since being far from the start alone doesn't mean riding.
    func ridingTrain(in plan: CommutePlan, near fix: LocationFix, now date: Date) async -> TrainDeparture? {
        var best: (train: TrainDeparture, distance: Double)?
        for train in plan.runningTrains(preferred: profile.preferredServices, at: date) {
            guard let position = await timetable.path(for: train)?.position(at: date, delay: TimeInterval(train.delaySeconds)),
                  DepartureDetection.isOnTrain(at: position.coordinate, fix: fix) else { continue }
            let distance = position.coordinate.distance(to: fix.coordinate)
            if distance < best?.distance ?? .infinity {
                best = (train, distance)
            }
        }
        return best?.train
    }

    /// Marks the commute on screen as under way on `train`, by hand: "On my way" on the card,
    /// or "I'm taking this train" on a row. Works with or without location.
    public func takeTrain(_ train: TrainDeparture) async {
        guard mode == .commute, let plan = commutePlan,
              plan.upcoming.contains(where: { $0.id == train.id }),
              now() < plan.doorArrival(for: train) else { return }
        withAnimation(.smooth(duration: 0.35)) {
            trips.take(train.trainNumber, for: currentCommute)
        }
        await markDeparted(on: train)
    }

    /// "On my way" on a get ready or leave now alert: like the card's button, for the alert's
    /// trip and train. The tap may have launched the app, so this waits for it to load first.
    public func startTrip(_ key: CommuteKey, trainNumber: String) async {
        while !didFinishLaunch {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        await loadDepartures()
        let date = now()
        guard !trips.isUnderWay(key),
              let plan = plans[.commute(key.direction)], plan.key == key,
              let train = plan.train(number: trainNumber),
              date < plan.doorArrival(for: train) else { return }
        // Show that trip on the card, even outside the usual commute hours.
        let automaticMode = await automaticMode(at: date)
        modeOverride.set(.commute, automatic: automaticMode, context: automaticMode)
        let active = activeCommute(at: date)
        directionOverride.set(key.direction, automatic: active.direction, context: active)
        withAnimation(.smooth(duration: 0.35)) {
            mode = .commute
            direction = key.direction
            trips.take(trainNumber, for: key)
        }
        await markDeparted(on: train)
    }

    /// Not taking this trip after all (or location guessed wrong): back to the plan, with its
    /// alerts. Location won't mark it again.
    public func endTrip() async {
        let key = currentCommute
        guard trips.isUnderWay(key) else { return }
        withAnimation(.smooth(duration: 0.35)) {
            trips.end(key)
        }
        await departureLog.markEnded(key)
        await loadPaths()
        await syncLiveActivity()
        await rescheduleAlerts()
    }

    /// Silences the rest of this commute's alerts and remembers which train the rider is taking.
    func markDeparted(on train: TrainDeparture) async {
        let key = currentCommute
        trips.take(train.trainNumber, for: key)
        await departureLog.markDeparted(key, trainNumber: train.trainNumber)
        await loadPaths()
        await syncLiveActivity()
        await rescheduleAlerts()
    }

    /// The train the rider left for (or is on), when location showed they left. The view
    /// drops it once the door-arrival time passes, so the cutoff follows its own clock tick.
    public var departedTrain: TrainDeparture? {
        guard mode == .commute, let plan = commutePlan else { return nil }
        return takenTrain(direction: direction, plan: plan)
    }

    /// Away from the start but not on the commute: just the next train from the station,
    /// with no leave guidance (that assumes leaving from home or work).
    public var elsewhereTrain: TrainDeparture? {
        mode == .commute ? commuteElsewhereTrain : nil
    }

    var commuteElsewhereTrain: TrainDeparture? {
        guard isAwayFromStart, let plan = commutePlan, takenTrain(direction: direction, plan: plan) == nil else { return nil }
        let date = now()
        return plan.upcoming.first { plan.uses($0, preferred: profile.preferredServices) && $0.departureTime > date }
    }

    /// The train taken on a departed trip; one rule (`TripRecord`) for the card, map and alerts.
    func takenTrain(direction: Direction, plan: CommutePlan) -> TrainDeparture? {
        trips.takenTrain(for: plan.key, in: plan, preferred: profile.preferredServices, now: now())
    }

    #if DEBUG
    /// Applies `debugTripNumber`.
    func applyDebugTrip() async {
        guard let number = debugTripNumber else { return }
        let date = now()
        let key = CommuteWindow.key(for: CommuteWindow.activeDirection(profile: profile, now: date), profile: profile, now: date)
        if number == "none" {
            await departureLog.clear(key)
        } else if number == "ended" {
            await departureLog.markEnded(key)
        } else {
            await departureLog.markDeparted(key, trainNumber: number)
        }
    }
    #endif

    func loadDepartures() async {
        let today = DateKey.key(for: now())
        trips = TripRecord(
            departed: await departureLog.departed(since: today),
            trainNumbers: await departureLog.trainNumbers(since: today),
            ended: await departureLog.ended(since: today)
        )
    }
}
