---
name: ackwrap-release
description: Build or audit Ackwrap release artifacts, OpenWrt IPK packaging, or the GitHub Actions release workflow. Use for build.py, build_release.py, openwrt, or release CI changes; not ordinary application edits.
---

# Release workflow

Choose the workflow from the requested outcome: audit, local artifact build,
CI change or publication. An audit stays read-only; a local build does not imply
publication. Commands below run from the repository root. Shared branch,
commit and artifact rules live in [AGENTS.md](../../../AGENTS.md).

Read only the relevant entrypoints:

- `build.py` for local build and packaging mechanics; `openwrt/` for package files.
- `.github/workflows/release.yml` for CI changes or release gate checks.
- `build_release.py` and the workflow before dispatching a release.

## Local build

- `python build.py` builds the OpenWrt binary and IPK on an x86_64 Linux build
  host. See [build prerequisites](../../../openwrt/README.md#build-locally).
- Select `--arch amd64` (default) or `--arch arm64`. Local OpenWrt builds
  compile and package without running backend checks. `--checks` runs the
  OpenWrt-tagged backend build, tests and vet on the x86_64 build host.
  The target binary is always checked for a static ELF.
- The frontend uses `npm ci` if dependencies are absent and `npm run build`
  embeds fresh assets into the backend. In a reused checkout, synchronize
  dependencies when the lockfile changed; do not rely on stale `node_modules`.
- Before releasing, run with `--checks` unless the same source has already
  passed the checks or a required CI job gates publication on them.
- OpenWrt outputs one IPK combining the Ackwrap daemon, LuCI and iStoreOS app metadata.
  Verify archive members, architecture, executable modes, version and expected
  binary names when packaging changes. Do not install on a router to test an archive.

## CI and publication

- Keep manual dispatch, version validation, SHA-pinned actions, bounded job
  timeouts and read-only build permissions. Pass user inputs through environment
  variables into quoted shell arguments, not directly into executable shell text.
- The OpenWrt amd64 entry runs backend tests/vet; arm64 reuses that release gate
  while cross-compiling its own artifact. Publication requires the complete
  OpenWrt and desktop package matrix and runs only for `main` with `publish` enabled.
- Validate workflow structure and embedded shell when changing CI. Exercise the
  affected build path locally when feasible. Distinguish local verification from
  a successful GitHub-hosted run; never dispatch a release just to validate YAML.
- Publication needs explicit release authorization; reuse authorization already
  given for the same scope. Prepare authorized checks and resolve the version,
  commit and expected assets before asking for any missing publication approval.
  Cite this boundary when approval is required. `build_release.py` dispatches on
  `main` and may publish.
  Preserve the existing checks for a tag pointing elsewhere and an existing release;
  do not overwrite published assets or move a tag as a routine retry.
- Check final artifact paths and report build/check results. Keep `dist/` and
  generated embedded assets out of commits. Parent releases do not authorize
  modification of the core patch stack or its upstream source pin.
