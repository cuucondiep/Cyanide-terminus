//
//  font_overwrite.m
//  Cyanide
//
//  See font_overwrite.h; the writing itself is in utils/system_file_cache.m.
//

#import "font_overwrite.h"
#import "font_patcher.h"
#import "remote_objc.h"
#import <signal.h>
#import "../LogTextView.h"
#import "../TaskRop/RemoteCall.h"
#import "../kexploit/kernel_session.h"
#import "../kexploit/terminus_sbx.h"
#import "../utils/system_file_cache.h"
#import <strings.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <unistd.h>

#pragma mark - Targets and files

// One table keeps the title, path, group and unique key of every target in
// one place. The unique key is what backups and "replaced since boot" markers
// use, so two files with the same name (e.g. Core/SFCompact.ttf and
// Watch/SFCompact.ttf) can never overwrite each other's backup.
typedef struct {
    FontOWTarget target;
    FontOWGroup group;
    const char *identifier;
    const char *title;
    const char *path;
} FontOWTargetInfo;

static const FontOWTargetInfo kFontOWTargets[] = {
    { FontOWTargetSystem, FontOWGroupSystem, "system", "System Font", "/System/Library/Fonts/Core/SFUI.ttf" },
    { FontOWTargetItalic, FontOWGroupSystem, "italic", "Italic", "/System/Library/Fonts/Core/SFUIItalic.ttf" },
    { FontOWTargetMono, FontOWGroupSystem, "mono", "Monospaced", "/System/Library/Fonts/Core/SFUIMono.ttf" },
    { FontOWTargetClock, FontOWGroupLockScreen, "clock", "Lock Screen Clock", "/System/Library/Fonts/Core/ADTNumeric.ttc" },
    { FontOWTargetKeycaps, FontOWGroupKeyboard, "keycaps", "Keycaps", "/System/Library/Fonts/CoreUI/Keycaps.ttc" },
    { FontOWTargetSFUIRounded, FontOWGroupSystem, "sfui-rounded", "SF UI Rounded", "/System/Library/Fonts/Core/SFUIRounded.ttf" },
    { FontOWTargetSFCompact, FontOWGroupSystem, "sf-compact", "SF Compact", "/System/Library/Fonts/Core/SFCompact.ttf" },
    { FontOWTargetSFCompactRounded, FontOWGroupSystem, "sf-compact-rounded", "SF Compact Rounded", "/System/Library/Fonts/Core/SFCompactRounded.ttf" },
    { FontOWTargetSFUISoft, FontOWGroupSystem, "sfui-soft", "SF UI Soft", "/System/Library/Fonts/CoreUI/SFUISoft.ttc" },
    { FontOWTargetLockClock, FontOWGroupLockScreen, "lockclock", "LockClock", "/System/Library/Fonts/AppFonts/LockClock.ttf" },
    { FontOWTargetStatusBar, FontOWGroupStatusBar, "status-bar", "Status Bar", "/System/Library/PrivateFrameworks/UIKitCore.framework/SFProRoundedStatusBar.ttf" },
    { FontOWTargetKeycapsPad, FontOWGroupKeyboard, "keycaps-pad", "Keycaps Pad", "/System/Library/Fonts/CoreAddition/KeycapsPad.ttc" },
    { FontOWTargetPhoneKeyCaps, FontOWGroupKeyboard, "phone-keycaps", "Phone KeyCaps", "/System/Library/Fonts/CoreAddition/PhoneKeyCaps.ttf" },
    { FontOWTargetArial, FontOWGroupArial, "arial", "Arial", "/System/Library/Fonts/CoreAddition/Arial.ttf" },
    { FontOWTargetArialBold, FontOWGroupArial, "arial-bold", "Arial Bold", "/System/Library/Fonts/CoreAddition/ArialBold.ttf" },
    { FontOWTargetArialBoldItalic, FontOWGroupArial, "arial-bold-italic", "Arial Bold Italic", "/System/Library/Fonts/CoreAddition/ArialBoldItalic.ttf" },
    { FontOWTargetArialItalic, FontOWGroupArial, "arial-italic", "Arial Italic", "/System/Library/Fonts/CoreAddition/ArialItalic.ttf" },
    { FontOWTargetArialRounded, FontOWGroupArial, "arial-rounded", "Arial Rounded MT Bold", "/System/Library/Fonts/CoreAddition/ArialRoundedMTBold.ttf" },
    { FontOWTargetGeorgia, FontOWGroupGeorgia, "georgia", "Georgia", "/System/Library/Fonts/CoreAddition/Georgia.ttf" },
    { FontOWTargetGeorgiaBold, FontOWGroupGeorgia, "georgia-bold", "Georgia Bold", "/System/Library/Fonts/CoreAddition/GeorgiaBold.ttf" },
    { FontOWTargetGeorgiaBoldItalic, FontOWGroupGeorgia, "georgia-bold-italic", "Georgia Bold Italic", "/System/Library/Fonts/CoreAddition/GeorgiaBoldItalic.ttf" },
    { FontOWTargetGeorgiaItalic, FontOWGroupGeorgia, "georgia-italic", "Georgia Italic", "/System/Library/Fonts/CoreAddition/GeorgiaItalic.ttf" },
    { FontOWTargetVerdana, FontOWGroupVerdana, "verdana", "Verdana", "/System/Library/Fonts/CoreAddition/Verdana.ttf" },
    { FontOWTargetVerdanaBold, FontOWGroupVerdana, "verdana-bold", "Verdana Bold", "/System/Library/Fonts/CoreAddition/VerdanaBold.ttf" },
    { FontOWTargetVerdanaBoldItalic, FontOWGroupVerdana, "verdana-bold-italic", "Verdana Bold Italic", "/System/Library/Fonts/CoreAddition/VerdanaBoldItalic.ttf" },
    { FontOWTargetVerdanaItalic, FontOWGroupVerdana, "verdana-italic", "Verdana Italic", "/System/Library/Fonts/CoreAddition/VerdanaItalic.ttf" },
    { FontOWTargetTrebuchet, FontOWGroupTrebuchet, "trebuchet", "Trebuchet MS", "/System/Library/Fonts/CoreUI/TrebuchetMS.ttf" },
    { FontOWTargetTrebuchetBold, FontOWGroupTrebuchet, "trebuchet-bold", "Trebuchet MS Bold", "/System/Library/Fonts/CoreUI/TrebuchetMSBold.ttf" },
    { FontOWTargetTrebuchetBoldItalic, FontOWGroupTrebuchet, "trebuchet-bold-italic", "Trebuchet MS Bold Italic", "/System/Library/Fonts/CoreUI/TrebuchetMSBoldItalic.ttf" },
    { FontOWTargetTrebuchetItalic, FontOWGroupTrebuchet, "trebuchet-italic", "Trebuchet MS Italic", "/System/Library/Fonts/CoreUI/TrebuchetMSItalic.ttf" },
};

