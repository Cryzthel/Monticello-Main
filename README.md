# Monticello Villas — Resident Mobile App

Flutter frontend for the **Monticello Villas Cross-Platform Incident and Announcement Management System**. Built around a glassmorphic design language that communicates security, trust, and clarity.

## Design System

- **Palette:** deep navy primary, amber accent, teal/cyan status colors.
- **Typography:** Inter (via `google_fonts`) for a clean, modern feel.
- **Surfaces:** every card is a `GlassContainer` using `BackdropFilter` blur over a subtle gradient with a 1.2px white border.
- **Backgrounds:** `GradientScaffold` pairs a tri-stop navy gradient with soft ambient "orbs" behind the glass to add depth.
- **Components:** `PrimaryButton`, `GhostButton`, `SectionHeader`, `StatusChip`, `QuickActionTile`, `GlassTextField` — all tuned to the same aesthetic.

## Folder Structure

```
lib/
├── main.dart               # Routing + app entry
├── theme/
│   └── app_theme.dart      # Colors, spacing, radii, ThemeData
├── widgets/
│   ├── glass_container.dart
│   ├── gradient_scaffold.dart
│   └── shared_widgets.dart
├── models/
│   └── incident.dart       # Incident / Announcement models + mock data
└── screens/
    ├── splash_screen.dart
    ├── login_screen.dart            # Firebase Auth entry
    ├── verify_property_screen.dart  # Verify-First (Phase/Block/Lot)
    ├── home_screen.dart             # Dashboard + tabbed nav
    ├── report_incident_screen.dart  # Report with WPDA priority + watermark
    ├── announcements_screen.dart
    ├── panic_button_screen.dart     # Offline-capable emergency signal
    ├── map_screen.dart              # Leaflet-style subdivision map
    └── incidents_screen.dart        # Incident status tracker
```

## Running

```bash
flutter pub get
flutter run --dart-define-from-file=dart_defines.json
```

**The flag is not optional.** The Mapbox token is a build-time value —
`map_constants.dart` reads it with `String.fromEnvironment`, which is baked in
at compile time. A plain `flutter run` compiles the token as the empty string,
`MapboxOptions.setAccessToken('')` then succeeds without throwing or logging,
and both maps come up showing "Mapbox token missing" instead of drawing. The
app is not broken when that happens; the build is missing one flag.

In VS Code, use the **resident app (debug)** configuration in
`.vscode/launch.json` instead — it passes the flag for you. Judge map
smoothness from the **profile** configuration, never from a debug build: the
Dart VM runs unoptimized in debug and panning judders in ways a release build
never does.

If you would rather not pass the flag at all, put the same token in
`assets/secrets/mapbox_token.txt` (also gitignored). The app reads it at
startup when the dart-define is absent, so a plain `flutter run` draws maps
too. The flag still wins when both are present, and release builds and CI
use it.

`dart_defines.json` is gitignored and holds the token. Copy
`dart_defines.example.json` and fill it in; never commit the real one.

## Feature Coverage

| Feature from thesis | Where |
|---|---|
| Firebase-authenticated sign-in | `login_screen.dart` |
| Verify-First Phase / Block / Lot registry | `verify_property_screen.dart` |
| Incident reporting with priority + forensic watermark | `report_incident_screen.dart` |
| Announcements with category filtering | `announcements_screen.dart` |
| Panic Button (offline / SMS fallback) | `panic_button_screen.dart` |
| Subdivision map with incident pins | `map_screen.dart` |
| Incident status tracking | `incidents_screen.dart` |
| Dashboard with WPDA-prioritised active incidents | `home_screen.dart` |
