---
name: ackwrap-core-maintenance
description: Investigate or maintain Ackwrap's ordered sing-box patches or upstream source pin. Use for core sync, patch changes, or layout migration, not ordinary backend or frontend work.
---

# Core maintenance

Read the [core layout](../../../core/README.md), the relevant source and
patches, and the shared [authorization and branch rules](../../../AGENTS.md).

## Establish the boundary

- Read-only investigation does not require core mutation permission. Updating
  the pin, editing the patch stack, or creating a patched worktree for core
  changes requires explicit authorization. If blocked, finish the independent
  work and describe the target files and impact before requesting authorization.
- Record the parent branch and status, the pinned official commit, and the
  submodule HEAD and status before changing the stack. On older branches that
  pin `sing-box-wrap/`, follow the pinned wrapper's `AGENTS.md` and preparation
  workflow instead of assuming the current layout.

## Work on the patch stack

- Never edit the official `sing-box/` checkout. Develop against a disposable
  copy of the pinned source, applying `core/patches/series` in order.
- Export only the intended production changes to the appropriate feature
  patch. Keep phases separated and do not commit generated source or binaries.
  Add Ackwrap integration tests in the backend, not to official test files.
- For upstream updates, compare the old base, the new official commit and the
  intent of each patch. Update the gitlink and only the patches that need
  changes. Verify that the official remote can supply the target commit.

## Verify and deliver

- Recreate the patched source from clean inputs. Verify `go mod tidy` does not
  change its module files, and run `make build` and `go build ./cmd/sing-box`
  in the disposable source. Do not weaken upstream tests to obtain a pass.
- Run the backend checks via `backend/scripts/embedded-core.py` and exercise
  affected contracts with synthetic endpoints. For changed OpenWrt build
  paths, use the [release skill](../ackwrap-release/SKILL.md) for local checks.
- Check the final pin, upstream checkout status, patch order and changed files.
  Report any validation gaps. Do not push, publish or deploy without explicit
  authorization.
