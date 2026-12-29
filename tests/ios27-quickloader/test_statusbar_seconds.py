#!/usr/bin/env python3
"""Native fork helper: status bar seconds via a SpringBoard-side NSTimer.

The timer is created inside SpringBoard with NSInvocation + NSTimer and calls
_updateTimeItems every second, so Cyanide can close its RemoteCall session
right after Run (no Keep Alive/live loop).
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TWEAKS = ROOT / "Cyanide/tweaks"


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


def main():
    header = (TWEAKS / "remote_objc.h").read_text(encoding="utf-8")
    assert "r_schedule_repeating_main(" in header
    impl = (TWEAKS / "remote_objc.m").read_text(encoding="utf-8")
    fn = between(impl, "uint64_t r_schedule_repeating_main(", "\nuint64_t r_perform_main(")
    assert "scheduledTimerWithTimeInterval:invocation:repeats:" in fn
    assert "timerWithTimeInterval" not in fn.replace(
        "scheduledTimerWithTimeInterval:invocation:repeats:", "")
    assert "numArgs != 2" in fn

    quick = (TWEAKS / "QuickLoader.m").read_text(encoding="utf-8")
    assert "sb_seconds_enable" in quick
    helper = between(quick, "static bool gQuickLoaderStatusBarSecondsScheduled = false;",
                     "\nstatic bool quickloader_statusbar_seconds_enable(void)")
    assert "_timeItemDateFormatter" in helper
    assert "_shortTimeItemDateFormatter" in helper
    assert '"HH:mm:ss"' in helper and '"h:mm:ss"' in helper
    assert "EEEE d/M" in helper
    assert 'snprintf(nativeFormat, sizeof(nativeFormat), "%s\\nEEEE d/M", timeFormat)' in helper
    assert "if (withDate && nativeDateMode)" in helper
    assert "setNumberOfLines:\", 2" in helper
    assert 'r_responds_main(clockView, "sizeToFit")' in helper
    assert "native parent depth=%d" in helper
    assert "native clock frame=" in helper
    assert "native date layout=%s" in helper
    assert "150.0" not in helper and "38.0" not in helper
    assert "if (clips)" not in helper
    assert '"vi_VN"' in helper
    assert '"STUIStatusBarStringView"' in helper
    assert '"UILabel"' in helper and "quickloader_find_any_clock_view" in helper
    assert "kQuickLoaderDateOverlayTag = 99426" in helper
    assert "quickloader_statusbar_date_overlay" in helper
    assert "initWithWindowScene:" in helper
    assert "setWindowLevel:" in helper
    assert "kQuickLoaderDateWindowLevel = 999999.0" in helper
    assert "systemFontOfSize:weight:" in helper
    assert '"setShadowColor:", 0,' in helper and "setShadowOffset:" not in helper
    assert "convertRect:toView:" in helper
    assert "clockPlausible" in helper
    assert "baseRect = clockPlausible ? clockFrame" in helper
    assert "xOffset" in helper and "yOffset" in helper
    assert "colorMode == 1" in helper and "colorMode == 2" in helper
    assert "colorMode == 5" in helper and "colorMode > 5" in helper
    assert "differenceBlendMode" in helper
    assert "quickloader_set_date_blend" in helper
    assert "kQuickLoaderDateEffectTag = 99427" in helper
    assert '"UIVisualEffectView"' in helper and '"_UICustomBlurEffect"' in helper
    assert "quickloader_apply_date_backdrop" in helper
    assert '"setBlurRadius:"' in helper and '"setColorTintAlpha:"' in helper
    assert "quickloader_clear_date_effects(overlayWin)" in helper
    assert "quickloader_clear_date_effects(label)" in helper
    assert "float opacity = 0.0f" in helper
    assert "colorMode == 0 || colorMode == 3" in helper
    assert '"labelColor"' in helper
    assert 'r_msg2_main(clockView, "textColor"' in helper
    assert "safeAreaInsets" in helper
    assert "viewWithTag:" in helper
    assert '"addSubview:"' in helper
    assert "date overlay %s" in helper
    assert "backdrop=%d/%d" in helper
    assert 'r_invoke_after_delay(label, "setText:"' in helper
    assert "date overlay daily updates scheduled=%d" in helper
    assert "date overlay=%s" in helper
    assert 'setNumberOfLines:' in helper
    assert 'setTextAlignment:' in helper
    assert 'setClipsToBounds:' in helper
    assert '"statusBarStateAggregator"' in helper
    assert '"SBStatusBarStateAggregator"' in helper
    assert '"_updateTimeItems"' in helper
    assert "r_schedule_repeating_main(aggregator, \"_updateTimeItems\", 1.0)" in helper
    assert "return @(quickloader_statusbar_seconds_enable());" in quick
    assert 'context[@"sb_clock_enable"]' in quick
    assert "quickloader_statusbar_clock_enable(showSeconds, withDate, fontSize," in quick
    assert "xOffset, yOffset, colorMode, nativeDateMode" in quick
    assert "nativeDateValue" in quick
    assert "dateFontSize" in quick and "colorModeValue" in quick

    print("PASS: native status bar seconds helper schedules one SpringBoard timer")


if __name__ == "__main__":
    main()