static const FontOWTargetInfo *fontow_info(FontOWTarget target)
{
    for (size_t i = 0; i < sizeof(kFontOWTargets) / sizeof(kFontOWTargets[0]); i++) {
        if (kFontOWTargets[i].target == target) return &kFontOWTargets[i];
    }
    return NULL;
}

static NSString *fontow_string_from_c(const char *value)
{
    return value ? [NSString stringWithUTF8String:value] : nil;
}

NSString *fontow_target_title(FontOWTarget target)
{
    const FontOWTargetInfo *info = fontow_info(target);
    return info ? fontow_string_from_c(info->title) : @"?";
}

NSString *fontow_target_path(FontOWTarget target)
{
    const FontOWTargetInfo *info = fontow_info(target);
    return info ? fontow_string_from_c(info->path) : nil;
}

NSString *fontow_target_identifier(FontOWTarget target)
{
    const FontOWTargetInfo *info = fontow_info(target);
    return info ? fontow_string_from_c(info->identifier) : @"?";
}

FontOWGroup fontow_target_group(FontOWTarget target)
{
    const FontOWTargetInfo *info = fontow_info(target);
    return info ? info->group : FontOWGroupCount;
}

NSString *fontow_group_title(FontOWGroup group)
{
    switch (group) {
        case FontOWGroupSystem:     return @"System Fonts";
        case FontOWGroupLockScreen: return @"Lock Screen";
        case FontOWGroupKeyboard:   return @"Keyboard";
        case FontOWGroupStatusBar:  return @"Status Bar";
        case FontOWGroupArial:      return @"Arial";
        case FontOWGroupGeorgia:    return @"Georgia";
        case FontOWGroupVerdana:    return @"Verdana";
        case FontOWGroupTrebuchet:  return @"Trebuchet MS";
        default:                    return @"?";
    }
}

