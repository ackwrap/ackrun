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

For local release-mode testing, run `gradle :app:assembleRelease -PackwrapVersion=1.6.9`
from `mobile/android`. Copy the two `Ackwrap-Flutter-<abi>-release-unsigned.apk`
files from `mobile/build/app/outputs/apk/release/` to
`unsigned/ackwrap_1.6.9_android_flutter_<abi>_beta.apk` at the repository root.
From that root run `VERSION=1.6.9 bash packaging/sign-android.sh test`.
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

Connect once in Ackwrap to approve the VPN profile. In Shortcuts on iOS 16
or later, search for Ackwrap to connect, disconnect, toggle, check the
connection, look up a public IP, change proxy mode or select a node. Changing
mode briefly reconnects an active VPN. Node selection needs a connected
proxy and a manual selector.

Add the small or medium Ackwrap widget from the Home Screen. The small
widget displays one public IP. The medium widget shows both probe results
and available session totals. IP lookups follow device routing and expose
the egress IP to the selected probe services (IPIP and ip.sb, falling back
to ipw.cn and ipify). WidgetKit schedules updates. On iOS 17 or later, tap
power or refresh in the widget. On iOS 18 or later, add the Ackwrap VPN
switch from the Control Center gallery.

### Unsigned iOS archive

The release workflow builds `ackwrap_<version>_ios_arm64_unsigned.xcarchive.zip`
on a macOS runner. The ZIP contains the Release Xcode archive for physical
iPhones, including the VPN extension, widgets and debug symbols. CI uses
no Apple signing identity or provisioning profiles. The archive cannot be
installed directly. Sign the app and both extensions with matching profiles
and capabilities as described in [Manual Xcode build](#manual-xcode-build).

To build the same archive on a Mac with the tools listed below, run from the
repository root:

```sh
python3 mobile/build_ios.py --unsigned-archive 1.6.9 --output-dir dist
```

CI sets the build number to the release workflow run number. Local archives
default to the number in `mobile/pubspec.yaml`. Use `--build-number` to override it.

### Incremental Ad Hoc build

Keep the checkout in a fixed location on the Mac with Xcode 16 or later, XcodeGen,
Flutter, Go and Python 3.10 or newer on `PATH`. Run from a signed-in Mac
terminal with the distribution identity in the keychain and three matching
Ad Hoc profiles installed. Supply a local, manual Ad Hoc export options
file outside the checkout. Set the team and signing identity, then map
`org.ackwrap.mobile`, `org.ackwrap.mobile.tunnel` and `org.ackwrap.mobile.widgets`
to their profiles in `provisioningProfiles`. Use the same App Group and
registered devices for all three profiles.

```sh
python3 mobile/build_ios.py --export-options "$HOME/ExportOptions.plist"
```

The script packages a signed arm64 Release build in `~/Downloads`. It reads
the app version from `mobile/pubspec.yaml` and increments the highest matching
build number in the output directory or the pubspec, whichever is higher.
Use `--build-number` to set it explicitly or `--output-dir` to choose another
directory. Existing IPAs are preserved. `--offline` uses cached pub packages.

After updating the source, rerun the same command. Keep `mobile/build`,
`mobile/ios/Artifacts` and `mobile/ios/build` between runs. The first build
prepares the Flutter Swift package. Subsequent Dart and asset changes use
Xcode's Flutter assemble phase. Changes to dependencies, SDKs or native
sources rebuild their affected products. Logs and DerivedData stay under
`mobile/ios/build/adhoc`. The script does not fetch source changes, register
devices, install the app or publish it.

### Manual Xcode build

On a Mac with Xcode 16 or later, the iPhoneOS SDK and XcodeGen, complete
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
extensions continue to use the existing shared data.

Open the project in Xcode. Sign `Ackwrap`, `AckwrapTunnel` and `AckwrapWidgets`
with the same team and App Group. Enable Packet Tunnel for the app and
tunnel. The widget extension hosts the Home Screen widgets and Control
Center switch and only needs App Groups. Set `ACKWRAP_BUNDLE_ID` and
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
