# Ackwrap mobile VPN

The app uses the Ackwrap API, SQLite database and embedded sing-box on the
same phone. The management view loads from an authenticated loopback service.
The native **Connect VPN** button asks the OS to establish the tunnel. A fresh
installation generates a TUN configuration when first connected.

## Android

Install JDK 17 or 21, Gradle 8.14, Android SDK platform 35, and an Android NDK.
Set `ANDROID_HOME` and `ANDROID_NDK_HOME`. From `mobile/android`:

```sh
gradle assembleDebug
```

The APK is under `mobile/android/build/outputs/apk/debug/` and includes
`arm64-v8a` and `x86_64`. Use `-PackwrapArchitectures=amd64` for an
x86_64-only emulator build, or `-PackwrapArchitectures=arm64` for an
ARM64-only device build. `-PackwrapVersion=<version>` sets the APK and backend
versions. Android 10 (API 29) or later is required by the app. **Open local management**
opens the on-device management view when you want to configure nodes or rules.

## iOS

On a Mac with Xcode, the iPhoneOS SDK and XcodeGen, generate the device
archive from the repository root:

```sh
python3 build.py --target ios --arch arm64 --output-dir mobile/ios/Artifacts
cd mobile/ios
xcodegen generate
```

Open `mobile/ios/Ackwrap.xcodeproj` and sign both the `Ackwrap` app and
`AckwrapTunnel` extension with a team and provisioning profiles that enable
Packet Tunnel and the same App Group. Set `ACKWRAP_BUNDLE_ID` and
`ACKWRAP_APP_GROUP` if your registered identifiers differ. Build and run
the `Ackwrap` scheme on an iPhone running iOS 15 or later. The extension
owns the backend while connected; the app hosts it while disconnected.
