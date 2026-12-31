# Ackwrap mobile VPN

The app uses the Ackwrap API, SQLite database and embedded sing-box on the
same phone. The management view loads from an authenticated loopback service.
The native **Connect VPN** button asks the OS to establish the tunnel. A fresh
installation requires an enabled node from a subscription or manual import.
On first connection, Ackwrap generates and validates the full TUN configuration
with the saved DNS and routing settings.

## Android

One Android build produces two independently installable apps:

| App | Application ID | Per-ABI Debug APKs (relative to `mobile/`) |
| --- | --- | --- |
| Ackwrap (WebView) | `org.ackwrap.mobile` | `android/build/outputs/apk/debug/Ackwrap-WebView-arm64-v8a-debug.apk`<br>`android/build/outputs/apk/debug/Ackwrap-WebView-x86_64-debug.apk` |
| Ackwrap (Flutter) | `org.ackwrap.mobile.flutter` | `build/app/outputs/apk/debug/Ackwrap-Flutter-arm64-v8a-debug.apk`<br>`build/app/outputs/apk/debug/Ackwrap-Flutter-x86_64-debug.apk` |

The apps have separate data directories, settings, subscriptions and local
management sessions. Android allows one active VPN per user/profile. Granting
permission to the other app can disconnect the first one.

With Android VPN permission, AckTier can resume its own routes while sing-box starts. If the proxy fails, the panel reports the failure immediately. The foreground service stays available during saved mesh retries and keeps a successful mesh-only tunnel running. Disconnecting the VPN explicitly suspends both services and cancels pending mesh retries without waiting for the retry window to expire.

Both shells use the same [VPN service and activity binding](android/src/vpn/java/org/ackwrap/mobile/),
Android resources and Go library (built once per selected ABI). Keep the Java
namespace `org.ackwrap.mobile` in both modules for JNI. The Flutter shell uses
the [Dart API and management pages](../desktop/lib/) with
[touch controls](../packages/ackwrap_ui/); its home screen and navigation
live in [lib/](lib/).

Install the [repository build prerequisites](../DEVELOPMENT.md), JDK 17 or 21,
Gradle 9.3.1, Android SDK platforms 35 and 36, Android NDK 28.2.13676358 and Flutter 3.50.4
(Dart 3.14). NDK 27 cannot link the pinned ARM64 Cronet archive.
Set `ANDROID_HOME`, `ANDROID_NDK_HOME` and `FLUTTER_ROOT`
(or `flutter.sdk` in `mobile/android/local.properties` for Flutter).
With the pinned submodules checked out, prepare dependencies from the repository
root on first use or after dependency changes:

```sh
cd desktop
flutter pub get --enforce-lockfile
flutter gen-l10n
cd ../mobile
flutter pub get --enforce-lockfile
```

From `mobile/android`, build both apps with one command:

```sh
gradle assembleDebug
```

Use `gradle :assembleDebug` for WebView alone or `gradle :app:assembleDebug`
for Flutter alone. Mobile supports only `arm64` (`arm64-v8a`) and `x64`
(`amd64` / `x86_64`), and always packages separate per-ABI APKs (never a fat
universal APK). Use `-PackwrapArchitectures=x64` (or `amd64`) for an
x86_64-only emulator build, or `-PackwrapArchitectures=arm64` for an
ARM64-only device build. `-PackwrapVersion=<version>` sets the APK and backend
versions. Both apps require Android 10 (API 29) or later.

Release APKs for both apps compress native libraries to reduce direct download size.
Android extracts them at install time, trading some installed storage for a
smaller download. Debug and Profile builds keep the default packaging.

Run `flutter analyze --no-pub` and `flutter test --no-pub` from `mobile/`.
On a test device, install both APKs and check `adb shell pm list packages org.ackwrap.mobile`.
Launch each icon, verify that the two dashboards are independent, then test
permission denial, retry, background/resume and disconnect with test data.

### Android CI and signing

Android is enabled by default in the manual [release workflow](../.github/workflows/release.yml).
Leave **Include Android beta APKs** selected to analyze and test the mobile app and build
`arm64-v8a` and `x86_64` APKs for each shell. Both launcher labels are
`Ackwrap`; the APK names and application IDs distinguish the shells.
CI passes the workflow run number as `-PackwrapVersionCode` (local default: `1`).

For local release-mode testing, stage the four unsigned APKs using the workflow's
`unsigned/` names and run `VERSION=1.6.8 bash packaging/sign-android.sh test` from
the repository root. The signed APKs go to `dist/`. Both shells reuse the local
`mobile/android/.test-signing/ackwrap-test.p12`, created only when missing.
Keep that ignored directory private and outside build cleanup. Use the same
signer and a nondecreasing `-PackwrapVersionCode` for `adb install -r`; a new
key cannot update a previously installed app signed by a different key.

- Build only: the `android-test-<version>` artifact uses a disposable signing
  key. These APKs cannot update a production installation.
- Publish: on `main`, a separate `android-release` environment job signs and
  verifies all four APKs. Only the signed `ackwrap_<version>_android_<shell>_<abi>_beta.apk`
  files go into the GitHub Release. Missing keys or APKs block publication.

Restrict the `android-release` GitHub environment to the `main` branch.
Set its `ANDROID_KEYSTORE_BASE64` secret to the base64-encoded PKCS#12 file
(alias `ackwrap-release`) and `ANDROID_KEYSTORE_PASSWORD` to the shared
store and key password. Keep a recoverable backup of both outside Git.
The [signing script](../packaging/sign-android.sh) uses a temporary keystore;
the build jobs do not receive the release secrets.

## iOS

On a Mac with Xcode, the iPhoneOS SDK and XcodeGen, build the common
device libraries and generate the WebView project from the repository root:

```sh
python3 build.py --target ios --arch arm64 --output-dir mobile/ios/Artifacts
cd mobile/ios
xcodegen generate
```

For the Flutter shell, use the Android client's Dart entry point with
Flutter 3.50.4. After building the same device libraries, run from the root:

```sh
(cd desktop && flutter pub get --enforce-lockfile && flutter gen-l10n)
cd mobile
flutter pub get --enforce-lockfile
flutter build swift-package --platform ios --build-mode release --no-codesign --no-pub
cd ios
xcodegen generate --spec flutter.yml
```

Open `mobile/ios/Ackwrap.xcodeproj` (WebView) or `mobile/ios/AckwrapFlutter.xcodeproj`
(Flutter, Release). Both use the same bundle IDs and replace each other on
the device. Sign both the `Ackwrap` app and
`AckwrapTunnel` extension with a team and provisioning profiles that enable
Packet Tunnel and the same App Group. Set `ACKWRAP_BUNDLE_ID` and
`ACKWRAP_APP_GROUP` if your registered identifiers differ. Build and run
the `Ackwrap` scheme on an iPhone running iOS 15 or later.

Both projects link the Go and Cronet archives into `AckwrapCore.framework`.
Only the app embeds the framework, in `Ackwrap.app/Frameworks`. The tunnel
loads that same binary from `@executable_path/../../Frameworks`. The two
processes have separate memory. The extension owns the backend while
connected. The app hosts it while disconnected.
If proxy startup fails, the extension allows up to 20 seconds for saved
AckTier routes to come up. It stays active only with an established tunnel.
The app reports a mesh-only connection separately from a connected proxy.
