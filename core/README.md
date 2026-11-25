# Embedded sing-box source

`sing-box/` points directly to the official SagerNet repository. The Ackwrap
gitlink is the upstream pin; do not edit the submodule. This directory holds
the ordered [Ackwrap patches](patches/series), initially migrated unchanged
from the verified wrapper revision `956d2f87`. No separate wrapper repository
or installed sing-box binary is required to build or run Ackwrap.

From the repository root:

```sh
git submodule update --init sing-box
python backend/scripts/embedded-core.py build ./...
```

The build archives the pinned upstream commit, applies the patches in a
temporary directory, and links that source into Ackwrap. The same script
drives backend validation and the OpenWrt package build.
See [local verification](../backend/EMBEDDED-CORE.md#本地复现) and the
[patch maintenance workflow](../.agents/skills/ackwrap-core-maintenance/SKILL.md).
