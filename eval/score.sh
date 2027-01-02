#!/usr/bin/env bash
# Heron's score on 50 real tasks, plus the v0 held-out suite.
# Usage: bash eval/score.sh <check|rehearse|estimate|run|compare|gate|scan|report> [options]
# See eval/score/README.md.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 -I "$here/score/scorecard.py" "$@"
