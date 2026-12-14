# Installing the resident app on an iPhone from the Windows laptop

No Mac, no App Store, no $99 Apple Developer membership. The build happens on a
rented macOS machine (Codemagic); the signing and the install happen on this
laptop (Sideloadly).

The split matters, because it is the one thing the pasted walkthrough gets
wrong: **Codemagic's "Connect to Apple Developer Portal" / iOS code signing
section cannot be used with a free Apple ID.** It needs an App Store Connect
API key, and only a paid membership can create one. So Codemagic is told not to
sign at all ([`codemagic.yaml`](codemagic.yaml) passes `--no-codesign`), and
Sideloadly does the signing locally against the free Apple ID and the attached
iPhone. Everything else in that walkthrough holds.

## What this app's build needs that a plain Flutter app does not

| Thing | Why |
| --- | --- |
| `MAPBOX_DOWNLOADS_TOKEN` (secret `sk.`) | CocoaPods fetches the Mapbox iOS SDK from a private registry. No token, no `pod install`, no build. |
| `MAPBOX_ACCESS_TOKEN` (public `pk.`) | Compiled into the binary via `String.fromEnvironment`. Cannot be added later — a build without it installs fine and draws empty maps. |
| Nothing for Firebase | `ios/Runner/GoogleService-Info.plist` and `lib/core/firebase/firebase_options.dart` are both committed and both say `com.example.monticelloVillasApp`. |

**Do not change the bundle ID.** It reads oddly (`com.example.…`), but it is
the ID the iOS app is registered under in the Firebase project and it is
hard-coded in `firebase_options.dart`, the Xcode project and
`GoogleService-Info.plist`. Renaming it means re-registering the iOS app in the
Firebase console. Sideloading `com.example.*` is fine.

---

## One-time setup

### 1. On this laptop — check the project builds

```powershell
flutter clean
```

```powershell
flutter pub get
```

```powershell
flutter analyze
```

`flutter analyze` reports pre-existing errors in orphaned files that nothing
reachable imports; the app builds and the test suite passes regardless. Judge a
new error by whether it is in a file this change touched, not by the count.

### 2. Push the branch to GitHub

Codemagic builds what is on GitHub, not what is on this disk.

```powershell
git push origin web-portal-and-dispatch
```

### 3. Mapbox tokens

At <https://account.mapbox.com/access-tokens/>:

- copy the existing public token (it is the `MAPBOX_ACCESS_TOKEN` value in the
  gitignored `dart_defines.json` in this folder), and
- create a second token with the **DOWNLOADS:READ** scope ticked. It starts
  with `sk.` and is shown once — copy it immediately.

### 4. Codemagic

1. <https://codemagic.io/> → sign in with GitHub → add this repository.
2. The repo now has a `codemagic.yaml`, so pick **yaml configuration**, not the
   Workflow Editor. The UI's Flutter/Xcode/signing/publishing panels are then
   ignored — the file sets all of it.
3. Open the app's **Environment variables** and create a group named exactly
   `monticello-ios` with:
   - `MAPBOX_DOWNLOADS_TOKEN` = the `sk.` token, **Secure** ticked
   - `MAPBOX_ACCESS_TOKEN` = the `pk.` token, **Secure** ticked
4. Confirm **Publishing → App Store Connect is off**. It is not configured in
   the yaml, so it is off; this is only worth a glance.

> **The form has three stacked boxes and they are easy to confuse.** Name on
> top, value in the middle, group below. Putting the name in both boxes saves
> without complaint and Mapbox then answers 401 to a credential that was never
> a credential — which reads exactly like a token missing a scope. Half the
> builds it took to get this working died that way. A saved variable is
> read-only, so a wrong value means deleting the row and adding it again.
>
> The build checks both tokens in its first seconds and prints what it found,
> so a mistake costs a minute rather than a compile:
>
> ```
> Token: 90 chars as supplied, 90 after trimming, prefix 'sk.'
> Public token: 90 chars, prefix 'pk.'
> Mapbox download probe: via ~/.netrc -> 200, via basic auth -> 200
> ```
>
> Both tokens are 90 characters. A length of 22 or 19 is the variable's own
> name; anything else is a truncated paste.

A personal (not Team) Codemagic account gets 500 free macOS M2 minutes a month,
reset on the 1st. A build of this project is roughly 15–25 minutes, so free
minutes cover about twenty builds a month — which matters, because the 7-day
expiry below means a reinstall every week.

### 5. Sideloadly and iPhone support on Windows

1. <https://sideloadly.io/> → **Download for Windows 64-bit** → install.
2. Install **Apple Devices** from the Microsoft Store (or iTunes from
   apple.com). Windows cannot see an iPhone without it.
3. Reboot the laptop.
4. If the Apple ID has 2FA — it does, by default — generate an **app-specific
   password** at <https://account.apple.com/> → Sign-In and Security →
   App-Specific Passwords. That is what Sideloadly wants, not the real
   password.

---

## Every build

### Build the IPA

Push a tag. The workflow triggers on `ios-*` and on nothing else, so no
Codemagic sign-in is involved:

