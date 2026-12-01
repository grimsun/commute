<div align="center">

# 🚆 Commute

**Know exactly when to leave for the train.**

A Caltrain commute planner for people who bike (or walk) to the station.
It picks your train, counts down to when you need to be out the door, and
rolls you onto the next train when you miss one.

<img src="docs/screenshots/on-track.png" width="32%" alt="You're on track: leave in 37 minutes for Express 506">
<img src="docs/screenshots/leave-now.png" width="32%" alt="Leave now: too late in 3 minutes">
<img src="docs/screenshots/next-train.png" width="32%" alt="Too late for the 7:20, rolled to Local 110, with its stops and the upcoming trains">

</div>

---

## The idea

You don't care when the train departs. You care when you have to **leave the house**.

Commute works backwards from the train, using how long *you* take to get to the platform:

```
  7:50 ─────────── 8:10 ──────── 8:13 ─────────────── 8:15
  GET READY        LEAVE         TOO LATE              🚆 Limited 406 departs
  │◄── 20 min prep ─►│◄─ 3 min ─►│◄─ 2 min ride + platform ─►│
                       buffer
```

- **Target leave time.** Tell it when you'd like to leave home in the morning and work in the evening.
  It follows the first train you'd catch leaving then.
- **Get ready → Leave now → Too late.** The countdown moves through each stage as the minutes tick by.
- **Missed it? No drama.** Past "too late", it moves to the next train you can still catch and tells you when to leave for that one.
- **Alerts.** "Get ready" and "Leave now" notifications, even with the app closed. Before your trip the app checks Caltrain's live delays in the background and moves them. Settings warns if notifications are off and can send a test alert. Tap **On my way** on an alert and the Lock Screen countdown switches to your train. With location access, the app notices you've left and the rest of the trip stays quiet; on the way it shows when your train leaves, on board when it arrives, and a heads-up comes just before your stop.
- **Lock Screen countdown.** A Live Activity counts down to leaving, to the train, then to arrival, in the Dynamic Island too.
- **Your call.** Long-press a train in the list to pin it instead, or to say you're on it; tap it to see its stops. When an express would get you there sooner without leaving earlier, the card says so.
- **Commute or schedule.** On commute days around your target times the app plans your trip; on weekends, holidays and in between it opens as a plain timetable between any two stations. One tap switches. Until you add your home and work addresses, it's a timetable only.
- **Delays and cancellations.** Predicted times replace the timetable; a cancelled target train hands over to the next one. The card says which schedule runs today: weekday, weekend or holiday.

## Features

|  |  |
|---|---|
| 🚲 **Bike or walk** | Your door-to-platform minutes for each end, with an Apple Maps estimate to start from. Shows when you'll actually reach the door. |
| 📅 **Real timetable** | Downloads Caltrain's published schedule on first launch and keeps it on the phone. Refresh any time in Settings. |
| 🚄 **Train types** | Local, Limited, Express, South County. Turn off the ones you'd never take, and they disappear from planning. |
| 🗺️ **Map** | Your ride drawn along the real Caltrain track, the rest of the train's route faintly beyond it, and your train gliding along, shifted by live delays. |
| 🔁 **Both directions** | Follows the morning trip until four hours after your target, then the evening one; tap the arrow on the card to switch by hand. |
| 🚗 **Car check** | Driving time against free-flow traffic, for days when the train isn't the answer. Tap for directions in Apple Maps, or hold for Google Maps. |
| 🌦️ **Weather** | In Commute, four icons at the top show the weather when you leave home, get to work, leave work and get home; in Schedule, the next four hours at your station. Tap for temperatures, long press to open the Weather app. |
| 🌧️ **Rain warnings** | When rain is likely while you're getting to or from a station, at home or at work, the card says so, including for the trip back later that day, and the get ready alert reminds you to bring a jacket. If a train a little earlier or later keeps you dry, the card suggests it, and a tap pins it. Forecast from Open-Meteo. |
| 🌙 **Dark mode** | Follows the system, or stays light or dark (Settings → Appearance). |
| ⚙️ **All 31 stations** | Pick an address and the nearest station is selected; override it if you ride to a faster stop. |

<div align="center">
<img src="docs/screenshots/evening.png" width="32%" alt="Evening commute: on the train home, next stop and arrival">
<img src="docs/screenshots/schedule.png" width="32%" alt="Schedule mode on a Saturday: next trains from Palo Alto to San Francisco">
<img src="docs/screenshots/settings.png" width="32%" alt="Settings: train data, places, stations, travel times">
</div>

## How it fits together

```mermaid
flowchart LR
    subgraph phone["📱 iPhone"]
        app["Commute app<br/>SwiftUI"]
        maps["Apple Maps<br/>bike · walk · car"]
    end
    subgraph backend["☁️ Server (planned)"]
        server["Commute server<br/>Python"]
    end
    gtfs["Caltrain timetable<br/>GTFS"] --> server
    rt["511.org<br/>realtime delays"] --> server
    server -- "trains + plan<br/>(JSON API)" --> app
    server -- "get ready / leave now<br/>push via ntfy" --> phone
    maps --> app
    weather["Open-Meteo<br/>rain forecast"] --> app
```

The app is built for two data sources:

- **Standalone** (default): Caltrain's timetable on the phone, live delays and cancellations from Caltrain's public feed (fetched only around a trip, at most every few minutes), alerts scheduled by the app and re-planned in the background with live delays. Nothing to host.
- **Server** (planned): your Commute server for live delays and push notifications that follow them,
  falling back to the timetable when it can't be reached. The code is in place; Settings offers only standalone for now.
Everything runs on free APIs; no billing account anywhere.

## Tech stack

- **iPhone:** Swift 6 · SwiftUI · Observation · MapKit · ActivityKit and WidgetKit (Live Activity) · UserNotifications · BackgroundTasks · Core Location · iOS 26.2
- **Data:** Caltrain GTFS timetable and live feed · Open-Meteo forecasts · Apple Maps travel times, all free with no API keys
- **Server** *(planned)*: Python · 511.org GTFS-realtime · ntfy pushes

## Project layout

```
client/        The iPhone app: an Xcode project and the Commute Swift package
server/        The optional server: its planned API (not built yet)
docs/          The pictures in this README
```

Inside `client/`:

```
Sources/CommuteCore/   Foundation only, tested on macOS: models, the planner, timetable parsing,
                       weather and storage
Sources/CommuteKit/    SwiftUI and Apple frameworks: the map, the bottom sheet, settings,
                       notifications, location and the Live Activity
Tests/                 CommuteCore tests, with a miniature GTFS feed as a fixture
CommuteApp/            The Xcode app target and its widget extension (Lock Screen and
                       Dynamic Island)
```

[`client/README.md`](client/README.md) covers the architecture, the planning rules, every card
state and the debug launch arguments behind the screenshots.

## Build and run

Requires Xcode 26 or later. Open `client/CommuteApp/CommuteApp.xcodeproj` and run the CommuteApp
scheme, or from the shell:

```sh
cd client
swift test                                            # planner, timetable and weather tests, no simulator needed
xcodebuild -project CommuteApp/CommuteApp.xcodeproj -scheme CommuteApp \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build   # build for a simulator
```

The first launch downloads Caltrain's timetable. Add your home and work addresses in Settings to
turn on Commute mode and alerts.

## License

[MIT](LICENSE)

---

<sub>Not affiliated with Caltrain. Timetable data from Caltrain's public GTFS feed.</sub>
