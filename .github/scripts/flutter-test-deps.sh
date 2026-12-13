#!/usr/bin/env bash
set -euo pipefail

# cnativeapi builds for the Linux test host, even for the mobile test suite.
if ! pkg-config --exists gtk+-3.0 x11 xi; then
  sudo apt-get update
  sudo apt-get install --yes --no-install-recommends \
    pkg-config libgtk-3-dev libx11-dev libxi-dev
fi
pkg-config --cflags gtk+-3.0 x11 xi