NSUInteger fontow_group_target_count(FontOWGroup group)
{
    NSUInteger count = 0;
    for (size_t i = 0; i < sizeof(kFontOWTargets) / sizeof(kFontOWTargets[0]); i++) {
        if (kFontOWTargets[i].group == group) count++;
    }
    return count;
}

FontOWTarget fontow_group_target_at(FontOWGroup group, NSUInteger index)
{
    NSUInteger seen = 0;
    for (size_t i = 0; i < sizeof(kFontOWTargets) / sizeof(kFontOWTargets[0]); i++) {
        if (kFontOWTargets[i].group != group) continue;
        if (seen == index) return kFontOWTargets[i].target;
        seen++;
    }
    return FontOWTargetCount;
}

unsigned long long fontow_target_size(FontOWTarget target)
{
    struct stat st;
    NSString *path = fontow_target_path(target);
    return path && stat(path.fileSystemRepresentation, &st) == 0 ? (unsigned long long)st.st_size : 0;
}

static NSString *fontow_dir(NSString *sub)
{
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [docs stringByAppendingPathComponent:sub];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// The four targets that shipped in 2.0.11 build 39 stored their backups and
// markers under the original file name. Those names stay readable so an
// update does not lose a pending Restore.
static bool fontow_is_build39_target(FontOWTarget target)
{
    return target == FontOWTargetSystem || target == FontOWTargetItalic ||
           target == FontOWTargetMono || target == FontOWTargetClock;
}

static NSString *fontow_unique_backup_path(FontOWTarget target)
{
    NSString *name = fontow_target_identifier(target);
    NSString *ext = fontow_target_path(target).pathExtension;
    if (ext.length) name = [name stringByAppendingPathExtension:ext];
    return [fontow_dir(@"Fonts/Originals") stringByAppendingPathComponent:name];
}

static NSString *fontow_legacy_backup_path(FontOWTarget target)
{
    return [fontow_dir(@"Fonts/Originals") stringByAppendingPathComponent:fontow_target_path(target).lastPathComponent];
}

static NSString *fontow_backup_path(FontOWTarget target)
{
    NSString *unique = fontow_unique_backup_path(target);
    if ([NSFileManager.defaultManager fileExistsAtPath:unique]) return unique;
    if (fontow_is_build39_target(target)) {
        NSString *legacy = fontow_legacy_backup_path(target);
        if ([NSFileManager.defaultManager fileExistsAtPath:legacy]) return legacy;
    }
    return unique;
}

NSArray<NSString *> *fontow_imported_fonts(void)
{
    NSString *dir = fontow_dir(@"Fonts");
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        NSString *ext = name.pathExtension.lowercaseString;
        if ([@[ @"ttf", @"otf", @"ttc" ] containsObject:ext]) [out addObject:[dir stringByAppendingPathComponent:name]];
    }
    [out sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSDate *da = [NSFileManager.defaultManager attributesOfItemAtPath:a error:nil].fileModificationDate;
        NSDate *db = [NSFileManager.defaultManager attributesOfItemAtPath:b error:nil].fileModificationDate;
        return [db compare:da];
    }];
    return out;
}

NSString *fontow_import(NSURL *url, NSString **errorOut)
{
    NSString *ext = url.pathExtension.lowercaseString;
    if (![@[ @"ttf", @"otf", @"ttc" ] containsObject:ext]) {
        if (errorOut) *errorOut = @"Pick a .ttf, .otf or .ttc font.";
        return nil;
    }
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *dest = [fontow_dir(@"Fonts") stringByAppendingPathComponent:url.lastPathComponent];
    [NSFileManager.defaultManager removeItemAtPath:dest error:nil];
    NSError *err = nil;
    BOOL ok = [NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:dest] error:&err];
    if (scoped) [url stopAccessingSecurityScopedResource];
    if (!ok && errorOut) *errorOut = err.localizedDescription ?: @"The font couldn't be copied.";
    return ok ? dest : nil;
}

#pragma mark - Replaced since boot

