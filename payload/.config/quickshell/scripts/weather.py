#!/usr/bin/env python3
"""Weather for the Quickshell desktop widgets.

No API keys: location comes from ipinfo.io (cached for a day) and the
forecast from open-meteo.com.  Prints one line of JSON for QML.
"""

import bisect
import datetime as dt
import json
import os
import sys
import time
import urllib.parse
import urllib.request

HOME = os.path.expanduser("~")
CACHE_DIR = os.path.join(HOME, ".cache", "quickshell")
WEATHER_CACHE = os.path.join(CACHE_DIR, "weather.json")
LOCATION_CACHE = os.path.join(CACHE_DIR, "weather-location.json")

DEFAULT_LOCATION = {
    "city": "Москва",
    "lat": 55.7558,
    "lon": 37.6173,
}

DESCRIPTIONS = {
    0: "Ясно",
    1: "Преимущественно ясно",
    2: "Переменная облачность",
    3: "Пасмурно",
    45: "Туман",
    48: "Изморозь",
    51: "Слабая морось",
    53: "Морось",
    55: "Сильная морось",
    56: "Ледяная морось",
    57: "Сильная ледяная морось",
    61: "Небольшой дождь",
    63: "Дождь",
    65: "Сильный дождь",
    66: "Ледяной дождь",
    67: "Сильный ледяной дождь",
    71: "Небольшой снег",
    73: "Снег",
    75: "Сильный снег",
    77: "Снежные зёрна",
    80: "Небольшой ливень",
    81: "Ливень",
    82: "Сильный ливень",
    85: "Небольшой снегопад",
    86: "Сильный снегопад",
    95: "Гроза",
    96: "Гроза с градом",
    99: "Сильная гроза с градом",
}


def load_json(path):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except Exception:
        return None


def save_json(path, data):
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False)
        os.replace(tmp, path)
    except Exception:
        pass


def fetch_json(url, timeout=8):
    request = urllib.request.Request(
        url,
        headers={"User-Agent": "quickshell-desktop-weather/1.0"},
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.load(response)


def location():
    cached = load_json(LOCATION_CACHE)
    if cached and time.time() - cached.get("ts", 0) < 86400:
        if cached.get("lat") is not None and cached.get("lon") is not None:
            return cached

    try:
        info = fetch_json("https://ipinfo.io/json", timeout=6)
        lat, lon = str(info.get("loc", "")).split(",")
        loc = {
            "city": info.get("city") or DEFAULT_LOCATION["city"],
            "lat": float(lat),
            "lon": float(lon),
            "ts": time.time(),
        }
        save_json(LOCATION_CACHE, loc)
        return loc
    except Exception:
        result = dict(DEFAULT_LOCATION)
        result["ts"] = time.time()
        return result


def kind_for(code):
    if code in (0, 1):
        return "sun"
    if code == 2:
        return "sun-cloud"
    if code == 3:
        return "cloud"
    if code in (45, 48):
        return "fog"
    if code in (51, 53, 55, 56, 57):
        return "drizzle"
    if code in (61, 63, 65, 66, 67, 80, 81, 82):
        return "rain"
    if code in (71, 73, 75, 77, 85, 86):
        return "snow"
    if code in (95, 96, 99):
        return "storm"
    return "cloud"


def describe(code):
    return DESCRIPTIONS.get(code, "Облачно")


def build_weather():
    loc = location()
    query = urllib.parse.urlencode(
        {
            "latitude": loc["lat"],
            "longitude": loc["lon"],
            "current": "temperature_2m,relative_humidity_2m,apparent_temperature,weather_code",
            "hourly": "temperature_2m,weather_code,precipitation_probability",
            "daily": "temperature_2m_max,temperature_2m_min",
            "timezone": "auto",
            "forecast_days": "2",
        }
    )
    data = fetch_json("https://api.open-meteo.com/v1/forecast?" + query, timeout=10)

    current = data.get("current") or {}
    code = int(current.get("weather_code") or 0)
    daily = data.get("daily") or {}
    highs = daily.get("temperature_2m_max") or [None]
    lows = daily.get("temperature_2m_min") or [None]

    hourly = data.get("hourly") or {}
    times_raw = hourly.get("time") or []
    temps = hourly.get("temperature_2m") or []
    codes = hourly.get("weather_code") or []
    precip = hourly.get("precipitation_probability") or []

    times = []
    for stamp in times_raw:
        try:
            times.append(dt.datetime.fromisoformat(stamp))
        except ValueError:
            times.append(None)

    now = dt.datetime.now().replace(minute=0, second=0, microsecond=0)
    valid_times = [t if t is not None else dt.datetime.max for t in times]
    start = bisect.bisect_left(valid_times, now)
    if start >= len(times):
        start = 0

    hours = []
    # Current hour, then every third hour: matches the reference card.
    for step in range(6):
        index = start + step * 3
        if index >= len(times):
            break
        hour_code = int(codes[index] or 0) if index < len(codes) else 0
        hours.append(
            {
                "time": "Сейчас" if step == 0 else times[index].strftime("%H:%M"),
                "temp": temps[index] if index < len(temps) else None,
                "code": hour_code,
                "kind": kind_for(hour_code),
                "precip": precip[index] if index < len(precip) else None,
            }
        )

    result = {
        "city": loc.get("city") or "Москва",
        "updated": time.time(),
        "current": {
            "temp": current.get("temperature_2m"),
            "feels": current.get("apparent_temperature"),
            "humidity": current.get("relative_humidity_2m"),
            "code": code,
            "kind": kind_for(code),
            "description": describe(code),
        },
        "today": {
            "max": highs[0] if highs else None,
            "min": lows[0] if lows else None,
        },
        "hourly": hours,
    }
    save_json(WEATHER_CACHE, result)
    return result


def main():
    try:
        result = build_weather()
        print(json.dumps(result, ensure_ascii=False))
    except Exception as exc:
        cached = load_json(WEATHER_CACHE)
        if cached and cached.get("current"):
            cached["stale"] = True
            print(json.dumps(cached, ensure_ascii=False))
        else:
            print(
                json.dumps(
                    {
                        "error": str(exc),
                        "city": DEFAULT_LOCATION["city"],
                        "current": None,
                        "today": {"max": None, "min": None},
                        "hourly": [],
                    },
                    ensure_ascii=False,
                )
            )


if __name__ == "__main__":
    main()
