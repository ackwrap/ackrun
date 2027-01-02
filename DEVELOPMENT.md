# Development

This page covers building Ackwrap from source, running it locally, and packaging and releasing builds. See [mobile builds](mobile/README.md) for the Android and iOS Flutter apps.

## Prerequisites

| Tool | Version | Used for |
|---|---|---|
| Go | 1.27.4+ | Backend and embedded-core build |
| Python | 3.10+ | Build scripts and `embedded-core.py` |
| Node.js | 22 | Frontend build |
| Flutter / Dart | 3.50.4 / 3.14.4 | Desktop and mobile apps |
| Clang / LLD | 20 | OpenWrt cross-compilation |
| Git | current | Submodules and releases |

Desktop packaging also needs the native toolchain:

- **Windows:** Visual Studio **Desktop development with C++** workload and Inno Setup 6.
- **Linux:** GTK 3 development headers, CMake, Ninja, pkg-config, `rpmbuild`, and `dpkg-deb`.
- **macOS:** Xcode and command line tools (`pkgbuild`).

Initialize the submodules once:

```sh
git submodule update --init -- sing-box acktier
```

## Validate

On a fresh checkout, build the frontend from the repository root first:

```sh
npm --prefix frontend ci
npm --prefix frontend run build
```

`npm run build` runs `vue-tsc --noEmit` and writes the UI into `backend/internal/webui/dist/`. Rebuild after UI changes. Host application tests need the generated index and assets. Android and iOS serve the management API only. For those targets, `build.py --skip-checks` skips the WebUI build. The default host checks still build it.

Run the backend checks against the pinned patch stack from `backend/`:

```sh
cd backend
python scripts/embedded-core.py build ./...
python scripts/embedded-core.py test ./...
python scripts/embedded-core.py vet ./...
```

## Run locally

Start the backend in one terminal:

```sh
cd backend
ACKWRAP_LISTEN_ADDR=127.0.0.1:8080 python scripts/embedded-core.py run ./cmd/server
```

Start the Vite dev server in another:

```sh
cd frontend
npm run dev
```

Open `http://127.0.0.1:5173`. Vite proxies `/api` and `/mcp` to port `8080`.

To run the Flutter desktop panel against a development backend:

```powershell
# backend/
$env:ACKWRAP_LISTEN_ADDR = "127.0.0.1:18080"
$env:ACKWRAP_API_TOKEN = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
python scripts/embedded-core.py run ./cmd/server
```

```powershell
# desktop/
flutter pub get --enforce-lockfile
flutter run -d windows
```

Enter the same token under **Settings > Connection Settings**, or set `ACKWRAP_DESKTOP_URL` and `ACKWRAP_API_TOKEN` before launching the panel.

## Build desktop installers

Run `build_desktop.py` on the target OS. It builds the frontend, the Go service, and the Flutter app, then packages them with the platform service definition.

```sh
python build_desktop.py --target windows --arch amd64 --version 1.0.10
python build_desktop.py --target linux   --arch amd64 --version 1.0.10
python build_desktop.py --target macos   --arch arm64 --version 1.0.10
python build_desktop.py --target macos   --arch amd64 --version 1.0.10
```

Outputs are written to `dist/`:

| Target | Artifact |
|---|---|
| Windows | `ackwrap_<version>_windows_amd64.exe` |
| Linux | `ackwrap_<version>_linux_amd64.deb` and `.rpm` |
| macOS | `ackwrap_<version>_macos_arm64.pkg` and `_amd64.pkg` |

The Windows build downloads Wintun 0.14.1 and verifies its SHA-256. The macOS build verifies the app architecture with `lipo`.

## Build OpenWrt packages

OpenWrt builds run on an x86_64 Linux host (WSL works) with Clang 20, LLD 20, `curl`, `tar` with xz support, `sha256sum`, and `readelf`. See the [OpenWrt build notes](openwrt/README.md#build-locally) for the full list.

```sh
python build.py --arch amd64
python build.py --arch arm64
```

The script downloads and verifies the pinned musl toolchain, cross-compiles the backend with the embedded core, and writes the IPK to `dist/`. Add `--checks` to run backend build, test, and vet before packaging.

The IPK includes the web UI, backend, patched sing-box, UCI defaults, procd, LuCI, and iStoreOS metadata. It does not need a separate `sing-box` package or `libcronet.so`.

## Release

The [release workflow](.github/workflows/release.yml) builds OpenWrt binaries and IPKs, Windows, Linux and macOS installers, and [two Flutter APKs for Android](mobile/README.md#android-ci-and-signing), one each for `arm64-v8a` and `x86_64`. Manual dispatch defaults to `publish=false` and `android=true`. Clear **Include Android beta APKs** to skip Android.

Each push to `devel` cancels obsolete runs of [Test devel](.github/workflows/devel.yml). Follow the [merge and retry rules](AGENTS.md#cicd-and-merges). For a published release, the [test selection script](.github/scripts/release_checks.py) compares the full Git tree of the merge on `main` with its second parent. When they match, it verifies the successful desktop and mobile test steps on that exact `devel` push and logs the run ID. The release then reuses those Flutter results. A changed tree, missing result or failed lookup runs the tests again. Builds with `publish=false` always run their own tests.

Every build still checks the OpenWrt toolchain and backend, builds each requested package and verifies the Windows and Linux installers. Published Android APKs also require signing and verification.

For publication, include English release notes in `.github/release-notes/<version>.md` on `main`, using the version without `v`. The [release helper](build_release.py) (`python build_release.py <version>`) dispatches that workflow on `main` with **`publish=true`** and signed Android beta APKs by default. Append `--no-android` to skip Android. Once OpenWrt, Windows, Linux and any requested Android signing pass, the publication job verifies or creates the `v<version>` tag and publishes those packages.

The arm64 and amd64 macOS installers and the [unsigned arm64 iOS archive](mobile/README.md#unsigned-ios-archive) build independently. Each package is attached as soon as its build succeeds and the release is published. A queued or failed Apple job leaves the other platforms available. Retry the failed job to add the missing package. The upload checks the tag against the workflow commit and never replaces an existing asset. For a standalone archive without publication, select **Build the unsigned iOS archive only** and leave **Publish** off.

## Project layout

```text
backend/          Go API, services, stores, parsers, and embedded UI
frontend/         Vue 3 + TypeScript web console
desktop/          Flutter desktop app and native runners
mobile/           Optional Android and iOS VPN apps
openwrt/          UCI, procd, LuCI, iStoreOS, and package files
packaging/        Windows, Linux, and macOS installers and service files
core/             Ackwrap's ordered sing-box patches
sing-box/         Official sing-box source submodule
acktier/          AckTier mesh networking submodule
install/          Per-platform installation guides
usage/            User guide and integration documentation
image/            Screenshots used by the documentation
```

## Related documentation

- [Embedded core](backend/EMBEDDED-CORE.md) — patch stack, validation, and distribution requirements
- [Core patches](core/README.md) — ordered patches against upstream sing-box
- [AckTier mesh](usage/AckTier.md) — center configuration, enrollment, and signed policy