static long long fontow_boot_epoch(void)
{
    struct timeval bt = {0};
    size_t len = sizeof(bt);
    return sysctlbyname("kern.boottime", &bt, &len, NULL, 0) == 0 ? (long long)bt.tv_sec : 0;
}

static NSString *fontow_marker_key(FontOWTarget target)
{
    return [@"FontOverwriteReplacedBoot_" stringByAppendingString:fontow_target_identifier(target)];
}

static NSString *fontow_legacy_marker_key(FontOWTarget target)
{
    return [@"FontOverwriteReplacedBoot_" stringByAppendingString:fontow_target_path(target).lastPathComponent];
}

bool fontow_is_replaced(FontOWTarget target)
{
    long long boot = fontow_boot_epoch();
    if (!boot) return false;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([d integerForKey:fontow_marker_key(target)] == boot) return true;
    return fontow_is_build39_target(target) && [d integerForKey:fontow_legacy_marker_key(target)] == boot;
}

static void fontow_set_replaced(FontOWTarget target, bool replaced)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (replaced) {
        [d setInteger:(NSInteger)fontow_boot_epoch() forKey:fontow_marker_key(target)];
        if (fontow_is_build39_target(target)) [d removeObjectForKey:fontow_legacy_marker_key(target)];
    } else {
        [d removeObjectForKey:fontow_marker_key(target)];
        if (fontow_is_build39_target(target)) [d removeObjectForKey:fontow_legacy_marker_key(target)];
    }
}

#pragma mark - Writing into the file cache

static bool fontow_write_file_cache(NSString *path, NSData *data, NSString **why, size_t *stoppedAt)
{
    switch (system_file_cache_write(path, data, stoppedAt)) {
        case SystemFileCacheOK: return true;
        case SystemFileCacheUnreadable:
            *why = [NSString stringWithFormat:@"%@ can't be read.", path.lastPathComponent];
            break;
        case SystemFileCacheTooLarge: {
            struct stat st = {0};
            stat(path.fileSystemRepresentation, &st);
            *why = [NSString stringWithFormat:@"The font is %@, larger than the system's %@: it has to fit.",
                    [NSByteCountFormatter stringFromByteCount:(long long)data.length countStyle:NSByteCountFormatterCountStyleFile],
                    [NSByteCountFormatter stringFromByteCount:(long long)st.st_size countStyle:NSByteCountFormatterCountStyleFile]];
            break;
        }
        case SystemFileCacheNotMapped:
            *why = @"The system font couldn't be mapped.";
            break;
        case SystemFileCacheNoObject:
            *why = @"The font file's object wasn't found in Cyanide's memory map.";
            break;
        case SystemFileCachePageNotWritable:
            *why = @"A page of the font couldn't be mapped writable.";
            break;
        case SystemFileCacheNotSeen:
            *why = @"The font was written, but a new reader doesn't see it. Restart the device to be safe.";
            break;
    }
    return false;
}

#pragma mark - Processes holding the old font

// The Lock Screen isn't SpringBoard: PosterBoard draws the clock, chronod
// manages the widgets and each widget is drawn by its own extension process
// (e.g. the clock widget's). A respring leaves them all running with the font
// they already loaded. Ended from inside SpringBoard (Cyanide may not signal
// them; it runs in a SpringBoard session here), launchd and chronod start them
// again and they load the font as it is now.
extern int proc_listpids(uint32_t type, uint32_t typeinfo, void *buffer, int buffersize);
extern int proc_name(int pid, void *buffer, uint32_t buffersize);

static bool fontow_is_font_daemon(const char *name)
{
    return strcasecmp(name, "fontd") == 0 ||
           strcasecmp(name, "fontservicesd") == 0 ||
           strcasecmp(name, "fontd2") == 0;
}

