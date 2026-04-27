# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

**Tracker Voice** is a cross-platform speed monitoring app (PWA + native Android) that announces your current speed and warns you when exceeding the speed limit. It runs alongside map apps (Google Maps, Waze) without needing to replace them.

- **PWA (all platforms):** Runs in the browser, but iOS/Android can't run in background
- **Android native APK:** Full background tracking via foreground service + floating overlay pill while using Maps
- **iOS:** PWA only (native iOS app scaffold ready, awaiting Apple Developer enrollment)

## Architecture

### Multi-Platform, Multi-Isolate Design

The app spans **three execution contexts:**

1. **Web/PWA UI Isolate** (`lib/main.dart`)
   - Material UI: speed display, settings, install instructions
   - Uses `flutter_tts` for voice alerts (browser Web Speech API)
   - Foreground-only tracking on web (uses `WakelockPlus` to prevent screen sleep)
   - Session summaries: trip duration, overspeed events, peak speed
   - Real-time limit change announcements ("Speed limit on Route 29 is 50 mph")

2. **Android Background Service Isolate** (`lib/background_service.dart`)
   - Dart isolate + native Android foreground service (via `flutter_background_service`)
   - Persists across app closure, survives screen off, auto-resumes on boot
   - Floating overlay pill (via `flutter_overlay_window`) displays speed/status on top of Maps
   - GPS never blocks on TTS — all `speak()` calls are fire-and-forget
   - ActivityRecognition-gated: GPS only runs when device detects IN_VEHICLE/ON_BICYCLE
   - 3-minute idle hysteresis before disarm (survives tunnels, brief stops)

3. **Web Overlay Isolate** (`lib/overlay_entry.dart`)
   - Renders the floating speed pill on Android when overlay is active
   - Listens to `FlutterOverlayWindow.overlayListener` for speed updates from service

### Speed Limit Detection: OSM + Map-Matching + Fallbacks

**SpeedLimitService** (`lib/speed_limit_service.dart`):
- Query 1: Overpass API → explicit OSM `maxspeed` tags (e.g., residential street with "50 km/h" tag)
- Fallback: Query 2: Overpass API → road type (highway, motorway, residential, etc.)
- Fallback limits applied: motorway=120 km/h, trunk=100, primary=90, residential=50, etc.
- Result wrapped in `SpeedLimitResult(limitKmh, roadName, highwayType, isDefault)`

**MapMatcher** (`lib/map_matcher.dart`):
- Hysteresis engine: stick with current road if within 50m, only switch if >50m away
- Prevents jittering at junctions (road flickering between parallel streets)
- Road caching: in-memory cache keyed by 0.01° grid (~1 km) to reduce Overpass queries
- Cache cleared on tracking stop so each trip starts fresh

**Integration:**
- Both UI isolate (`_fetchAutoLimit`) and service isolate (`fetchAutoLimit`) call `limitService.snapToRoad(lat, lon)`
- `snapToRoad()` applies map-matching hysteresis + returns `RoadSegment`
- Real-time announcements trigger only on road changes (detected via `lastKnownLimitKmh` + `lastKnownRoadName`)

### Shared Preferences Bridge

SharedPreferences keys are **read by both isolates** (UI + service):
- Sync happens when service starts (reads prefs written by UI)
- When UI changes settings, `_pushSettingsToService()` invokes `updateSettings` event on the service
- Service updates its in-memory copies of `unitIdx`, `limitKmh`, `autoMode`, `driveDetect`, etc.
- All keys named with lowercase prefix: `_prefUnit`, `_prefLimitKmh`, `_prefAuto`, `_prefBgMode`, `_prefDriveDetect`, etc.

### Voice Handling: Non-Blocking, Fire-and-Forget

**Critical pattern:** TTS calls do NOT block the GPS stream.

