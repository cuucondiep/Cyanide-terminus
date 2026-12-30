#!/usr/bin/env python3
"""Font Overwrite runs on iOS 27 again.

The kernel file-cache write is the technique lara-f2 uses to replace
SFUI.ttf; after a successful apply/restore SpringBoard label caches are
cleared and the font daemons restarted so new readers pick up the font.
"""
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
    ):
        assert needle in font, f"missing in font_overwrite.m: {needle}"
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
