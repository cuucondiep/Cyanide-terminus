#!/usr/bin/env python3
"""Font Overwrite runs on iOS 27 again.

The kernel file-cache write is the technique lara-f2 uses to replace
SFUI.ttf; after a successful apply/restore SpringBoard label caches are
cleared and the font daemons restarted so new readers pick up the font.
"""
import collections
import plistlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide"


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


def main():
    avail = (SRC / "ios27_availability.m").read_text(encoding="utf-8")
    fn = between(avail, "NSString *ios27_unavailable_tool(NSString *tool)",
                 "return blocked[tool]")
    assert "lara(LaraToolFonts)" not in fn

    header = (SRC / "tweaks/font_overwrite.h").read_text(encoding="utf-8")
    font = (SRC / "tweaks/font_overwrite.m").read_text(encoding="utf-8")
    for needle in (
        "fontow_clear_springboard_label_caches",
        "/var/mobile/Library/Caches/MappedImageCache",
        "com.apple.springboard-ContentCache_",
        "com.apple.springboard-LegibilityCache_",
        "PosterLegibilityKit-",
        "terminus_sbx_escape",
        "proc_listpids(kFontOWProcAllPIDs",
        'strcasecmp(name, "fontd") == 0',
        'strcasecmp(name, "fontservicesd") == 0',
        'strcasecmp(name, "fontd2") == 0',
        "fontow_flush_font_caches();",
        "system_file_cache_write(",
        "FontOWTargetKeycaps",
        "/System/Library/Fonts/CoreUI/Keycaps.ttc",
        "fontow_clear_keyboard_caches",
        "/var/mobile/Library/Caches/com.apple.keyboards",
        '[f hasPrefix:@"Keycaps"]',
        "fontow_is_original_target_font(",
        # Unique backup and marker keys replace lastPathComponent for new targets.
        "fontow_unique_backup_path(FontOWTarget target)",
        "fontow_target_identifier(target)",
        "fontow_is_build39_target(FontOWTarget target)",
        "fontow_legacy_backup_path(FontOWTarget target)",
        "fontow_legacy_marker_key(FontOWTarget target)",
        # Original-family whitelist covers every bundled static family too.
        '[f hasPrefix:@"System Font"]',
        '[f hasPrefix:@"Arial"]',
        '[f hasPrefix:@"Georgia"]',
        '[f hasPrefix:@"Verdana"]',
        '[f hasPrefix:@"Trebuchet"]',
        '[f hasPrefix:@"LockClock"]',
    ):
        assert needle in font, f"missing in font_overwrite.m: {needle}"

    # Central target table: 30 unique targets, unique paths, grouped.
    table = between(font, "static const FontOWTargetInfo kFontOWTargets[] = {", "};")
    entries = re.findall(
        r'\{\s*(FontOWTarget\w+),\s*(FontOWGroup\w+),\s*"([^"]+)",\s*"([^"]+)",\s*"([^"]+)"\s*\}',
        table,
    )
    assert len(entries) == 30, len(entries)
    targets, groups, ids, titles, paths = zip(*entries)
    for label, values in (("target", targets), ("id", ids), ("title", titles), ("path", paths)):
        assert len(set(values)) == 30, f"duplicate {label}"
    enum_body = between(header, "typedef NS_ENUM(NSInteger, FontOWTarget) {", "};")
    enum_targets = set(re.findall(r"\b(FontOWTarget\w+),", enum_body)) - {"FontOWTargetCount"}
    assert set(targets) == enum_targets, (set(targets) ^ enum_targets)
    assert dict(collections.Counter(groups)) == {
        "FontOWGroupSystem": 7,
        "FontOWGroupLockScreen": 2,
        "FontOWGroupKeyboard": 3,
        "FontOWGroupStatusBar": 1,
        "FontOWGroupArial": 5,
        "FontOWGroupGeorgia": 4,
        "FontOWGroupVerdana": 4,
        "FontOWGroupTrebuchet": 4,
    }, collections.Counter(groups)
    by_path = set(paths)
    for expected in (
        "/System/Library/Fonts/Core/SFUI.ttf",
        "/System/Library/Fonts/Core/SFUIItalic.ttf",
        "/System/Library/Fonts/Core/SFUIMono.ttf",
        "/System/Library/Fonts/Core/ADTNumeric.ttc",
        "/System/Library/Fonts/CoreUI/Keycaps.ttc",
        "/System/Library/Fonts/Core/SFUIRounded.ttf",
        "/System/Library/Fonts/Core/SFCompact.ttf",
        "/System/Library/Fonts/Core/SFCompactRounded.ttf",
        "/System/Library/Fonts/CoreUI/SFUISoft.ttc",
        "/System/Library/Fonts/AppFonts/LockClock.ttf",
        "/System/Library/PrivateFrameworks/UIKitCore.framework/SFProRoundedStatusBar.ttf",
        "/System/Library/Fonts/CoreAddition/KeycapsPad.ttc",
        "/System/Library/Fonts/CoreAddition/PhoneKeyCaps.ttf",
        "/System/Library/Fonts/CoreAddition/Arial.ttf",
        "/System/Library/Fonts/CoreAddition/Georgia.ttf",
        "/System/Library/Fonts/CoreAddition/Verdana.ttf",
        "/System/Library/Fonts/CoreUI/TrebuchetMS.ttf",
    ):
        assert expected in by_path, f"missing target path {expected}"
    assert not any("/Fonts/Watch/" in p for p in paths), "Watch duplicate target"
    build39 = between(font, "static bool fontow_is_build39_target(FontOWTarget target)", "}")
    for target in ("FontOWTargetSystem", "FontOWTargetItalic", "FontOWTargetMono", "FontOWTargetClock"):
        assert target in build39
    assert "FontOWTargetKeycaps" not in build39
    unique_fn = between(font, "static NSString *fontow_unique_backup_path(FontOWTarget target)",
                        "static NSString *fontow_legacy_backup_path(")
    assert "fontow_target_identifier(target)" in unique_fn
    assert "lastPathComponent" not in unique_fn
    marker_fn = between(font, "static NSString *fontow_marker_key(FontOWTarget target)",
                        "static NSString *fontow_legacy_marker_key(")
    assert "fontow_target_identifier(target)" in marker_fn
    assert "lastPathComponent" not in marker_fn

    # UI is grouped by the same table and only offers targets that fit.
    lara = (SRC / "LaraViewController.m").read_text(encoding="utf-8")
    for needle in (
        "1 + FontOWGroupCount",
        "fontow_group_target_count((FontOWGroup)(section - 1))",
        "fontow_group_title((FontOWGroup)(section - 1))",
        "fontow_group_target_at((FontOWGroup)(indexPath.section - 1)",
        "CyanideLocalized(@\"Original — up to %@\")",
        "CyanideLocalized(@\"It doesn't fit any system font on this iOS version.\")",
    ):
        assert needle in lara, f"missing in LaraViewController.m: {needle}"

    # A collection source is paired face by face with a collection target,
    # not applied from face 0 to every face (the clock styles, keycap sets).
    patcher = (SRC / "tweaks/font_patcher.m").read_text(encoding="utf-8")
    for needle in (
        "static NSData *fp_face_table(NSData *font, uint32_t index, const char *wanted)",
        "static NSString *fp_face_name(NSData *font, uint32_t index, uint16_t nameID)",
        "static uint32_t fp_source_face_for(NSData *target, uint32_t targetIndex, NSData *source, uint32_t srcCount)",
        "uint32_t srcCount = fp_face_count(source);",
        "uint32_t si = collection ? fp_source_face_for(target, f, source, srcCount) : 0;",
        "sourceFaces[@(si)]",
        "Source font: empty font collection.",
    ):
        assert needle in patcher, f"missing in font_patcher.m: {needle}"
    pair_fn = between(patcher, "static uint32_t fp_source_face_for(", "BOOL fontpatch_needed")
    for needle in ("kNameIDs[] = { 4, 6, 3 }", "caseInsensitiveCompare",
                   "fp_face_name(target, targetIndex, kNameIDs[k])", "fp_face_name(source, s, 1)",
                   "targetIndex % srcCount"):
        assert needle in pair_fn, f"missing in fp_source_face_for: {needle}"
    # The first four enum values keep the indexes build 39 stored.
    first_four = between(header, "typedef NS_ENUM(NSInteger, FontOWTarget) {", "FontOWTargetKeycaps,")
    assert first_four.index("FontOWTargetSystem") < first_four.index("FontOWTargetItalic")
    assert first_four.index("FontOWTargetItalic") < first_four.index("FontOWTargetMono")
    assert first_four.index("FontOWTargetMono") < first_four.index("FontOWTargetClock")
    # The target picker lists fitting targets in the same grouped order.
    fitting_fn = between(lara, "NSMutableArray<NSNumber *> *fitting = [NSMutableArray array];", "if (!fitting.count)")
    assert "for (FontOWGroup g = 0; g < FontOWGroupCount; g++)" in fitting_fn
    assert "fontow_group_target_at(g, i)" in fitting_fn

    # The new visible strings have zh-Hans and Vietnamese translations.
    zh = plistlib.loads((SRC / "Localization-zh-Hans.plist").read_bytes())["strings"]
    vi = plistlib.loads((SRC / "CyanideLocalizationOverlay-vi.plist").read_bytes())["strings"]
    for key in ("Lock Screen", "Keyboard", "Original — up to %@",
                "It doesn't fit any system font on this iOS version."):
        assert key in zh and zh[key] != key, f"missing Chinese: {key}"
        assert key in vi and vi[key] != key, f"missing Vietnamese: {key}"
    for key in ("Italic", "Monospaced", "Original"):
        assert key in vi and vi[key] != key, f"missing Vietnamese: {key}"
    # The file-cache writer moved to utils/system_file_cache.m and keeps the
    # fork's task_self() fix (no procmgr_identity_for_pid / KSAFE snapshot).
    cache = (SRC / "utils/system_file_cache.m").read_text(encoding="utf-8")
    for needle in (
        "task_self();",
        "task_get_vm_map(task)",
    ):
        assert needle in cache, f"missing in system_file_cache.m: {needle}"
    assert "procmgr_identity_for_pid(" not in cache
    restart_fn = between(font, "static void fontow_restart_font_users(void)", "static void fontow_clear_springboard_label_caches(")
    assert "procmgr_list(" not in restart_fn
    apply_fn = between(font, "bool fontow_apply(", "bool fontow_restore(")
    restore_fn = font[font.index("bool fontow_restore("):]
    assert apply_fn.count("fontow_flush_font_caches();") == 1
    assert restore_fn.count("fontow_flush_font_caches();") == 1
    assert "fontow_restart_font_users();" not in apply_fn.split("fontow_flush_font_caches();")[1]
    assert "fontow_restart_font_users();" not in restore_fn.split("fontow_flush_font_caches();")[1]

    print("PASS: Font Overwrite is enabled on iOS 27 and flushes font caches")


if __name__ == "__main__":
    main()
