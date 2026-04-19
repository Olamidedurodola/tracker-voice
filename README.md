# Tracker Voice

Voice-based speed tracker that announces your current speed and warns you when overspeeding. Runs alongside your map app of choice (Google Maps, Waze, etc.).

**Live demo (PWA):** https://olamidedurodola.github.io/tracker-voice/

## Features

- Live GPS speed readout (km/h or mph, toggleable)
- Voice announces speed whenever it changes by 5+ units
- User-set speed limit — while overspeeding, app repeats "Slow down, [speed]" every 10 seconds
- Keeps your screen awake while tracking
- Persists your last unit + limit
- Installable as a PWA (Android / desktop)
- Android native app coming next (iOS later — requires Mac to ship)

## Run locally

```
flutter pub get
flutter run -d chrome
```

## Build web

```
flutter build web --release
```

## Known web limits

Browsers don't allow background GPS when the tab is closed or the screen is off, and a web page can't overlay another app. For background tracking and overlay, use the Android build.
