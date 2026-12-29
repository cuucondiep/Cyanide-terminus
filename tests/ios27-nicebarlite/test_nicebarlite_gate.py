#!/usr/bin/env python3
"""NiceBar Lite is the first fork-enabled live tweak on iOS 27.

It uses the existing SpringBoard Duo session and Keep Alive live loop. Keep
it unblocked while the other live tweaks remain guarded until they are tested.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide"


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


def main():
    avail = (SRC / "ios27_availability.m").read_text(encoding="utf-8")
    blocked = between(avail, "blocked = @{", "return blocked[enabledKey];")
    assert "kSettingsNiceBarLiteEnabled" not in blocked
    assert "kSettingsStatBarEnabled:         kLive" in blocked
    assert "kSettingsAxonLiteEnabled:        kLive" in blocked
    assert "kSettingsCarPlayWithoutSiriEnabled: kProcess" in blocked

    settings = (SRC / "SettingsViewController.m").read_text(encoding="utf-8")
    loop = between(settings, "static void settings_start_nicebarlite_live_loop(void)",
                   "\nstatic void settings_apply_nicebarlite_once_async")
    assert "ios27_unavailable_key(kSettingsNiceBarLiteEnabled)" in loop
    assert "settings_apply_nicebarlite_from_defaults_locked(d)" in loop
    apply = between(settings, "static bool settings_apply_nicebarlite_from_defaults_locked",
                    "\nstatic void settings_nicebar_schedule_apply_after_weather_update")
    assert "nicebarlite_apply_in_session(" in apply

    print("PASS: NiceBar Lite is unblocked on iOS 27; other live tweaks remain gated")


if __name__ == "__main__":
    main()
