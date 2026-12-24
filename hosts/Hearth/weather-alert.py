"""Daily inclement-weather heads-up to the Hearthchime Discord webhook.

Run by hearth-weather-alert.service (hosts/Hearth/weather-alert.nix); settings
JSON path in HEARTH_WEATHER_ALERT_SETTINGS. Kept as a file so
tests/hearth-weather-alert/ can import its pure helpers. Never print the
webhook URL.
"""

import json, os, sys, time, urllib.error, urllib.request
from datetime import datetime, timedelta, timezone


def fmt_hour(dt):
    return f"{dt.hour % 12 or 12} {'AM' if dt.hour < 12 else 'PM'}"


# shortcut: first-to-last qualifying hour, gaps not split; list windows if asked.
def window(times, series, pred, cutoff):
    """" (2 PM–8 PM)" for the hours at/after cutoff where pred holds, else ""."""
    try:
        hours = [
            dt
            for t, v in zip(times or [], series or [])
            if v is not None and pred(v)
            for dt in [datetime.fromisoformat(t)]
            if dt >= cutoff
        ]
    except (TypeError, ValueError):
        return ""
    if not hours:
        return ""
    return f" ({fmt_hour(hours[0])}–{fmt_hour(hours[-1] + timedelta(hours=1))})"


def cutoff_for(data, now):
    """The current hour in the response's own wall-clock frame."""
    offset = (data or {}).get("utc_offset_seconds") or 0
    return datetime.fromtimestamp(now + offset, tz=timezone.utc).replace(
        tzinfo=None, minute=0, second=0, microsecond=0
    )


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def fetch(url):
    req = urllib.request.Request(
        url, headers={"User-Agent": "hearth-weather-alert"}
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.load(resp)


def first(series, default=None):
    if not series:
        return default
    value = series[0]
    return default if value is None else value


def join_en(items):
    if not items:
        return ""
    if len(items) == 1:
        return items[0]
    if len(items) == 2:
        return f"{items[0]} and {items[1]}"
    return ", ".join(items[:-1]) + f", and {items[-1]}"


def main():
    settings_path = os.environ["HEARTH_WEATHER_ALERT_SETTINGS"]
    cfg = json.load(open(settings_path, encoding="utf-8"))
    dry = os.environ.get("HEARTH_WEATHER_ALERT_DRY_RUN", "") == "1"
    webhook_file = os.environ.get(
        "HEARTH_NOTIFY_WEBHOOK_FILE", "/run/secrets/hearth-discord-webhook"
    )
    now = float(os.environ.get("HEARTH_WEATHER_ALERT_NOW") or time.time())

    lat = cfg["latitude"]
    lon = cfg["longitude"]
    place = cfg.get("place") or "Kirkland"
    th = cfg["thresholds"]
    link = cfg.get("linkUrl") or (
        f"https://forecast.weather.gov/MapClick.php?lat={lat}&lon={lon}"
    )

    forecast_url = (
        "https://api.open-meteo.com/v1/forecast"
        f"?latitude={lat}&longitude={lon}"
        "&daily=temperature_2m_max,temperature_2m_min,"
        "precipitation_probability_max,wind_gusts_10m_max,"
        "snowfall_sum,weather_code"
        "&hourly=precipitation_probability,wind_gusts_10m,snowfall,"
        "weather_code,temperature_2m"
        "&forecast_days=1"
        "&temperature_unit=fahrenheit"
        "&wind_speed_unit=mph"
        "&precipitation_unit=inch"
        "&timezone=America%2FLos_Angeles"
    )
    aqi_url = (
        "https://air-quality-api.open-meteo.com/v1/air-quality"
        f"?latitude={lat}&longitude={lon}"
        "&hourly=us_aqi"
        "&forecast_days=1"
        "&timezone=America%2FLos_Angeles"
    )

    try:
        forecast = fetch(forecast_url) or {}
        daily = forecast.get("daily") or {}
        hourly = forecast.get("hourly") or {}
        times = hourly.get("time") or []
        cutoff = cutoff_for(forecast, now)
    except Exception as exc:
        log(f"forecast fetch failed: {type(exc).__name__}")
        sys.exit(0)

    try:
        aqi_data = fetch(aqi_url) or {}
        aqi_hourly = aqi_data.get("hourly") or {}
        aqi_hours = aqi_hourly.get("us_aqi") or []
        aqi_times = aqi_hourly.get("time") or []
        aqi_cutoff = cutoff_for(aqi_data, now)
        aqi_vals = [n for n in aqi_hours if n is not None]
        aqi = max(aqi_vals) if aqi_vals else None
    except Exception as exc:
        log(f"aqi fetch failed: {type(exc).__name__}")
        aqi, aqi_hours, aqi_times, aqi_cutoff = None, [], [], cutoff

    def when(key, pred):
        return window(times, hourly.get(key), pred, cutoff)

    def code_in(codes):
        return lambda v: int(v) in codes

    high = first(daily.get("temperature_2m_max"))
    low = first(daily.get("temperature_2m_min"))
    precip = first(daily.get("precipitation_probability_max"))
    gust = first(daily.get("wind_gusts_10m_max"))
    snow = first(daily.get("snowfall_sum"), 0) or 0
    code = first(daily.get("weather_code"))
    try:
        code = int(code) if code is not None else None
    except (TypeError, ValueError):
        code = None

    hits = []
    if gust is not None and gust >= th["windGustMph"]:
        hits.append(f"gusts up to {gust:.0f} mph"
                    + when("wind_gusts_10m", lambda v: v >= th["windGustMph"]))
    if precip is not None and precip >= th["precipProbabilityPct"]:
        hits.append("rain likely"
                    + when("precipitation_probability",
                           lambda v: v >= th["precipProbabilityPct"]))
    if snow >= th["snowfallIn"]:
        hits.append("snow in the forecast" + when("snowfall", lambda v: v > 0))
    if high is not None and high >= th["highTempF"]:
        hits.append(f"a high around {high:.0f}°F"
                    + when("temperature_2m", lambda v: v >= th["highTempF"]))
    if low is not None and low <= th["lowTempF"]:
        hits.append(f"a low around {low:.0f}°F"
                    + when("temperature_2m", lambda v: v <= th["lowTempF"]))
    if aqi is not None and aqi >= th["usAqi"]:
        hits.append(f"air quality around {aqi:.0f}"
                    + window(aqi_times, aqi_hours, lambda v: v >= th["usAqi"], aqi_cutoff))
    if code in (96, 99):
        hits.append("thunderstorms with hail" + when("weather_code", code_in((95, 96, 99))))
    elif code == 95:
        hits.append("thunderstorms" + when("weather_code", code_in((95, 96, 99))))
    if code in (56, 57, 66, 67):
        hits.append("freezing rain" + when("weather_code", code_in((56, 57, 66, 67))))

    if not hits:
        log("quiet day; no Discord post")
        sys.exit(0)

    content = (
        f"Good morning! Heads up — {join_en(hits)} today in {place}. "
        f"Take care out there. {link}"
    )
    if dry:
        print(content)
        sys.exit(0)

    if not os.path.isfile(webhook_file) or not os.access(webhook_file, os.R_OK):
        log("webhook file missing; skip Discord")
        sys.exit(0)
    try:
        url = open(webhook_file, encoding="utf-8").read().strip()
    except OSError:
        log("webhook file unreadable; skip Discord")
        sys.exit(0)
    if not url:
        log("webhook file empty; skip Discord")
        sys.exit(0)

    payload = json.dumps({"content": content}).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=payload,
        method="POST",
        headers={"Content-Type": "application/json", "User-Agent": "hearth-weather-alert"},
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            resp.read()
    except Exception:
        log("Discord post failed; skipping")
    sys.exit(0)


if __name__ == "__main__":
    main()