// Ends the processes `match` picks by name, from inside SpringBoard. The list
// comes from proc_listpids + proc_name, the same process list lara-f2's font
// flush uses to find fontd/fontservicesd/fontd2; the kernel process list is
// unavailable when the KSAFE kernel_map snapshot cannot be built. Returns how
// many were found and not ended, or -1 without a process list.
int fontow_end_processes(BOOL (^match)(NSString *name))
{
    enum { kFontOWProcAllPIDs = 1 };
    int bytes = proc_listpids(kFontOWProcAllPIDs, 0, NULL, 0);
    NSMutableData *storage = bytes > 0 ? [NSMutableData dataWithLength:(NSUInteger)bytes] : nil;
    if (storage) bytes = proc_listpids(kFontOWProcAllPIDs, 0, storage.mutableBytes, bytes);
    if (!storage || bytes <= 0) {
        printf("[PROCESS] process list unavailable; nothing was restarted\n");
        return -1;
    }
    int failed = 0;
    pid_t *pids = storage.mutableBytes;
    int count = bytes / (int)sizeof(pid_t);
    for (int i = 0; i < count; i++) {
        pid_t pid = pids[i];
        if (pid <= 1) continue;
        char name[64] = {0};
        if (proc_name(pid, name, sizeof(name)) <= 0) continue;
        NSString *processName = [NSString stringWithUTF8String:name];
        if (!processName || !match(processName)) continue;
        uint64_t rc = r_dlsym_call(R_TIMEOUT, "kill", (uint64_t)pid, SIGKILL, 0, 0, 0, 0, 0, 0);
        bool ended = r_last_call_ok() && rc == 0;
        if (!ended) failed++;
        printf("[PROCESS] restarted %s (pid %d): %s\n", name, pid, ended ? "ok" : "not allowed or failed");
    }
    return failed;
}

static void fontow_restart_font_users(void)
{
    // Lock Screen processes and the same font daemons lara-f2 flushes after a
    // font overwrite: a replaced SFUI.ttf is only picked up by newly started
    // readers.
    fontow_end_processes(^BOOL(NSString *name) {
        const char *cname = name.UTF8String;
        return strcmp(cname, "PosterBoard") == 0 || strcmp(cname, "chronod") == 0 ||
               strstr(cname, "Widget") != NULL || fontow_is_font_daemon(cname);
    });
}

// SpringBoard caches the glyphs it draws for icon labels in MappedImageCache.
// A respring alone can keep showing the old labels, so clear the same three
// caches lara-f2 clears (its lara_flush_font_caches) before the respring.
static void fontow_clear_springboard_label_caches(void)
{
    (void)terminus_sbx_escape(nil);   // read-write access to /private/var
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *cacheDir = @"/var/mobile/Library/Caches/MappedImageCache";
    NSArray<NSString *> *prefixes = @[
        @"com.apple.springboard-ContentCache_",
        @"com.apple.springboard-LegibilityCache_",
        @"PosterLegibilityKit-",
    ];
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:cacheDir error:nil];
    if (!items) {
        printf("[FONTOW] label cache folder not readable; skipping\n");
        return;
    }
    int removed = 0;
    for (NSString *item in items) {
        for (NSString *prefix in prefixes) {
            if ([item hasPrefix:prefix]) {
                if ([fm removeItemAtPath:[cacheDir stringByAppendingPathComponent:item] error:nil]) removed++;
                break;
            }
        }
    }
    printf("[FONTOW] SpringBoard label cache cleared=%d\n", removed);
}

// The keyboard keeps its own glyph cache; after Keycaps.ttc changes it has to
// be dropped or the old keycap faces stay on screen until the cache expires.
static void fontow_clear_keyboard_caches(void)
{
    (void)terminus_sbx_escape(nil);   // read-write access to /private/var
    NSString *cacheDir = @"/var/mobile/Library/Caches/com.apple.keyboards";
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:cacheDir error:nil];
    if (!items) return;
    int removed = 0;
    for (NSString *item in items) {
        if ([fm removeItemAtPath:[cacheDir stringByAppendingPathComponent:item] error:nil]) removed++;
    }
    printf("[FONTOW] keyboard cache cleared=%d\n", removed);
}

static void fontow_flush_font_caches(void)
{
    fontow_clear_springboard_label_caches();
    fontow_clear_keyboard_caches();
    fontow_restart_font_users();
}

#pragma mark - Apply and restore

