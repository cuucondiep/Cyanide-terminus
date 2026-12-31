#!/usr/bin/env python3
"""Stability-first mode on iPhone16,2 / iOS 27.0.1 (24A446).

On that model/build the live tweaks and Cylinder are not confirmed yet, so
stability-first mode (default ON there) keeps them out of the lists and skips
them when applying. QuickLoader, RepoTweaks, Font Overwrite, Vietnam Flag
Overlay and the one-time changes stay available, and the mode can be turned
off in Launch Options to test the held-back features.
"""
import pathlib
import plistlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"


def text(rel):
    return (CY / rel).read_text(encoding="utf-8", errors="replace")


def body(src, signature):
    start = src.index("\n" + signature)
    return src[start:src.index("\n}\n", start)]


bad = 0


def check(ok, what):
    global bad
    print(("ok   " if ok else "FAIL ") + what)
    bad += not ok


avail = text("ios27_availability.m")
avail_h = text("ios27_availability.h")
settings = text("SettingsViewController.m")
settings_h = text("SettingsViewController.h")

check("BOOL ios27_stability_target(void);" in avail_h and
      "BOOL ios27_stability_first(void);" in avail_h,
      "stability mode helpers are declared")

target = body(avail, "BOOL ios27_stability_target(void)")
check('"hw.machine"' in target and '"kern.osversion"' in target and
      '"iPhone16,2"' in target and '"24A446"' in target,
      "stability target is iPhone16,2 on 24A446 only")
check("ios27_applies()" in target,
      "stability target also requires iOS 27")
first = body(avail, "BOOL ios27_stability_first(void)")
check("ios27_stability_target()" in first and
      "kSettingsStabilityFirst" in first and "return YES" in first,
      "stability-first defaults to ON on the target")

holds = body(avail, "static BOOL ios27_stability_holds_key(NSString *enabledKey)")
for key in (
    "kSettingsStatBarEnabled",
    "kSettingsNSBarEnabled",
    "kSettingsNiceBarLiteEnabled",
    "kSettingsAxonLiteEnabled",
    "kSettingsGravityLiteEnabled",
    "kSettingsThemerEnabled",
    "kSettingsSnowBoardLiteEnabled",
    "kSettingsLiveWPEnabled",
    "kSettingsStageStripEnabled",
    "kSettingsCylinderEnabled",
):
    check(key in holds, f"stability-first holds {key}")
check("kSettingsQuickLoaderEnabled" not in holds and
      "kSettingsRepoTweaksEnabled" not in holds,
      "stability-first keeps QuickLoader and RepoTweaks")

unavailable = body(avail, "NSString *ios27_unavailable_key(NSString *enabledKey)")
check("ios27_stability_first()" in unavailable and
      "ios27_stability_holds_key(enabledKey)" in unavailable and
      "return kStable" in unavailable,
      "held-back keys report the kStable reason")
check('static NSString * const kStable' in avail,
      "kStable reason constant exists")
for name in ("key(NSString *enabledKey)", "section(NSInteger settingsSection)"):
    fn = body(avail, "BOOL ios27_removed_" + name)
    check("[reason isEqualToString:kStable]" in fn,
          f"ios27_removed_{name} hides kStable items")
sections = body(avail, "NSString *ios27_unavailable_section(NSInteger settingsSection)")
check("case SectionCylinder:        return ios27_unavailable_key(kSettingsCylinderEnabled);" in sections,
      "Cylinder section follows the stability-held key")

check("extern NSString * const kSettingsStabilityFirst;" in settings_h,
      "kSettingsStabilityFirst is shared")
check('NSString * const kSettingsStabilityFirst = @"StabilityFirst";' in settings,
      "kSettingsStabilityFirst key is defined")
defaults = body(settings, "void settings_register_defaults(void)")
check("kSettingsStabilityFirst:     @(ios27_stability_target())" in defaults,
      "defaults register stability-first as ON only on the target")
rows = body(settings, "- (NSArray<NSDictionary *> *)launchRows")
check("if (ios27_stability_target())" in rows and
      '"key": kSettingsStabilityFirst' in rows and
      '"title": @"Stability-first mode"' in rows,
      "Launch Options shows the switch only on the target")
for feature in ("QuickLoader", "RepoTweaks", "Font Overwrite",
                "Vietnam Flag Overlay", "one-time changes"):
    check(feature in rows, f"stability row mentions {feature} stays available")
toggle = body(settings, "- (void)toggleChanged:(UISwitch *)sender")
check("kSettingsStabilityFirst" in toggle and
      "kSettingsStabilityDidChangeNotification" in toggle and
      "return;" in toggle,
      "toggling stability-first refreshes lists without a live apply")
check("selector:@selector(stabilityModeDidChange:)" in settings and
      "name:kSettingsStabilityDidChangeNotification" in settings,
      "Settings screens reload when stability-first changes")

title = "Stability-first mode"
subtitle = ("Keeps live tweaks not yet confirmed on this device turned off until you switch it off here. "
            "QuickLoader, RepoTweaks, Font Overwrite, Vietnam Flag Overlay and one-time changes keep working.")
reason = ("Turned off by Stability-first mode on this device. "
          "Switch it off in Settings > Launch Options to use this feature.")

zh = plistlib.loads((CY / "Localization-zh-Hans.plist").read_bytes())["strings"]
vi_base = plistlib.loads((CY / "Localization-vi.plist").read_bytes())["strings"]
vi = plistlib.loads((CY / "CyanideLocalizationOverlay-vi.plist").read_bytes())["strings"]
for key, label in ((title, "title"), (subtitle, "subtitle"), (reason, "reason")):
    check(key in zh and zh[key] != key, f"Chinese translation for the stability {label}")
    check(key in vi and key not in vi_base and vi[key] != key,
          f"Vietnamese overlays the stability {label}")

if bad:
    raise SystemExit(f"{bad} stability-first check(s) failed")
print("PASS: stability-first mode")
