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
    assert '"vi_VN"' in helper
    assert '"STUIStatusBarStringView"' in helper
    assert '"UILabel"' in helper and "quickloader_find_any_clock_view" in helper
    assert "clock frame=%.1f,%.1f %.1fx%.1f" in helper
    assert "clock text='%s'" in helper
    assert 'setNumberOfLines:' in helper
    assert 'setTextAlignment:' in helper
    assert 'setLineBreakMode:' in helper
    assert 'setAdjustsFontSizeToFitWidth:' in helper
    assert '"superview"' in helper
    assert 'setClipsToBounds:' in helper
    assert 'r_responds_main(clockView, "setNumberOfLines:")' in helper
    assert "quickloader_schedule_clock_reapply" in helper
    assert "r_invocation_retained(target, selName, arg, argSize)" in helper
    assert 'r_schedule_repeating_main(inv, "invoke", interval)' in helper
    assert "quickloader_schedule_repeating_invocation(clockView, \"setNumberOfLines:\"" in helper
    assert "quickloader_schedule_repeating_invocation(clockView, \"setFont:\"" in helper
    assert "quickloader_schedule_repeating_invocation(clockView, \"setFrame:\"" in helper
    assert "date reapply timers=%d/6 scheduled" in helper
    assert '"statusBarStateAggregator"' in helper
    assert '"SBStatusBarStateAggregator"' in helper
    assert '"_updateTimeItems"' in helper
    assert "r_schedule_repeating_main(aggregator, \"_updateTimeItems\", 1.0)" in helper
    assert "return @(quickloader_statusbar_seconds_enable());" in quick
    assert 'context[@"sb_clock_enable"]' in quick
    assert "quickloader_statusbar_clock_enable(showSeconds, withDate)" in quick

    print("PASS: native status bar seconds helper schedules one SpringBoard timer")


if __name__ == "__main__":
    main()