// Apple's system fonts: the SF families (".SF UI", "SF Pro", ...), the
// system's own "System Font", the clock's (".SF Numeric", ".ADT Slab Numeric",
// ".New York Numeric"), the keycap font (".Keycaps") and the bundled static
// families (Arial, Georgia, Verdana, Trebuchet, LockClock) -- and not adapted
// by Cyanide, which keeps a collection's names.
static bool fontow_is_apple_font(NSData *font, NSString *family)
{
    NSString *f = [family stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@". "]];
    bool apple = [f hasPrefix:@"SF"] || [f hasPrefix:@"San Francisco"] || [f hasPrefix:@"System Font"] ||
                 [f hasPrefix:@"ADT"] || [f hasPrefix:@"New York"] || [f hasPrefix:@"Keycaps"] ||
                 [f hasPrefix:@"PhoneKeyCaps"] || [f hasPrefix:@"Arial"] || [f hasPrefix:@"Georgia"] ||
                 [f hasPrefix:@"Verdana"] || [f hasPrefix:@"Trebuchet"] || [f hasPrefix:@"LockClock"];
    return apple && !fontpatch_is_adapted(font);
}

// Keycaps.ttc sits on the sealed system volume; an unadapted file there is
// Apple's original, whatever family name its faces use.
static bool fontow_is_original_target_font(FontOWTarget target, NSData *font, NSString *family)
{
    if (fontow_is_apple_font(font, family)) return true;
    return target == FontOWTargetKeycaps && font.length > 0 && !fontpatch_is_adapted(font);
}

bool fontow_apply(FontOWTarget target, NSString *fontPath, FontOWProgress progress, NSString **result)
{
    __autoreleasing NSString *dummy = nil;
    if (!result) result = &dummy;
    if (!kernel_session_ready()) { *result = @"Kernel access isn't active."; return false; }
    if (progress) progress(FontOWPhasePrepare, @"Backing up the original and adapting the new font.");
    NSString *path = fontow_target_path(target);
    NSData *font = [NSData dataWithContentsOfFile:fontPath options:NSDataReadingMappedIfSafe error:nil];
    if (!path || !font.length) { *result = @"The font couldn't be read."; return false; }

    // Back the original up while it still is the original -- and only if it
    // looks like Apple's: a replaced font must never become
    // the "original" Restore writes back.
    NSString *backup = fontow_backup_path(target);
    if (!fontow_is_replaced(target)) {
        NSData *current = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
        NSString *family = fontpatch_family_name(current);
        printf("[FONTOW] %s is now '%s'\n", path.UTF8String, (family ?: @"?").UTF8String);
        if (!fontow_is_original_target_font(target, current, family)) {
            *result = [NSString stringWithFormat:@"%@ is '%@'%@ right now, not Apple's font, so it isn't backed up as the original. Restart the device, then try again.",
                       path.lastPathComponent, family ?: @"unknown", fontpatch_is_adapted(current) ? @" from Cyanide" : @""];
            log_user("[FONTOW] %s\n", (*result).UTF8String);
            return false;
        }
        [NSFileManager.defaultManager removeItemAtPath:backup error:nil];
        NSError *err = nil;
        if (![NSFileManager.defaultManager copyItemAtPath:path toPath:backup error:&err]) {
            *result = [NSString stringWithFormat:@"The original couldn't be backed up (%@); nothing was changed.",
                       err.localizedDescription];
            return false;
        }
    } else if (![NSFileManager.defaultManager fileExistsAtPath:backup]) {
        *result = @"The original's backup is missing; restart the device before replacing it again.";
        return false;
    }

    // A plain font in place of a variable system font: iOS wouldn't find the
    // weights it asks for and fall back to another font; in place of a
    // collection (ADTNumeric.ttc, Keycaps.ttc), it wouldn't find the other
    // faces. Adapt it first,
    // against the original (the file itself may hold a replaced font now).
    NSString *note = nil;
    NSData *originalForPatch = [NSData dataWithContentsOfFile:backup options:NSDataReadingMappedIfSafe error:nil];
    NSString *sourceError = nil;
    if (originalForPatch && !fontpatch_source_usable(originalForPatch, font, &sourceError)) {
        *result = [NSString stringWithFormat:@"%@ can't be used as the %@: %@", fontPath.lastPathComponent,
                   fontow_target_title(target).lowercaseString, sourceError];
        log_user("[FONTOW] %s\n", (*result).UTF8String);
        return false;
    }
    if (originalForPatch && fontpatch_needed(originalForPatch, font)) {
        NSString *patchError = nil;
        NSData *adapted = fontpatch_adapt(originalForPatch, font, &patchError, &note);
        if (!adapted) {
            *result = [NSString stringWithFormat:@"%@ can't be used as the %@: %@", fontPath.lastPathComponent,
                       fontow_target_title(target).lowercaseString, patchError];
            log_user("[FONTOW] %s\n", (*result).UTF8String);
            return false;
        }
        font = adapted;
    }

    NSString *why = nil;
    size_t stopped = 0;
    if (progress) progress(FontOWPhaseWrite, path.lastPathComponent);
    bool ok = fontow_write_file_cache(path, font, &why, &stopped);
    if (ok) {
        fontow_set_replaced(target, true);
        if (progress) progress(FontOWPhaseDisconnect, target == FontOWTargetMono ? @"This takes a few seconds."
                                                                                : @"Restarting the Lock Screen and widgets first.");
        fontow_flush_font_caches();
    } else if (!fontow_is_replaced(target)) {
        // A failure part-way leaves the new font in the pages before it: put
        // the original back. The failed page and everything after it were
        // never touched, so stopping at the same page again still means the
        // whole file is the original.
        NSData *original = [NSData dataWithContentsOfFile:backup options:NSDataReadingMappedIfSafe error:nil];
        NSString *ignored = nil;
        size_t undoStopped = 0;
        bool undone = stopped == 0 ||   // nothing was written
                      (original.length && (fontow_write_file_cache(path, original, &ignored, &undoStopped) ||
                                           (undoStopped && undoStopped >= stopped)));
        printf("[FONTOW] after the failure, original written back: %s\n", undone ? "yes" : "partly");
        why = [why stringByAppendingString:undone ? @" Nothing was changed."
                                                  : @" Restart the device before respringing, to be safe."];
    }
    *result = ok ? [NSString stringWithFormat:@"%@ replaced with %@%@. Respring to see it; restart or Restore to undo.",
                    fontow_target_title(target), fontPath.lastPathComponent,
                    note ? [NSString stringWithFormat:@" (%@)", note] : @""]
                 : why;
    log_user("[FONTOW] %s\n", (*result).UTF8String);
    return ok;
}