```dart
// ❌ WRONG (blocks GPS callback)
await _tts.speak("Speed limit is 50 mph");

// ✅ RIGHT (fire-and-forget)
_tts.speak(text).catchError((_) {});
```

Reason: GPS ticks arrive ~1 Hz; if each tick blocks on TTS (1-2 sec), stream lags catastrophically. Instead:
- Call `speak()` without await
- Catch errors silently (don't crash the stream)
- TTS happens asynchronously; GPS keeps flowing

Both `main.dart` (`_speak()`) and `background_service.dart` (`onGpsTick`) follow this pattern.

### Session Summary Tracking

State variables track per-trip metrics:
- `_sessionStart`: trip start time
- `_overspeedEventCount`: distinct times you entered over-limit
- `_maxSpeedSession`: peak speed (user unit)
- `_maxOverspeedAmount`: peak amount above limit
- `_totalOverLimitTime`: sum of all over-limit intervals
- `_overspeedRoads`: set of road names where you were over-limit (from OSM)
- `_overLimitSince`: timestamp of current over-limit streak (to measure duration)

When you tap Stop, `_SessionSummaryDialog` shows these metrics. Counters reset on every Start.

### Permissions & Background Execution

**Android manifest** includes:
- `ACCESS_FINE_LOCATION`, `ACCESS_BACKGROUND_LOCATION`: GPS
- `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_LOCATION`: background service declaration
- `POST_NOTIFICATIONS`: foreground notification
- `SYSTEM_ALERT_WINDOW`: overlay pill
- `RECEIVE_BOOT_COMPLETED`: auto-resume after reboot
- `ACTIVITY_RECOGNITION`, `com.google.android.gms.permission.ACTIVITY_RECOGNITION`: drive detection

**iOS Info.plist** includes:
- `NSLocationWhenInUseUsageDescription`, `NSLocationAlwaysAndWhenInUseUsageDescription`: location dialogs
- `UIBackgroundModes`: `location`, `audio` (background GPS + TTS, for future native iOS build)

**On-screen prompts:**
- iOS users: numbered steps to add PWA to home screen (via Safari Share → Add to Home Screen)
- iOS users: warning that iOS suspends web apps when backgrounded (no real background tracking)
- Android users: green button to download APK from GitHub releases rolling `latest`
- Android users: fallback option to add PWA to home screen (Chrome 3-dot menu)

### CI/CD

**GitHub Actions workflows** (in `.github/workflows/`):

1. **android.yml**: Every push to main → `flutter build apk --release` → uploads APK as artifact
   - Also publishes rolling `latest` release (prerelease tag) and versioned releases (on v* tags)
   - Tester link: `https://github.com/Olamidedurodola/tracker-voice/releases/download/latest/app-release.apk`

2. **ios.yml**: Manual dispatch or push to main → `flutter build ios --release --no-codesign`
   - Currently unsigned (compile canary; full signing requires Apple Developer secrets)

3. **deploy.yml**: Push to main → `flutter build web --release` → GitHub Pages (now dormant, Vercel active)
   - Requires one-time repo Pages enablement in Settings → Pages → Source: GitHub Actions

**Vercel integration**: Repo auto-deploys to `https://tracker-voice.vercel.app` on push to main

**Signing & Release:**
- Android APK: self-signed debug key (built in CI, no special secrets needed)
- iOS: placeholder signing; real signing requires provisioning profile + certificate (secrets not yet added)

## Dart & Flutter Conventions

- **Platform detection:** Use `kIsWeb`, `Platform.isAndroid`, `Platform.isIOS`, `defaultTargetPlatform`
- **Isolate entry points:** Mark with `@pragma('vm:entry-point')` and initialize `DartPluginRegistrant`
- **Fire-and-forget async:** `.then((_) {}).catchError((_) {})` instead of `await`
- **Null coalescing:** Prefer `??` over ternary for sensible defaults
- **String interpolation:** Avoid unnecessary braces: `'text $var'` not `'text ${var}'`
- **Linting:** Run `flutter analyze` before commit; all checks must pass

## Build & Run Commands

### Development

```bash
# Install dependencies
flutter pub get

# Run web (Chrome)
flutter run -d chrome

# Run Android (physical device or emulator)
flutter run

# Lint analysis
flutter analyze

# Format code
dart format lib/
```

### Build

```bash
# Web (for Vercel/GitHub Pages)
flutter build web --release

# Android APK (release, debug key)
flutter build apk --release

# iOS (unsigned, compile check only)
flutter build ios --release --no-codesign
```

### Testing

Widget tests in `test/widget_test.dart`:
```bash
flutter test
flutter test --verbose test/widget_test.dart
```

(Currently minimal; focus has been on integration testing via real device)

## Key Files & Responsibilities

| File | Purpose |
|------|---------|
| `lib/main.dart` | UI isolate: speed display, settings, PWA install prompts, foreground tracking |
| `lib/background_service.dart` | Android service isolate: GPS loop, TTS, activity-gated tracking, session summaries |
| `lib/speed_limit_service.dart` | OSM queries (explicit maxspeed + fallback by road type) + `snapToRoad()` with map-matching |
| `lib/map_matcher.dart` | Hysteresis logic: stick with road if within 50m, cache by 0.01° grid |
| `lib/overlay_entry.dart` | Floating pill widget (Android overlay) |
| `lib/disclaimer_dialog.dart` | First-run disclaimer (non-dismissible until accepted) |
| `lib/contact_dialog.dart` | "Developed by Jakpar" contact sheet |
| `android/app/src/main/AndroidManifest.xml` | Permissions, foreground service config, boot receiver |
| `ios/Runner/Info.plist` | Location descriptions, background modes |
| `.github/workflows/android.yml` | APK build + rolling `latest` release |
| `.github/workflows/ios.yml` | iOS compile canary (unsigned) |
| `pubspec.yaml` | Dependencies (see "Key Dependencies" below) |

## Key Dependencies

| Package | Purpose | Notes |
|---------|---------|-------|
| `geolocator` | GPS stream, accuracy, distance calculations | `LocationAccuracy.bestForNavigation` on foreground; `LocationAccuracy.best` in service |
| `flutter_tts` | Text-to-speech | Fire-and-forget pattern; browsers use Web Speech API |
| `shared_preferences` | Persistent key-value storage | Shared between UI + service isolates |
| `wakelock_plus` | Screen always-on during tracking | Call `enable()` on start, `disable()` on stop |
| `flutter_background_service` | Android foreground service | Provides isolate entry point, notification, lifecycle |
| `flutter_overlay_window` | Floating pill on Android | Uses SYSTEM_ALERT_WINDOW permission |
| `flutter_activity_recognition` | Google ActivityRecognition API | Detects IN_VEHICLE/ON_BICYCLE with hysteresis |
| `permission_handler` | Android permission requests | Used for POST_NOTIFICATIONS |
| `url_launcher` | Opens links (GitHub APK, Buy Me Coffee, etc.) | Used in settings footer |
| `http` | HTTP client for Overpass API | Pure Dart, isolate-safe |

## Known Issues & Solutions

### 1. TTS Voice Silence or Lag

**Symptom:** No voice alerts, or GPS speed lags on APK.

**Root cause:** `await tts.speak()` in GPS callback blocks the stream.

**Solution:** Never await TTS in position/activity callbacks. Use fire-and-forget:
```dart
tts.speak(text).catchError((_) {});  // ✅
await tts.speak(text);               // ❌
```

### 2. No Speed Limit Alerts on Highways

**Symptom:** User is on an interstate but no voice alert.

**Root cause:** OSM doesn't have explicit `maxspeed` tags on all highways (especially US interstates).

**Solution:** Fallback speed limits by road type. `SpeedLimitService._fallbackLimitForRoadType()` maps highway type → default limit (motorway=120 km/h, etc.). If OSM has no maxspeed, query for road type + apply fallback.

### 3. Speed Limit Flickers Between Nearby Roads at Junctions

**Symptom:** At a junction, app announces "Speed limit 50" then "Speed limit 60" then "Speed limit 50" again.

**Root cause:** GPS jitter near junctions; raw nearest-road query picks a different street each tick.

**Solution:** Map-matching hysteresis. `MapMatcher.snapToRoad()` sticks with the current road if within 50m; only switches if >50m away. Announced only on road change (detected via `lastKnownLimitKmh` + `lastKnownRoadName`).

### 4. Overpass API Rate Limits / Slowness

**Symptom:** Auto-detect pauses or goes offline.

**Root cause:** Overpass queries are throttled (5-60s interval), but frequent GPS ticks might trigger too many queries.

**Solution:** Road caching. Cache keyed by 0.01° grid (~1 km). If you haven't moved >1 km, use cached road. Cache cleared on tracking stop.

### 5. Android Foreground Service Notification Doesn't Update

**Symptom:** Notification shows stale speed/status.

**Root cause:** Forgot to call `service.setForegroundNotificationInfo()`.

**Solution:** Every time speed/status changes, call `setNotif(title, content)`. It handles the Android check internally.

### 6. iOS PWA Pauses When You Switch to Maps

**Symptom:** User switches to Google Maps; speed tracking stops until they return to Tracker Voice.

**Root cause:** iOS suspends web apps within ~30s of backgrounding. No service worker, no background GPS for PWA.

**Solution:** This is an Apple platform limitation, not a bug. Document it clearly in the iOS notice card. Users who need background tracking on iPhone must wait for the native iOS app.

### 7. Build Fails: "LocationAccuracy.balanced Doesn't Exist"

**Symptom:** Compile error in GPS stream setup.

**Root cause:** Dart version or geolocator version changed; enum value removed.

**Solution:** Use `LocationAccuracy.bestForNavigation` (foreground) or `LocationAccuracy.best` (background). Never use deprecated enum values.

### 8. GitHub Actions Node.js 20 Deprecation Warning

**Symptom:** Workflow logs show "Node.js 20 is deprecated" and "will be forced to run with Node.js 24 by default starting June 2nd, 2026."

**Root cause:** GitHub retiring Node 20 runtime.

**Solution:** Set `FORCE_JAVASCRIPT_ACTIONS_TO_NODE24: true` env var in all workflows. Already done in all three (android.yml, ios.yml, deploy.yml).

## Important Patterns to Follow

### Speed Limit Flow (UI Isolate Example)

```dart
// In _onPosition GPS callback:

// 1. Check if we should query OSM (distance + time thresholds)
if (_autoMode && _shouldQueryAuto(pos)) {
  _fetchAutoLimit(pos);  // fire-and-forget
}

// 2. Snap to best road (map-matching) — called from _fetchAutoLimit
final snappedRoad = await _limitService.snapToRoad(lat, lon);

// 3. Check for limit change (announce if different from last)
_checkAndAnnounceSpeedLimitChange(snappedRoad.speedLimitKmh, snappedRoad.roadName, snappedRoad.isDefault);

// 4. Check if overspeeding (voice warning + summary tracking)
if (overspeeding) {
  _speak(_firstOverspeedLine(diff, limitDisp));  // fire-and-forget
  _overspeedEventCount++;  // session summary
}

// 5. Session: track over-limit time
if (_overLimitSince == null) _overLimitSince = now;
```

### Session Summary Reset

On Start, clear all session counters:
```dart
_sessionStart = DateTime.now();
_overspeedEventCount = 0;
_maxSpeedSession = 0;
_maxOverspeedAmount = 0;
_totalOverLimitTime = Duration.zero;
_overLimitSince = null;
_overspeedRoads.clear();
_lastKnownLimitKmh = null;
_lastKnownRoadName = null;
```

On Stop, show summary dialog (if session ≥10s) then clear cache:
```dart
if (_overLimitSince != null) {
  _totalOverLimitTime += DateTime.now().difference(_overLimitSince!);
  _overLimitSince = null;
}
_limitService.clearCache();
```

### Platform-Specific UI

Use helpers to show content only on specific platforms:
```dart
// iOS only
if (_isIOS && !_iosNoticeDismissed) ...[
  _IosNoticeCard(onDismiss: _dismissIosNotice),
],

// Android web only
if (_isAndroidWeb && !_apkBannerDismissed) ...[
  _ApkDownloadBanner(onDownload: ..., onDismiss: ...),
],

// Android native only (not web)
if (_canRunBackground) ...[
  _BackgroundModeToggle(...),
],
```

## Critical Gotchas

1. **Isolate Boundaries:** Service isolate can't access UI context, global variables, or widget state. All communication happens via `service.invoke()` and `service.on().listen()`.

2. **Shared Preferences Sync:** UI and service both read prefs, but writes from service don't update the in-memory copy in UI. If service changes a pref, UI won't see it unless it re-reads. This is OK because settings flow UI → service, not the reverse.

3. **TTS on Web:** `flutter_tts` uses browser Web Speech API, which requires user gesture to unlock audio. Call `_tts.speak(' ')` inside the Start button tap to unlock, then all subsequent TTS works.

4. **Activity Recognition Failures:** On devices without Google Play Services, `flutter_activity_recognition` fails. Fallback is to always-arm GPS (code already handles this).

5. **GPS Accuracy Filtering:** `geolocator` doesn't filter by accuracy automatically. Speed changes are noisy; always apply a rolling average (3-reading window) to smooth spikes.

6. **Map-Matching Cache Keys:** Rounded to 0.01° to batch nearby queries. If you're moving slowly in a 1 km² area, same cache entry reused. Don't cache on exact lat/lon.

7. **Overlay Window Drag:** `flutter_overlay_window` doesn't support gesture detection directly. Position is polled every 20s via `getOverlayPosition()`, not reactive.

8. **Fallback Limits:** When OSM has no explicit maxspeed, the fallback is a guess. Mark it with `isDefault: true` so UI can add a note ("Based on road type"). Don't treat fallback limits as authoritative.

## Testing & Validation

### Manual Testing Checklist

- [ ] Start app, grant permissions (location, notifications, overlay on Android, activity recognition on Android)
- [ ] Set a speed limit, tap Start
- [ ] Walk/drive slowly, then overspeed; verify voice announces correctly
- [ ] Switch to Maps, verify overlay is visible (Android) and speed updates
- [ ] Change roads; verify real-time limit announcement
- [ ] Stop; verify session summary dialog shows correct metrics
- [ ] Enable background mode (Android); minimize app and drive; verify background overlay updates
- [ ] Drive without cell signal; fallback speed limits should apply (no OSM query)
- [ ] Restart phone; service should auto-resume if background mode is on

### CI/CD Validation

- `flutter analyze` must pass (no lint errors)
- APK built successfully in GitHub Actions
- Vercel deploy logs show successful web build
- Artifact downloads without corruption

## Future Improvements (Acknowledged, Not Prioritized)

- iOS native app: awaiting Apple Developer enrollment + signing secrets
- Real-time OSM boundary snapping (true map-matching via geometry intersection)
- Offline speed limit cache (pre-download roads around user's home)
- Bluetooth HUD integration (show speed on car's head-up display)
- Custom voice profiles (different voice actors, languages)
- Speed history / trip replay
- Integration with car's native speedometer via OBD-II or CarPlay

---

**Last updated:** April 2026  
**Repository:** https://github.com/Olamidedurodola/tracker-voice  
**Live PWA:** https://tracker-voice.vercel.app
