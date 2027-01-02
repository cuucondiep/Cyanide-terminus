//
//  font_overwrite.h
//  Cyanide
//
//  Settings → Lara → Font Overwrite. Idea from lara by rooootdev: replace a
//  system font in memory (the file cache), so SpringBoard and apps loading it
//  after a respring get another font; the sealed system volume itself never
//  changes and a reboot brings the original back. lara makes its read-only
//  mapping of the font writable by patching the VM map entry's protection;
//  Cyanide instead maps the file's own VM object a second time, writable,
//  through the same path App Decrypt and RemoteCall use (vm_map_object_range).
//
//  Needs kernel access and an open SpringBoard session (the Lock Screen's
//  PosterBoard and chronod are restarted from there after a change); blocking,
//  run off-main.
//

#import <Foundation/Foundation.h>
#import <stdbool.h>

typedef NS_ENUM(NSInteger, FontOWTarget) {
    // The four targets shipped in 2.0.11 build 39 keep their old indexes so
    // existing markers and backups still match.
    FontOWTargetSystem,
    FontOWTargetItalic,
    FontOWTargetMono,
    FontOWTargetClock,      // the Lock Screen clock's styles
    FontOWTargetKeycaps,    // keyboard keycap glyphs
    FontOWTargetSFUIRounded,
    FontOWTargetSFCompact,
    FontOWTargetSFCompactRounded,
    FontOWTargetSFUISoft,
    FontOWTargetLockClock,
    FontOWTargetStatusBar,
    FontOWTargetKeycapsPad,
    FontOWTargetPhoneKeyCaps,
    FontOWTargetArial,
    FontOWTargetArialBold,
    FontOWTargetArialBoldItalic,
    FontOWTargetArialItalic,
    FontOWTargetArialRounded,
    FontOWTargetGeorgia,
    FontOWTargetGeorgiaBold,
    FontOWTargetGeorgiaBoldItalic,
    FontOWTargetGeorgiaItalic,
    FontOWTargetVerdana,
    FontOWTargetVerdanaBold,
    FontOWTargetVerdanaBoldItalic,
    FontOWTargetVerdanaItalic,
    FontOWTargetTrebuchet,
    FontOWTargetTrebuchetBold,
    FontOWTargetTrebuchetBoldItalic,
    FontOWTargetTrebuchetItalic,
    FontOWTargetCount,
};

typedef NS_ENUM(NSInteger, FontOWGroup) {
    FontOWGroupSystem,
    FontOWGroupLockScreen,
    FontOWGroupKeyboard,
    FontOWGroupStatusBar,
    FontOWGroupArial,
    FontOWGroupGeorgia,
    FontOWGroupVerdana,
    FontOWGroupTrebuchet,
    FontOWGroupCount,
};

NSString *fontow_target_title(FontOWTarget target);
NSString *fontow_target_path(FontOWTarget target);
// A stable, filesystem-safe key for a target, used by backups and markers.
NSString *fontow_target_identifier(FontOWTarget target);
FontOWGroup fontow_target_group(FontOWTarget target);
NSString *fontow_group_title(FontOWGroup group);
NSUInteger fontow_group_target_count(FontOWGroup group);
// Returns FontOWTargetCount for an out-of-range index.
FontOWTarget fontow_group_target_at(FontOWGroup group, NSUInteger index);
// Size of the system's file (the limit for a replacement), 0 if missing.
unsigned long long fontow_target_size(FontOWTarget target);

// Imported fonts (Documents/Fonts), newest first.
NSArray<NSString *> *fontow_imported_fonts(void);
// Copies a picked .ttf/.otf/.ttc into Documents/Fonts. Returns its path.
NSString *fontow_import(NSURL *url, NSString **errorOut);

// Replaced since the last reboot (so Restore has something to undo).
bool fontow_is_replaced(FontOWTarget target);

// The steps the user sees. Connecting happens in the caller, before the work.
typedef NS_ENUM(NSInteger, FontOWPhase) {
    FontOWPhaseConnect,
    FontOWPhasePrepare,
    FontOWPhaseWrite,
    FontOWPhaseDisconnect,   // written; the caller closes the session
};
typedef void (^FontOWProgress)(FontOWPhase phase, NSString *detail);

// Ends the processes `match` picks by name, from inside SpringBoard (needs its
// session; Cyanide may not signal them itself). launchd starts them again.
// How many were found and not ended, or -1 without a process list.
int fontow_end_processes(BOOL (^match)(NSString *name));

// `progress` is called on the calling thread.
// Writes `fontPath` over the target in the file cache. Backs the original up
// first (only while it's still the original, i.e. not replaced since boot).
bool fontow_apply(FontOWTarget target, NSString *fontPath, FontOWProgress progress, NSString **result);
// Writes the backed-up original back.
bool fontow_restore(FontOWTarget target, FontOWProgress progress, NSString **result);
