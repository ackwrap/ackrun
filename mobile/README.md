# Ackwrap mobile VPN

Android and iOS use the same [Flutter entry point](lib/main.dart),
[Dart API and management pages](../desktop/lib/) and
[touch controls](../packages/ackwrap_ui/). The app connects to the authenticated
Ackwrap API on the phone, alongside SQLite and embedded sing-box.
The **Connect VPN** button asks the OS to establish the tunnel. A fresh
installation requires an enabled node from a subscription or manual import.
On first connection, Ackwrap generates and validates the full TUN configuration
with the saved DNS and routing settings.

## Prepare Flutter

Install the [repository prerequisites](../DEVELOPMENT.md#prerequisites),
including Flutter 3.50.4, and initialize the pinned submodules. On either
platform, prepare dependencies from the repository root on first use or
after dependency changes.

```sh
(cd desktop && flutter pub get --enforce-lockfile && flutter gen-l10n)
(cd mobile && flutter pub get --enforce-lockfile)
```

Run `flutter analyze --no-pub` and `flutter test --no-pub` from `mobile/`.
The mobile backend serves the API only. The Android Gradle build and the
iOS command below use `build.py --skip-checks` and skip the WebUI build.
Omit `--skip-checks` when invoking `build.py` to run host backend checks,
which build the WebUI for the application tests.

## Android

The Flutter app keeps the application ID `org.ackwrap.mobile.flutter`.
The [VPN service and activity binding](android/src/vpn/java/org/ackwrap/mobile/)
keep the Java namespace `org.ackwrap.mobile` for JNI.

**If you used WebView, keep the old `org.ackwrap.mobile` app installed**
until you have transferred and verified your subscriptions and settings.
Android stores the apps' data separately, so installing Flutter cannot
automatically import the old data. Only one VPN can be active per Android
user or profile. Granting VPN permission to Flutter can disconnect the old app.

With Android VPN permission, AckTier can resume its own routes while sing-box starts. If the proxy fails, the panel reports the failure immediately. The foreground service stays available during saved mesh retries and keeps a successful mesh-only tunnel running. Disconnecting the VPN explicitly suspends both services and cancels pending mesh retries without waiting for the retry window to expire.

Install JDK 17 or 21, Gradle 9.3.1, Android SDK platforms 35 and 36 and
Android NDK 28.2.13676358. NDK 27 cannot link the pinned ARM64 Cronet archive.
Set `ANDROID_HOME`, `ANDROID_NDK_HOME` and `FLUTTER_ROOT`
(or `flutter.sdk` in `mobile/android/local.properties` for Flutter).
From `mobile/android`, build the debug APK for each ABI.

```sh
gradle :app:assembleDebug
```

The APKs require Android 10 (API 29) or later. Find them under
`mobile/build/app/outputs/apk/debug/`. To build a single ABI, add the
corresponding Gradle option.

| Debug APK | Gradle option |
| --- | --- |
| `Ackwrap-Flutter-arm64-v8a-debug.apk` | `-PackwrapArchitectures=arm64` |
| `Ackwrap-Flutter-x86_64-debug.apk` | `-PackwrapArchitectures=x64` or `-PackwrapArchitectures=amd64` |

`-PackwrapVersion=<version>` sets the APK and backend versions.
Release APKs compress native libraries to reduce direct download size.
Android extracts them at install time, trading some installed storage for a
smaller download. Debug and Profile builds keep the default packaging.

On a test device, install the matching APK and check
`adb shell pm list packages org.ackwrap.mobile.flutter`. Test permission
denial, retry, background/resume and disconnect with test data.

### Android CI and signing

Android is enabled by default in the manual [release workflow](../.github/workflows/release.yml).
Leave **Include Android beta APKs** selected to analyze and test the mobile app
and build one Flutter APK each for `arm64-v8a` and `x86_64`.
CI passes the workflow run number as `-PackwrapVersionCode`. Local builds default to `1`.

For local release-mode testing, run `gradle :app:assembleRelease -PackwrapVersion=1.6.8`
from `mobile/android`. Copy the two `Ackwrap-Flutter-<abi>-release-unsigned.apk`
files from `mobile/build/app/outputs/apk/release/` to
`unsigned/ackwrap_1.6.8_android_flutter_<abi>_beta.apk` at the repository root.
From that root run `VERSION=1.6.8 bash packaging/sign-android.sh test`.
The signed APKs go to `dist/`. Both ABIs reuse the local
`mobile/android/.test-signing/ackwrap-test.p12`, created only when missing.
Keep that ignored directory private and outside build cleanup. Use the same
signer and a nondecreasing `-PackwrapVersionCode` for `adb install -r`.

- For a build without publication, the `android-test-<version>` artifact uses a disposable signing
  key. These APKs cannot update a production installation.
- When publishing from `main`, a separate `android-release` environment job signs and
  verifies both APKs. Only the signed `ackwrap_<version>_android_flutter_<abi>_beta.apk`
  files go into the GitHub Release. Missing keys or APKs block publication.

Restrict the `android-release` GitHub environment to the `main` branch.
Set its `ANDROID_KEYSTORE_BASE64` secret to the base64-encoded PKCS#12 file
(alias `ackwrap-release`) and `ANDROID_KEYSTORE_PASSWORD` to the shared
store and key password. Keep a recoverable backup of both outside Git.
The [signing script](../packaging/sign-android.sh) uses a temporary keystore
for releases. Only the signing job receives the release secrets.

## iOS

On a Mac with Xcode, the iPhoneOS SDK and XcodeGen, complete
[Flutter setup](#prepare-flutter) and run these commands from the repository root.

```sh
python3 build.py --target ios --arch arm64 --skip-checks --output-dir mobile/ios/Artifacts
cd mobile
flutter build swift-package --platform ios --build-mode release --no-codesign --no-pub
cd ios
xcodegen generate
```

The default [project.yml](ios/project.yml) generates `mobile/ios/Ackwrap.xcodeproj`.
The Flutter app keeps the existing app and tunnel bundle IDs and App Group.
For an in-place update, keep the same team and identifiers so the app and
extension continue to use the existing shared data.

Open the project in Xcode. Sign both the `Ackwrap` app and
`AckwrapTunnel` extension with a team and provisioning profiles that enable
Packet Tunnel and the same App Group. Set `ACKWRAP_BUNDLE_ID` and
`ACKWRAP_APP_GROUP` if your registered identifiers differ. Build and run
the `Ackwrap` scheme in Release mode on an iPhone running iOS 15 or later.

The project links the Go and Cronet archives into `AckwrapCore.framework`.
Only the app embeds the framework, in `Ackwrap.app/Frameworks`. The tunnel
loads that same binary from `@executable_path/../../Frameworks`. The two
processes have separate memory. The extension owns the backend while
connected. The app hosts it while disconnected.
If proxy startup fails, the extension allows up to 20 seconds for saved
AckTier routes to come up. It stays active only with an established tunnel.
The app reports a mesh-only connection separately from a connected proxy.