```
git tag ios-1.2.14
git push origin ios-1.2.14
```

Match the tag to `version:` in `pubspec.yaml`. The artifact is named from
pubspec, so tag and filename agree -- which is the only way to tell several
IPAs in a Downloads folder apart.

The build runs against the commit the tag points at, so commit first. Check
the branch is the one you mean: `main` has lagged the mobile work before.

A cold build takes about 17 minutes, nearly all of it compiling. Green build
-> **Artifacts** -> download `monticello-villas-<version>-unsigned.ipa`.

The UI route still works if a tag will not deliver: Codemagic -> the app ->
**Start new build** -> workflow **iOS unsigned IPA (for Sideloadly)** ->
branch `web-portal-and-dispatch`. Note that the browser pane inside Claude
starts a fresh profile each session, so its Codemagic sign-in never survives;
use an ordinary browser.

Pushes do not build, deliberately. This branch carries mostly web-portal and
Android work, each build costs 17 of 500 monthly minutes, and almost none of
those binaries would be installed. A tag says someone means to put this one on
a phone.

If it fails, the step name says where:

| Failing step | Cause |
| --- | --- |
| Authenticate CocoaPods…, "is not set" | The variable is missing from the group, or the group is not named `monticello-ios`. |
| Authenticate CocoaPods…, "the value is the variable's own NAME" | The name went into the value box. Delete the row and add it again. |
| Authenticate CocoaPods…, probe returns 401 both ways | The token is genuinely wrong: no DOWNLOADS:READ scope, truncated, or revoked. |
| Authenticate CocoaPods…, netrc 401 but basic auth 200 | The token is fine and the machine is not reading `~/.netrc`. A CI problem, not a Mapbox one. |
| Compile the iOS app…, `Target Integrity` and a deployment target below 15.0 | A new pod arrived with an old minimum and `ios/Podfile`'s `post_install` did not catch it. |
| Compile the iOS app…, 401 on `MapboxCoreMaps.xcframework` | Swift Package Manager got back in. See below. |
| Compile the iOS app…, Dart errors | A real compile error; it would fail on Android too. |

### Two things that are solved, and why they will look unsolved again

Both were found the hard way and both are fixed in the repository, but each
fails in a way that points somewhere else, so they are worth recognising.

**Swift Package Manager cannot authenticate to Mapbox.** Flutter 3.44 enables
SPM by default, and `xcodebuild`'s package resolution does not present the
`~/.netrc` written at the start of the build. Every Mapbox binary target comes
back `401` before a line of Dart is compiled, with a working token. The build
runs `flutter config --no-enable-swift-package-manager` so CocoaPods does the
fetching instead; CocoaPods does read `~/.netrc`. Flutter warns that disabling
SPM will stop being allowed — when that day comes, the fix is to teach
xcodebuild the credentials, not to turn SPM back on.

**Xcode 27 refuses pods below iOS 15.** It reports this per pod as
`Target Integrity`, which reads like a warning and buries the one real line,
`Encountered error while building for device`. This project's tree contains
pods declaring 9.0, 11.0, 12.0, 13.0 and 14.0. `ios/Podfile` exists purely to
raise them all to 15.0 in `post_install` — the app's own minimum. If that file
is ever deleted, Flutter will silently generate a replacement that does not do
this, and the build will fail this way again.

### Install it

1. Plug the iPhone into the laptop. On the phone: **Trust This Computer**.
2. Open Sideloadly. The phone should appear in the device dropdown; if not,
   open Apple Devices once, then reopen Sideloadly.
3. Apple ID: the free Apple ID. IPA: the downloaded file. **Start**, then enter
   the app-specific password.
4. On the phone: **Settings → General → VPN & Device Management →** the Apple
   ID under Developer App **→ Trust**.
5. Launch it from the home screen.

### Living with free-ID signing

- **The app stops launching after 7 days.** Repeat only the install section —
  the same IPA file can be re-signed, so no rebuild is needed unless the code
  changed.
- **Three sideloaded apps at a time**, across everything sideloaded with that
  Apple ID.
- **No push notifications.** There is no APNs entitlement, so FCM never gets a
  token. The app handles that as a failed start-up step and keeps running:
  in-app alerts, SOS (including the SMS fallback) and incident reporting all
  work; only the OS-level banner does not arrive.
- Signing in with a different Apple ID than the one used before replaces the
  install; the app's own login is unaffected either way.

## Known good

Build 6 on `web-portal-and-dispatch` produced
`monticello-villas-1.2.8-unsigned.ipa`, 31.47 MB, on 2026-12-13: Mapbox auth 9s,
Dart dependencies 1m 10s, compile 12m 58s, wrap 5s.

## Sources

- [Codemagic pricing and free minutes](https://docs.codemagic.io/billing/pricing/)
- [Mapbox iOS SDK installation troubleshooting (netrc / DOWNLOADS:READ)](https://docs.mapbox.com/help/troubleshooting/ios-sdk-installation/)
- [Mapbox Maps Flutter SDK install guide](https://docs.mapbox.com/flutter/maps/api/2.3.0/)
- [Sideloadly](https://sideloadly.io/)
