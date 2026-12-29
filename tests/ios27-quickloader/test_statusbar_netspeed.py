#!/usr/bin/env python3
"""Experimental status-bar network speed overlay exposed to QuickLoader.

The speed is measured in the Cyanide process with getifaddrs() and pushed to a
small dedicated SpringBoard overlay label on a 1-10s interval. It stays off
until a script calls sb_net_speed_enable(), pauses updates while the screen is
asleep, and has its own cleanup entry so the SpringBoard session is released
when disabled.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide"


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


def main():
    header = (SRC / "SettingsViewController.h").read_text(encoding="utf-8")
    assert "bool settings_statusbar_netspeed_enable(double intervalSeconds, double x, double y, double fontSize);" in header
    assert "bool settings_statusbar_netspeed_disable(void);" in header

    quick = (SRC / "tweaks/QuickLoader.m").read_text(encoding="utf-8")
    bridge = between(quick, 'context[@"sb_net_speed_enable"]', 'context[@"dz_zero_system_file_page"]')
    assert "settings_statusbar_netspeed_enable(intervalSeconds, px, py, size)" in bridge
    assert 'context[@"sb_net_speed_disable"]' in bridge
    assert "settings_statusbar_netspeed_disable()" in bridge
    assert "[SBSeconds] network speed requested" in bridge
    assert "38.0" not in bridge and "42.0" in bridge

    settings = (SRC / "SettingsViewController.m").read_text(encoding="utf-8")
    entry = between(settings, '{ kSettingsStatusBarNetSpeed, "Status Bar Net Speed"', "\n")
    assert entry.rstrip().endswith("YES, YES },"), entry
    assert "settings_request_netspeed_stop" in entry
    assert "settings_stop_netspeed_registered" in entry
    assert "settings_netspeed_running" in entry
    assert "kSettingsStatusBarNetSpeed" in between(
        settings, "static NSString * const kSettingsStatusBarNetSpeed", "\n")

    block = between(settings, "// Experimental QuickLoader network-speed overlay.",
                    "\nstatic void settings_start_statbar_live_loop(void)")
    assert "getifaddrs(&ifa)" in block
    assert "AF_LINK" in block
    assert "IFF_LOOPBACK" in block
    assert "ifi_ibytes" in block and "ifi_obytes" in block
    assert "initWithWindowScene:" in block
    assert "setWindowLevel:" in block
    assert "setUserInteractionEnabled:" in block
    assert "kNetSpeedOverlayTag" in block and "99424" in settings
    assert r"\u2193" in block and r"\u2191" in block
    assert "monospacedDigitSystemFontOfSize:weight:" in block
    assert "r_last_main_ok()" in block
    assert "settings_statbar_screen_awake()" in block
    assert "awake ? intervalUS : 3000000U" in block
    assert "__sync_lock_test_and_set(&g_netspeed_live_running, 1)" in block
    assert "__sync_lock_release(&g_netspeed_live_running)" in block
    assert "failures >= 3" in block
    assert "g_netspeed_interval_ms * 1000U" in block
    assert "isfinite(x)" in block and "isfinite(y)" in block and "isfinite(fontSize)" in block
    assert "settings_netspeed_apply_style_locked()" in block
    assert "g_springboard_rc_ready" in between(
        block, "bool settings_statusbar_netspeed_enable(", "\nbool settings_statusbar_netspeed_disable")
    assert "settings_netspeed_hide_overlay_locked()" in block
    assert 'setBool:NO forKey:kSettingsStatusBarNetSpeed' in block
    assert "settings_cleanup_entry_has_runtime_state" not in block

    print("PASS: experimental network speed overlay is opt-in and bounded")


if __name__ == "__main__":
    main()
