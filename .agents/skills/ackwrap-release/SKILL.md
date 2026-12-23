---
name: ackwrap-release
description: Build, audit or publish Ackwrap packages. Use for OpenWrt IPKs, desktop installers, build.py, build_desktop.py, build_release.py, release notes and release CI; skip ordinary application changes.
---

# Release workflow

Choose the requested outcome. An audit stays read-only. A local build ends with
verified artifacts. Remote dispatch requires authorization; publication requires
explicit release authorization. [build_release.py](../../../build_release.py)
dispatches on `main` with `publish=true`. It is **not** a local build command.
Follow [repository boundaries](../../../AGENTS.md#branches-and-submodules);
release permission does not cover changes to the core pin or patches.

## Local builds

Run from the repository root. The build scripts rebuild the WebUI and install
missing dependencies. Sync stale dependencies after lockfile changes.

- **OpenWrt:** On an [x86_64 Linux host](../../../openwrt/README.md#build-locally)
  use [build.py](../../../build.py) with `--arch amd64` (default) or `--arch arm64`.
  Local packaging skips backend checks by default. `--checks` runs the tagged
  build, tests and vet on x86_64, even for an arm64 target. Verify the static
  target ELF and the IPK's version, architecture, members, names and executable
  modes. One IPK bundles the daemon, LuCI and iStoreOS metadata. Inspect the
  archive without installing it on a router.
- **Desktop:** Run [build_desktop.py](../../../build_desktop.py) on the target OS
  with the [supported target, architecture and version](../../../DEVELOPMENT.md#build-desktop-installers).
  Check the installer contents, service integration and architecture against the
  corresponding workflow job. A backend binary alone is not an installer.

Report verified paths in `dist/` and any untested targets. For a release, require
backend build, tests and vet, the frontend build and all target packages for the
same revision. Reuse passing checks or required CI gates for that revision.

## CI changes

Use [release.yml](../../../.github/workflows/release.yml) and the shared
[build setup](../../../.github/actions/setup-build/action.yml). Keep manual
dispatch, version validation, SHA-pinned external actions, bounded timeouts and
read-only build permissions. Pass inputs through environment variables into
quoted shell arguments. Validate workflow structure, embedded shell and affected
build paths locally. Do not dispatch to check syntax.

The OpenWrt amd64 job runs `--checks` and arm64 builds its own artifact. The Linux
desktop and Android jobs run Flutter checks unless the validation job confirms
[matching devel results](../../../DEVELOPMENT.md#release). Publication requires
`main` and `publish=true`. OpenWrt, Windows, Linux and any requested Android
signing gate the initial release. Each macOS architecture builds independently
and attaches its installer after its own build and the initial release succeed.

## Publication

1. Resolve the requested version, release commit and expected files from the
   workflow. Check that `main` contains `.github/release-notes/<version>.md`
   (no `v` prefix) with English, user-facing changes. Publish via `--notes-file`;
   generated commit titles alone are insufficient.
2. Preserve checks for conflicting tags and existing releases. Never move a tag
   or overwrite published assets as a routine retry. Show actual asset filenames,
   including platform, architecture and extension where applicable. Avoid `#label`
   overrides; keep compatibility markers in machine-readable metadata and
   preserve existing update clients.
3. After authorized dispatch, verify the hosted run, `v<version>` tag commit,
   release notes and actual assets. Distinguish a successful dispatch from a
   verified release, especially when an existing release was skipped. Report
   the initial release and each macOS attachment separately until all requested
   packages are verified.
