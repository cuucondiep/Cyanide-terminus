#!/usr/bin/env python3
"""QuickLoader on iOS 27 runs local and repo scripts once in safe mode.

Timers stay disabled and the SpringBoard session closes after Run so custom JS
cannot pin a live loop / Keep Alive session on iOS 27. Repo packages are
allowed through the same one-shot path; their timers still stay disabled.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide"


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


def main():
    avail = (SRC / "ios27_availability.m").read_text(encoding="utf-8")
    gate = between(avail, "NSString *ios27_unavailable_key(NSString *enabledKey)",
                   "NSString *ios27_unavailable_section")
    unsupported = between(gate, "if (ios27_live_tweaks_removed() || !TerminusDuoLiveSessionSupported()) {",
                          "map[kSettingsSBToolsWithTweaks]")
    assert "kSettingsQuickLoaderEnabled" in unsupported
    assert "kSettingsRepoTweaksEnabled" in unsupported
    # Retired live tweaks (StatBar and others) are hidden unconditionally
    # through ios27_retired_keys(), outside the live-session gate.
    assert "ios27_retired_keys()" in unsupported
    # On Duo hosts with the main-run-loop pump (including iPhone16,2) the
    # upstream live-tweak gate allows these keys; QuickLoader's own iOS 27
    # safe mode below still keeps custom scripts one-shot and timer-free.
    assert "map[kSettingsQuickLoaderEnabled] = kLive" not in gate
    assert "map[kSettingsRepoTweaksEnabled] = kLive" not in gate

    quick = (SRC / "tweaks/QuickLoader.m").read_text(encoding="utf-8")
    assert "quickloader_ios27_safe_mode" in quick
    assert "Timers are disabled in iOS 27 safe mode" in quick
    interval = between(quick, 'context[@"setInterval"] = ^JSValue*(JSValue *func, JSValue *delay) {',
                       'int tId = quickloader_next_timer_id(runGeneration);')
    assert "quickloader_ios27_safe_mode()" in interval
    timeout = between(quick, 'context[@"setTimeout"] = ^JSValue*(JSValue *func, JSValue *delay) {',
                      'int tId = quickloader_next_timer_id(runGeneration);')
    assert "quickloader_ios27_safe_mode()" in timeout
    apply_fn = between(quick, "bool quickloader_apply_in_session() {", "// Javascript interpreter engine")
    assert "quickloader_stop_in_session();" in apply_fn
    assert "only runs a local .js file" not in apply_fn
    assert "repo tweaks stay disabled" not in apply_fn
    repo_branch = between(apply_fn, "if (hasRepoPackage) {", "} else {")
    assert "quickloader_ios27_safe_mode()" not in repo_branch
    assert "quickloader_refresh_active_repo_tweak()" in repo_branch

    settings = (SRC / "SettingsViewController.m").read_text(encoding="utf-8")
    entry = between(settings, '{ kSettingsQuickLoaderEnabled, "QuickLoader"', "\n")
    assert entry.rstrip().endswith("NO, NO },"), entry

    catalog = (SRC / "installer/PackageCatalog.m").read_text(encoding="utf-8")
    assert "ios27_unavailable_key(kSettingsRepoTweaksEnabled) ?:" in catalog

    print("PASS: QuickLoader iOS 27 one-shot safe mode allows local and repo scripts; timers stay blocked")


if __name__ == "__main__":
    main()