bool fontow_restore(FontOWTarget target, FontOWProgress progress, NSString **result)
{
    __autoreleasing NSString *dummy = nil;
    if (!result) result = &dummy;
    if (!fontow_is_replaced(target)) { *result = @"It's the original already."; return true; }
    if (!kernel_session_ready()) { *result = @"Kernel access isn't active."; return false; }
    if (progress) progress(FontOWPhasePrepare, fontow_target_path(target).lastPathComponent);
    NSData *original = [NSData dataWithContentsOfFile:fontow_backup_path(target) options:NSDataReadingMappedIfSafe error:nil];
    NSString *backupFamily = fontpatch_family_name(original);
    NSString *currentFamily = fontpatch_family_name([NSData dataWithContentsOfFile:fontow_target_path(target)
                                                                          options:NSDataReadingMappedIfSafe error:nil]);
    printf("[FONTOW] restore %s: file is '%s', backup is '%s'\n", fontow_target_path(target).UTF8String,
           (currentFamily ?: @"?").UTF8String, (backupFamily ?: @"?").UTF8String);
    if (!fontow_is_original_target_font(target, original, backupFamily)) {
        *result = [NSString stringWithFormat:@"The backup isn't Apple's font ('%@'). Restart the device: that always brings the original back.",
                   backupFamily ?: @"unknown"];
        return false;
    }
    if (original.length != fontow_target_size(target)) {
        *result = @"The backup doesn't match the system's font; restart the device to restore it.";
        return false;
    }
    NSString *why = nil;
    if (progress) progress(FontOWPhaseWrite, fontow_target_path(target).lastPathComponent);
    bool ok = fontow_write_file_cache(fontow_target_path(target), original, &why, NULL);
    if (ok) {
        fontow_set_replaced(target, false);
        if (progress) progress(FontOWPhaseDisconnect, target == FontOWTargetMono ? @"This takes a few seconds."
                                                                                : @"Restarting the Lock Screen and widgets first.");
        fontow_flush_font_caches();
    }
    *result = ok ? [NSString stringWithFormat:@"%@ restored. Respring to see it.", fontow_target_title(target)] : why;
    log_user("[FONTOW] %s\n", (*result).UTF8String);
    return ok;
}
