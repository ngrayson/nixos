"""The weather heads-up places each condition in an hour range, or leaves it as before.

python3 tests/hearth-weather-alert/test_alert.py <path to weather-alert.py>
(flake check: hearth-weather-alert-tests). Imports pure helpers only; nothing is fetched.
"""

import importlib.util
import sys
from datetime import datetime, timezone

spec = importlib.util.spec_from_file_location("alert", sys.argv[1])
alert = importlib.util.module_from_spec(spec)
spec.loader.exec_module(alert)

failures = 0


def check(desc, ok):
    global failures
    print(("  [PASS] " if ok else "  [FAIL] ") + desc)
    failures += 0 if ok else 1


times = [f"2026-12-05T{h:02d}:00" for h in range(24)]
cutoff = datetime(2026, 12, 5, 7)
rain = lambda v: v >= 60


def series(hours, hit=70, miss=10):
    return [hit if h in hours else miss for h in range(24)]


check("afternoon rain → 2 PM–8 PM",
      alert.window(times, series(range(14, 20)), rain, cutoff) == " (2 PM–8 PM)")
check("rain only before the cutoff → no range",
      alert.window(times, series(range(1, 6)), rain, cutoff) == "")
check("missing hourly series → no range", alert.window(times, None, rain, cutoff) == "")
check("all-null hourly series → no range", alert.window(times, [None] * 24, rain, cutoff) == "")
check("last hour 23:00 ends at 12 AM",
      alert.window(times, series([23]), rain, cutoff) == " (11 PM–12 AM)")
check("malformed time string → no range",
      alert.window(["nope"], [90], rain, cutoff) == "")
now = datetime(2026, 12, 5, 15, 20, tzinfo=timezone.utc).timestamp()
check("cutoff is the current hour in the response's offset",
      alert.cutoff_for({"utc_offset_seconds": -28800}, now) == datetime(2026, 12, 5, 7))
sys.exit(1 if failures else 0)
