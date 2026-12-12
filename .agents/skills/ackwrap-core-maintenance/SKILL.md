---
name: ackwrap-core-maintenance
description: Inspect or change Ackwrap's sing-box patch series, upstream pin or core layout. Skip for ordinary backend work, including builds with embedded-core.py.
---

# Core maintenance

## Establish the baseline

Follow the [branch and authorization rules](../../../AGENTS.md#branches-and-submodules).
Compare `git ls-files --stage -- sing-box` in the parent with the submodule
HEAD and status. Check the [layout](../../../core/README.md) and the relevant
[series](../../../core/patches/series) entries. On legacy `sing-box-wrap/`
branches, use the pinned wrapper's own instructions and preparation workflow.

For investigation, identify the affected patch, upstream behavior and Ackwrap
caller. Stop there for a read-only request. Inspecting source and running the
standard [backend runner](../../../backend/scripts/embedded-core.py) need no
core mutation permission. Creating a patched worktree for development, editing
patches or updating the pin requires explicit core authorization.

## Change the stack

1. Work in a disposable copy of the pinned source. Keep the official checkout
   read-only. Apply patches in series order.
2. For an upstream update, verify the target is reachable from the configured
   remote. Compare the old and new bases against each patch's intent. Prove the
   series applies and builds on the target before changing the gitlink.
3. Export only intended production changes to the relevant feature patches.
   Preserve order and unrelated patches. Put integration tests in Ackwrap's
   backend; leave upstream tests intact.

## Verify the exported result

- Recreate the patched tree from clean inputs. In that disposable tree check
  that `go mod tidy` leaves module files unchanged, then run `make build` and
  `go build ./cmd/sing-box`.
- For a pin change, stage only the intended gitlink update and align the clean
  submodule HEAD with it before [backend validation](../../../AGENTS.md#validation).
  The runner archives the **index** pin and rejects a different HEAD.
- Exercise affected contracts with synthetic endpoints. For OpenWrt build
  changes use the [local packaging checks](../ackwrap-release/SKILL.md#local-builds).
  Recheck the final pin, checkout status, series order and diff.
