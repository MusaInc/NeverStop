#!/usr/bin/env bash
# Bakes assets/ui/splash.png from the supplied logo (assets/brand/ns_logo_master.jpg)
# – boot splash, iOS launch storyboard and loading screen. Needs Pillow + numpy
# (PYTHON=/path/to/venv/python to pick an interpreter that has them).
set -euo pipefail
cd "$(dirname "$0")/.."
"${PYTHON:-python3}" tools/brand/make_splash.py
timeout 300 godot --headless --import >/dev/null 2>&1 || true
