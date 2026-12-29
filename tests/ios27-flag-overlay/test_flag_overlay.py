#!/usr/bin/env python3
"""The one-time Vietnam Flag Overlay stays wired to a 50x50 sprite.

It reuses the upstream SpringBoard overlay path (Duo RemoteCall) and is only
exposed as a manual One-Time Changes action. It must not add a timer or a
persistent session, and the bundled 50x50 PNG must be loaded at 1x so it is
50x50 points.
"""
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"
bad = 0


def check(ok, what):
    global bad
    print(("ok   " if ok else "FAIL ") + what)
    bad += not ok


def text(rel):
    return (CY / rel).read_text(encoding="utf8", errors="replace")


# Bundled sprite: 50x50, 8-bit RGBA.
sprite = CY / "revealer_squircle.png"
check(sprite.is_file(), "Cyanide/revealer_squircle.png is bundled")
if sprite.is_file():
    data = sprite.read_bytes()
    ok = data[:8] == b"\x89PNG\r\n\x1a\n"
    w = h = depth = color = 0
    if ok:
        i = 8
        while i + 12 <= len(data):
            length = struct.unpack(">I", data[i:i + 4])[0]
            kind = data[i + 4:i + 8]
            if kind == b"IHDR":
                w, h, depth, color = struct.unpack(">IIBB", data[i + 8:i + 18])
                break
            i += 12 + length
    check(ok and (w, h, depth, color) == (50, 50, 8, 6),
          "overlay sprite is a 50x50 RGBA PNG")

duo = text("terminus/sources/krw/duo_milestone.m")
legacy = text("kexploit/terminus_a13_legacy.m")
check("revealer_squircle" in duo and "revealer_squircle" in legacy,
      "both overlay paths load revealer_squircle")
scale_marker = duo.index('@"image-scale"')
duo_scale = duo[scale_marker - 500:scale_marker + 300]
check("arguments[0] = 1;" in duo_scale,
      "Duo overlay loads the 50x50 PNG at 1x")
legacy_scale = legacy[legacy.index("imageWithCGImage:scale:orientation:") - 400:
                      legacy.index("imageWithCGImage:scale:orientation:")]
check("difftimeFn, (uint64_t[]){1, 0}" in legacy_scale,
      "legacy overlay loads the 50x50 PNG at 1x")

header = text("kexploit/terminus_duo_selftest.h")
impl = text("kexploit/terminus_duo_selftest.m")
check("TerminusDuoFlagOverlay(" in header and "TerminusDuoFlagOverlay(" in impl,
      "TerminusDuoFlagOverlay is declared and implemented")
overlay_call = impl[impl.index("BOOL TerminusDuoFlagOverlay("):
                    impl.index("BOOL TerminusDuoGeneralSelfTest(")]
check("TerminusDuoRunRemoteCall(YES, NO, NO, NULL, errorOut)" in overlay_call,
      "flag overlay uses the one-shot Duo RemoteCall path")
check("krw_duo_remote_call(" in impl and "NSTimer" not in overlay_call and
      "dispatch_after" not in overlay_call,
      "overlay path adds no timer or delayed loop")

settings_h = text("SettingsViewController.h")
enum_body = settings_h[settings_h.index("typedef NS_ENUM(NSInteger, SettingsSection)"):
                       settings_h.index("SectionCount")]
check("SectionFlagOverlay," in enum_body,
      "SectionFlagOverlay is appended before SectionCount")

settings = text("SettingsViewController.m")
check("flagOverlayRows" in settings and
      'SectionFlagOverlay: return self.flagOverlayRows;' in settings,
      "settings section has a row provider")
check('@"title": @"Vietnam Flag Overlay"' in settings and
      '@"section": @(SectionFlagOverlay)' in settings,
      "Vietnam Flag Overlay appears in One-Time Changes")
check('@"title": @"Show Flag Overlay"' in settings,
      "one manual action is exposed")
handler = settings[settings.index("if (indexPath.section == SectionFlagOverlay)"):]
handler = handler[:handler.index("\n    }", handler.index("return;")) + 6]
check("settings_ensure_explicit_krw_async" in handler and
      "runOneShotTweakNamed" in handler and
      "TerminusDuoFlagOverlay(&flagError)" in handler,
      "tap uses explicit kernel gate plus the one-shot runner")
check("promptsForRespring:NO" in handler,
      "overlay does not force a respring prompt")
check("TerminusDuoSessionUsedUp()" in handler and
      "enable Vietnam Flag Overlay in Settings > QuickLoader" in handler,
      "same-session fallback explains the QuickLoader companion option")

ql = text("tweaks/QuickLoader.m")
ql_h = text("tweaks/QuickLoader.h")
check("kQuickLoaderVietnamFlagEnabledKey" in ql_h and
      'kQuickLoaderVietnamFlagEnabledKey = @"QuickLoaderVietnamFlagEnabled"' in ql,
      "QuickLoader flag preference key is shared")
check("static bool quickloader_vietnam_flag_overlay(void)" in ql and
      '"CABasicAnimation"' in ql and '"revealer_squircle"' in ql,
      "QuickLoader can build the flag overlay from the open session")
flag_fn = ql[ql.index("static bool quickloader_vietnam_flag_overlay(void)"):
             ql.index("// Session init with auto-load default settings")]
check("NSTimer" not in flag_fn and "dispatch_source" not in flag_fn and
      "r_schedule_repeating" not in flag_fn,
      "QuickLoader flag overlay adds no timer or repeating helper")
check('context[@"sb_flag_enable"]' in ql and
      "quickloader_vietnam_flag_overlay()" in ql[ql.index('context[@"sb_flag_enable"]'):],
      "sb_flag_enable() JS helper is exposed")
apply_fn = ql[ql.index("bool quickloader_apply_in_session()"):]
check("[d boolForKey:kQuickLoaderVietnamFlagEnabledKey]" in apply_fn and
      "quickloader_vietnam_flag_overlay()" in apply_fn,
      "QuickLoader companion installs with the selected script")
check('@"kind": @"ql-vnflag"' in settings and
      'isEqualToString:@"ql-vnflag"' in settings and
      "forKey:kQuickLoaderVietnamFlagEnabledKey" in settings,
      "QuickLoader settings has a persistent flag switch")

sys.exit(bool(bad))
