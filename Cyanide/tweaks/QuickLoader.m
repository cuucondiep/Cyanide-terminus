//
//  QuickLoader.m
//

#import <JavaScriptCore/JavaScriptCore.h>

#import "QuickLoader.h"
#import "RepoTweaks.h"
#import "remote_objc.h"
#import "../TaskRop/RemoteCall.h"
#import "../utils/file.h"
#import "../SettingsViewController.h"
#import <stdio.h>
#import <unistd.h>
#import <string.h>
#import <pthread.h>
#import <math.h>
#import <Foundation/Foundation.h>
#import "../LogTextView.h"


extern uint64_t r_nsstr_retained(const char *str);

// iOS 27 safety: QuickLoader scripts run once and release the SpringBoard
// session after Run. Timers would keep the Duo/Keep Alive session pinned,
// which caused memory pressure and battery drain in live-tweak testing.
static bool quickloader_ios27_safe_mode(void) {
    static bool safe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        safe = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27;
    });
    return safe;
}

static bool gQuickLoaderStatusBarSecondsScheduled = false;
static uint64_t gQuickLoaderStatusBarSecondsTimer = 0;

NSString * const kQuickLoaderVietnamFlagEnabledKey = @"QuickLoaderVietnamFlagEnabled";

// One-shot SpringBoard flag overlay, created from the already-open QuickLoader
// session so it does not consume Cyanide's single Duo worker session a second
// time. The CoreAnimation stays in SpringBoard after the session closes; there
// is no timer, loop or Keep Alive. A respring/reboot removes it.
static const uint64_t kQuickLoaderFlagOverlayTag = 99428;
static const double kQuickLoaderFlagWindowLevel = 1000000.0;

typedef struct {
    double x, y, width, height;
} QLRemoteRect;

// Recursively find the status bar clock label: STUIStatusBarStringView on
// iOS 17+ (fallback _UIStatusBarStringView) whose text contains ":".
static uint64_t quickloader_find_clock_view(uint64_t view, uint64_t cls17,
                                            uint64_t cls16, uint64_t colonStr,
                                            int depth, int *visited)
{
    if (!r_is_objc_ptr(view) || depth > 12 || !visited || *visited > 400) return 0;
    (*visited)++;
    if ((cls17 && (r_msg2_main(view, "isKindOfClass:", cls17, 0, 0, 0) & 0xff)) ||
        (cls16 && (r_msg2_main(view, "isKindOfClass:", cls16, 0, 0, 0) & 0xff))) {
        uint64_t txt = r_msg2_main(view, "text", 0, 0, 0, 0);
        if (r_is_objc_ptr(txt) && colonStr &&
            r_msg2_main(txt, "containsString:", colonStr, 0, 0, 0)) {
            return view;
        }
    }
    uint64_t subs = r_msg2_main(view, "subviews", 0, 0, 0, 0);
    if (!r_is_objc_ptr(subs)) return 0;
    uint64_t count = r_msg2_main(subs, "count", 0, 0, 0, 0);
    if (count == 0 || count > 80) return 0;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t sub = r_msg2_main(subs, "objectAtIndex:", i, 0, 0, 0);
        uint64_t hit = quickloader_find_clock_view(sub, cls17, cls16, colonStr,
                                                   depth + 1, visited);
        if (hit) return hit;
    }
    return 0;
}

// Fallback for iOS 27 / renamed status bar classes: walk the window tree for
// any UILabel-like view in the top-left "ear" whose text contains a colon and
// looks like a clock (short string, small frame). This avoids depending on one
// private class name surviving an iOS update.
static uint64_t quickloader_find_any_clock_view(uint64_t view, uint64_t uILabelCls,
                                                uint64_t colonStr, int depth,
                                                int *visited)
{
    if (!r_is_objc_ptr(view) || depth > 12 || !visited || *visited > 400) return 0;
    (*visited)++;
    if (uILabelCls && (r_msg2_main(view, "isKindOfClass:", uILabelCls, 0, 0, 0) & 0xff)) {
        uint64_t txt = r_msg2_main(view, "text", 0, 0, 0, 0);
        if (r_is_objc_ptr(txt) && colonStr &&
            (r_msg2_main(txt, "containsString:", colonStr, 0, 0, 0) & 0xff)) {
            char buf[48] = {0};
            if (r_read_nsstring(txt, buf, sizeof(buf)) && strlen(buf) <= 24) {
                QLRemoteRect rect = {0};
                if (r_msg2_main_struct_ret(view, "frame", &rect, sizeof(rect),
                                           NULL, 0, NULL, 0, NULL, 0, NULL, 0) &&
                    rect.width >= 8.0 && rect.width <= 200.0 &&
                    rect.height >= 4.0 && rect.height <= 80.0 &&
                    rect.x >= -20.0 && rect.x <= 280.0 &&
                    rect.y >= -20.0 && rect.y <= 120.0) {
                    return view;
                }
            }
        }
    }
    uint64_t subs = r_msg2_main(view, "subviews", 0, 0, 0, 0);
    if (!r_is_objc_ptr(subs)) return 0;
    uint64_t count = r_msg2_main(subs, "count", 0, 0, 0, 0);
    if (count == 0 || count > 80) return 0;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t sub = r_msg2_main(subs, "objectAtIndex:", i, 0, 0, 0);
        uint64_t hit = quickloader_find_any_clock_view(sub, uILabelCls, colonStr,
                                                       depth + 1, visited);
        if (hit) return hit;
    }
    return 0;
}

static uint64_t quickloader_find_statusbar_clock(void)
{
    uint64_t UIApplication = r_class("UIApplication");
    if (!r_is_objc_ptr(UIApplication)) return 0;
    uint64_t app = r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0);
    if (!r_is_objc_ptr(app)) return 0;
    uint64_t cls17 = r_class("STUIStatusBarStringView");
    uint64_t cls16 = r_class("_UIStatusBarStringView");
    uint64_t uILabelCls = r_class("UILabel");
    uint64_t colonStr = r_nsstr_retained(":");
    if (!r_is_objc_ptr(colonStr)) return 0;

    uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
    uint64_t clock = 0;
    if (r_is_objc_ptr(windows)) {
        uint64_t wc = r_msg2_main(windows, "count", 0, 0, 0, 0);
        if (wc > 24) wc = 24;
        for (uint64_t i = 0; i < wc && !clock; i++) {
            uint64_t win = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
            if (!r_is_objc_ptr(win)) continue;
            int visited = 0;
            clock = quickloader_find_clock_view(win, cls17, cls16, colonStr, 0, &visited);
        }
        if (!clock) {
            for (uint64_t i = 0; i < wc && !clock; i++) {
                uint64_t win = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
                if (!r_is_objc_ptr(win)) continue;
                int visited = 0;
                clock = quickloader_find_any_clock_view(win, uILabelCls, colonStr, 0, &visited);
            }
        }
        log_user("[SBSeconds] clock search cls17=%d cls16=%d window_count=%llu found=%s\n",
                 r_is_objc_ptr(cls17) ? 1 : 0, r_is_objc_ptr(cls16) ? 1 : 0,
                 (unsigned long long)wc, r_is_objc_ptr(clock) ? "yes" : "no");
    }
    r_msg2(colonStr, "release", 0, 0, 0, 0);
    return clock;
}

// SpringBoard resets the clock label's font/frame on every _updateTimeItems
// tick, which erased a two-line clock layout one second after Run. Keep the
// native clock as the single-line "HH:mm:ss" view and draw the date in a tiny
// dedicated, click-through SpringBoard UIWindow above apps. Its text only
// changes at midnight; pre-schedule one-shot SpringBoard invocations that call
// -setText: on the label, so no Cyanide live loop or per-second RemoteCall is
// kept alive.
static const uint64_t kQuickLoaderDateOverlayTag = 99426;
static const uint64_t kQuickLoaderOldDateOverlayTag = 99425;
static const uint64_t kQuickLoaderDateEffectTag = 99427;
static const double kQuickLoaderDateWindowLevel = 999999.0;

static uint64_t quickloader_find_overlay_label(uint64_t app, uint64_t *outWindow)
{
    uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
    if (!r_is_objc_ptr(windows)) return 0;
    uint64_t count = r_msg2_main(windows, "count", 0, 0, 0, 0);
    if (count == 0 || count > 24) return 0;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t win = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
        if (!r_is_objc_ptr(win)) continue;
        uint64_t label = r_msg2_main(win, "viewWithTag:", kQuickLoaderDateOverlayTag, 0, 0, 0);
        if (r_is_objc_ptr(label)) {
            if (outWindow) *outWindow = win;
            return label;
        }
    }
    return 0;
}

static void quickloader_clear_date_effects(uint64_t view)
{
    uint64_t layer = r_msg2_main(view, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return;
    r_msg2_main(layer, "setCompositingFilter:", 0, 0, 0, 0);
    float opacity = 0.0f;
    r_msg2_main_raw(layer, "setShadowOpacity:", &opacity, sizeof(opacity),
                    NULL, 0, NULL, 0, NULL, 0);
}

static bool quickloader_set_date_blend(uint64_t label, bool enabled)
{
    if (!r_is_objc_ptr(label)) return false;
    uint64_t layer = r_msg2_main(label, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return false;
    if (!enabled) {
        r_msg2_main(layer, "setCompositingFilter:", 0, 0, 0, 0);
        return r_last_main_ok();
    }
    uint64_t typeStr = r_nsstr_retained("differenceBlendMode");
    if (!r_is_objc_ptr(typeStr)) return false;
    uint64_t filter = 0;
    uint64_t CAFilter = r_class("CAFilter");
    if (r_is_objc_ptr(CAFilter)) {
        filter = r_msg2_main(CAFilter, "filterWithType:", typeStr, 0, 0, 0);
    }
    bool ok = false;
    if (r_is_objc_ptr(filter)) {
        r_msg2_main(layer, "setCompositingFilter:", filter, 0, 0, 0);
        ok = r_last_main_ok();
    } else {
        r_msg2_main(layer, "setCompositingFilter:", typeStr, 0, 0, 0);
        ok = r_last_main_ok();
    }
    r_msg2(typeStr, "release", 0, 0, 0, 0);
    return ok;
}

static void quickloader_set_effect_double(uint64_t effect, const char *selName, double value)
{
    if (!r_is_objc_ptr(effect) || !selName || !r_responds_main(effect, selName)) return;
    r_msg2_main_raw(effect, selName, &value, sizeof(value),
                    NULL, 0, NULL, 0, NULL, 0);
}

// colorMode 5 uses a zero-radius visual-effect backdrop in the overlay window.
// A white label with difference blending may then invert against the sampled
// app pixels without a timer, RemoteCall loop or persistent session. This is
// experimental: assignment success does not prove the compositor samples the
// backdrop, so it remains an explicit opt-in mode.
static bool quickloader_apply_date_backdrop(uint64_t overlayWin, uint64_t label,
                                            double width, double height, bool enabled)
{
    if (!r_is_objc_ptr(overlayWin) || !r_is_objc_ptr(label)) return false;
    uint64_t effectView = r_msg2_main(overlayWin, "viewWithTag:",
                                      kQuickLoaderDateEffectTag, 0, 0, 0);
    double frame[4] = { 0.0, 0.0, width, height };
    if (enabled) {
        uint64_t contentView = 0;
        if (!r_is_objc_ptr(effectView)) {
            uint64_t effectClass = r_class("_UICustomBlurEffect");
            if (!r_is_objc_ptr(effectClass)) effectClass = r_class("UIBlurEffect");
            uint64_t viewClass = r_class("UIVisualEffectView");
            if (!r_is_objc_ptr(effectClass) || !r_is_objc_ptr(viewClass)) return false;
            uint64_t effect = r_msg2_main(effectClass, "effectWithStyle:", 0, 0, 0, 0);
            if (!r_is_objc_ptr(effect)) return false;
            quickloader_set_effect_double(effect, "setBlurRadius:", 0.01);
            quickloader_set_effect_double(effect, "setSaturationDeltaFactor:", 1.0);
            quickloader_set_effect_double(effect, "setScale:", 1.0);
            quickloader_set_effect_double(effect, "setColorTintAlpha:", 0.0);
            quickloader_set_effect_double(effect, "setGrayscaleTintAlpha:", 0.0);
            quickloader_set_effect_double(effect, "setDarkeningTintAlpha:", 0.0);
            quickloader_set_effect_double(effect, "setColorBurnTintAlpha:", 0.0);
            uint64_t alloc = r_msg2_main(viewClass, "alloc", 0, 0, 0, 0);
            effectView = r_is_objc_ptr(alloc)
                ? r_msg2_main(alloc, "initWithEffect:", effect, 0, 0, 0) : 0;
            if (!r_is_objc_ptr(effectView)) return false;
            r_msg2_main(effectView, "setTag:", kQuickLoaderDateEffectTag, 0, 0, 0);
            r_msg2_main(effectView, "setUserInteractionEnabled:", 0, 0, 0, 0);
            r_msg2_main_raw(effectView, "setFrame:", frame, sizeof(frame),
                            NULL, 0, NULL, 0, NULL, 0);
            r_msg2_main(overlayWin, "addSubview:", effectView, 0, 0, 0);
            contentView = r_msg2_main(effectView, "contentView", 0, 0, 0, 0);
            if (!r_is_objc_ptr(contentView)) return false;
            r_msg2_main(label, "removeFromSuperview", 0, 0, 0, 0);
            r_msg2_main(contentView, "addSubview:", label, 0, 0, 0);
        } else {
            contentView = r_msg2_main(effectView, "contentView", 0, 0, 0, 0);
            if (!r_is_objc_ptr(contentView)) return false;
        }
        r_msg2_main_raw(effectView, "setFrame:", frame, sizeof(frame),
                        NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main_raw(label, "setFrame:", frame, sizeof(frame),
                        NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main(overlayWin, "bringSubviewToFront:", effectView, 0, 0, 0);
        return r_last_main_ok();
    }
    if (r_is_objc_ptr(effectView)) {
        r_msg2_main(label, "removeFromSuperview", 0, 0, 0, 0);
        r_msg2_main(overlayWin, "addSubview:", label, 0, 0, 0);
        r_msg2_main(effectView, "setHidden:", 1, 0, 0, 0);
        r_msg2_main(effectView, "removeFromSuperview", 0, 0, 0, 0);
        double labelFrame[4] = { 0.0, 0.0, width, height };
        r_msg2_main_raw(label, "setFrame:", labelFrame, sizeof(labelFrame),
                        NULL, 0, NULL, 0, NULL, 0);
    }
    return r_last_main_ok();
}

static bool quickloader_statusbar_date_overlay(uint64_t clockView, double fontSize,
                                               double xOffset, double yOffset, int colorMode)
{
    if (!r_is_objc_ptr(clockView)) return false;
    uint64_t clockWin = r_msg2_main(clockView, "window", 0, 0, 0, 0);
    if (!r_is_objc_ptr(clockWin)) {
        log_user("[SBSeconds] date overlay: clock window not found\n");
        return false;
    }
    QLRemoteRect clockFrame = {0};
    if (!r_msg2_main_struct_ret(clockView, "frame", &clockFrame, sizeof(clockFrame),
                                NULL, 0, NULL, 0, NULL, 0, NULL, 0)) {
        return false;
    }
    uint64_t nilView = 0;
    QLRemoteRect convertedRect = {0};
    bool converted = r_msg2_main_struct_ret(clockView, "convertRect:toView:",
                                            &convertedRect, sizeof(convertedRect),
                                            &clockFrame, sizeof(clockFrame),
                                            &nilView, sizeof(nilView),
                                            NULL, 0, NULL, 0);
    // The clock label's own frame already matches on-screen coordinates on
    // iOS 27 (log x~44pt, y~18.7pt, 73.7x21.7). convertRect:toView:nil returned
    // an offset ~56pt to the right, which is why the overlay looked off-center.
    bool clockPlausible = clockFrame.width >= 8.0 && clockFrame.width <= 240.0 &&
                          clockFrame.height >= 4.0 && clockFrame.height <= 80.0 &&
                          clockFrame.x >= -20.0 && clockFrame.x <= 300.0 &&
                          clockFrame.y >= -20.0 && clockFrame.y <= 120.0;
    bool convertedPlausible = converted &&
                              convertedRect.width >= 8.0 && convertedRect.width <= 240.0 &&
                              convertedRect.x >= -20.0 && convertedRect.x <= 300.0 &&
                              convertedRect.y >= -20.0 && convertedRect.y <= 120.0;
    QLRemoteRect baseRect = clockPlausible ? clockFrame
                                           : (convertedPlausible ? convertedRect : clockFrame);
    double topArea = 54.0;
    double insets[4] = {0, 0, 0, 0};   // top, left, bottom, right
    if (r_msg2_main_struct_ret(clockWin, "safeAreaInsets", &insets, sizeof(insets),
                               NULL, 0, NULL, 0, NULL, 0, NULL, 0) &&
        insets[0] >= 20.0 && insets[0] <= 100.0) {
        topArea = insets[0];
    }
    if (!(fontSize >= 8.0) || fontSize > 14.0) fontSize = 11.0;
    if (!(xOffset >= -80.0) || xOffset > 80.0) xOffset = 0.0;
    if (!(yOffset >= -40.0) || yOffset > 40.0) yOffset = 0.0;
    if (colorMode < 0 || colorMode > 5) colorMode = 0;
    double overlayW = 104.0;
    double overlayH = fontSize + 4.0;
    double overlayX = baseRect.x + (baseRect.width - overlayW) / 2.0 + xOffset;
    if (overlayX < 4.0) overlayX = 4.0;
    double overlayY = baseRect.y + baseRect.height + 0.5 + yOffset;
    if (overlayY + overlayH > topArea - 1.0) overlayY = topArea - overlayH - 1.0;
    if (overlayY < 0.0) overlayY = 0.0;

    uint64_t UIApplication = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(UIApplication)
        ? r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(app)) return false;

    // Hide the old in-status-bar overlay from build #17 if Cyanide was updated
    // without a respring; the new label lives in its own overlay window.
    uint64_t oldLabel = r_msg2_main(clockWin, "viewWithTag:",
                                    kQuickLoaderOldDateOverlayTag, 0, 0, 0);
    if (r_is_objc_ptr(oldLabel)) {
        r_msg2_main(oldLabel, "setHidden:", 1, 0, 0, 0);
    }

    NSDate *now = [NSDate date];
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.locale = [NSLocale localeWithLocaleIdentifier:@"vi_VN"];
    fmt.dateFormat = @"EEEE d/M";
    NSString *todayText = [fmt stringFromDate:now] ?: @"";
    uint64_t textObj = r_nsstr_retained(todayText.UTF8String ?: "");
    if (!r_is_objc_ptr(textObj)) return false;

    uint64_t UIColor = r_class("UIColor");
    uint64_t overlayWin = 0;
    uint64_t label = quickloader_find_overlay_label(app, &overlayWin);
    bool created = false;
    if (r_is_objc_ptr(label) && r_is_objc_ptr(overlayWin)) {
        double winFrame[4] = { overlayX, overlayY, overlayW, overlayH };
        r_msg2_main_raw(overlayWin, "setFrame:", winFrame, sizeof(winFrame),
                        NULL, 0, NULL, 0, NULL, 0);
    } else {
        label = 0;
        uint64_t scene = r_msg2_main(clockWin, "windowScene", 0, 0, 0, 0);
        if (!r_is_objc_ptr(scene) && r_responds(app, "keyWindow")) {
            uint64_t keyWin = r_msg2_main(app, "keyWindow", 0, 0, 0, 0);
            if (r_is_objc_ptr(keyWin)) scene = r_msg2_main(keyWin, "windowScene", 0, 0, 0, 0);
        }
        if (!r_is_objc_ptr(scene)) {
            log_user("[SBSeconds] date overlay: window scene not found\n");
            r_msg2(textObj, "release", 0, 0, 0, 0);
            return false;
        }
        uint64_t UIWindow = r_class("UIWindow");
        uint64_t UILabel = r_class("UILabel");
        if (!r_is_objc_ptr(UIWindow) || !r_is_objc_ptr(UILabel)) {
            r_msg2(textObj, "release", 0, 0, 0, 0);
            return false;
        }
        uint64_t winAlloc = r_msg2_main(UIWindow, "alloc", 0, 0, 0, 0);
        overlayWin = r_is_objc_ptr(winAlloc)
            ? r_msg2_main(winAlloc, "initWithWindowScene:", scene, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(overlayWin)) {
            r_msg2(textObj, "release", 0, 0, 0, 0);
            return false;
        }
        if (r_is_objc_ptr(UIColor)) {
            uint64_t clear = r_msg2_main(UIColor, "clearColor", 0, 0, 0, 0);
            if (r_is_objc_ptr(clear)) r_msg2_main(overlayWin, "setBackgroundColor:", clear, 0, 0, 0);
        }
        double level = kQuickLoaderDateWindowLevel;
        r_msg2_main_raw(overlayWin, "setWindowLevel:", &level, sizeof(level),
                        NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main(overlayWin, "setUserInteractionEnabled:", 0, 0, 0, 0);
        if (r_responds_main(overlayWin, "_setWindowIgnoresHitTest:")) {
            r_msg2_main(overlayWin, "_setWindowIgnoresHitTest:", 1, 0, 0, 0);
        }
        double winFrame[4] = { overlayX, overlayY, overlayW, overlayH };
        r_msg2_main_raw(overlayWin, "setFrame:", winFrame, sizeof(winFrame),
                        NULL, 0, NULL, 0, NULL, 0);

        uint64_t labelAlloc = r_msg2_main(UILabel, "alloc", 0, 0, 0, 0);
        label = r_is_objc_ptr(labelAlloc)
            ? r_msg2_main(labelAlloc, "init", 0, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(label)) {
            r_msg2_main(overlayWin, "setHidden:", 1, 0, 0, 0);
            r_msg2(textObj, "release", 0, 0, 0, 0);
            return false;
        }
        r_msg2_main(label, "setTag:", kQuickLoaderDateOverlayTag, 0, 0, 0);
        r_msg2_main(label, "setUserInteractionEnabled:", 0, 0, 0, 0);
        r_msg2_main(label, "setNumberOfLines:", 1, 0, 0, 0);
        r_msg2_main(label, "setTextAlignment:", 1, 0, 0, 0);
        r_msg2_main(label, "setClipsToBounds:", 0, 0, 0, 0);
        r_msg2_main(overlayWin, "addSubview:", label, 0, 0, 0);
        created = true;
    }
    // Clear effects left by builds 20/21 when reusing their overlay.
    if (!created) {
        quickloader_clear_date_effects(label);
        quickloader_clear_date_effects(overlayWin);
    }
    bool backdropMode = (colorMode == 5);
    bool backdropOK = quickloader_apply_date_backdrop(overlayWin, label,
                                                      overlayW, overlayH, backdropMode);
    if (!backdropMode || !backdropOK) quickloader_set_date_blend(label, false);
    bool blendApplied = backdropMode && backdropOK && quickloader_set_date_blend(label, true);
    r_msg2_main(label, "setShadowColor:", 0, 0, 0, 0);
    // Keep labelColor dynamic so UIKit resolves it on appearance changes.
    uint64_t textColor = 0;
    if ((colorMode == 1 || (backdropMode && backdropOK)) && r_is_objc_ptr(UIColor)) {
        textColor = r_msg2_main(UIColor, "whiteColor", 0, 0, 0, 0);
    } else if (colorMode == 2 && r_is_objc_ptr(UIColor)) {
        textColor = r_msg2_main(UIColor, "blackColor", 0, 0, 0, 0);
    } else if ((colorMode == 0 || colorMode == 3 ||
                (colorMode == 5 && !backdropOK)) && r_is_objc_ptr(UIColor)) {
        textColor = r_msg2_main(UIColor, "labelColor", 0, 0, 0, 0);
    } else {
        textColor = r_msg2_main(clockView, "textColor", 0, 0, 0, 0);
        if (!r_is_objc_ptr(textColor) && r_is_objc_ptr(UIColor)) {
            textColor = r_msg2_main(UIColor, "whiteColor", 0, 0, 0, 0);
        }
    }
    if (r_is_objc_ptr(textColor)) r_msg2_main(label, "setTextColor:", textColor, 0, 0, 0);
    uint64_t UIFont = r_class("UIFont");
    if (r_is_objc_ptr(UIFont)) {
        double size = fontSize;
        double weight = 0.3;   // UIFontWeightSemibold
        uint64_t font = r_msg2_main_raw(UIFont,
            "systemFontOfSize:weight:",
            &size, sizeof(size), &weight, sizeof(weight),
            NULL, 0, NULL, 0);
        if (r_is_objc_ptr(font)) r_msg2_main(label, "setFont:", font, 0, 0, 0);
    }
    double labelFrame[4] = { 0.0, 0.0, overlayW, overlayH };
    r_msg2_main_raw(label, "setFrame:", labelFrame, sizeof(labelFrame),
                    NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(label, "setText:", textObj, 0, 0, 0);
    r_msg2_main(overlayWin, "setHidden:", 0, 0, 0, 0);
    uint64_t frontView = label;
    if (backdropMode && backdropOK) {
        uint64_t effectView = r_msg2_main(overlayWin, "viewWithTag:",
                                          kQuickLoaderDateEffectTag, 0, 0, 0);
        if (r_is_objc_ptr(effectView)) frontView = effectView;
    }
    r_msg2_main(overlayWin, "bringSubviewToFront:", frontView, 0, 0, 0);
    bool ok = r_last_main_ok();
    log_user("[SBSeconds] date overlay %s label=0x%llx win=0x%llx frame=%.1f,%.1f %.0fx%.0f base=%.1f,%.1f %.1fx%.1f conv=%d,%.1f,%.1f,%.1fx%.1f top=%.1f font=%.1f off=%.1f,%.1f color=%d backdrop=%d/%d text='%s'\n",
             created ? "installed" : "updated",
             (unsigned long long)label, (unsigned long long)overlayWin,
             overlayX, overlayY, overlayW, overlayH,
             baseRect.x, baseRect.y, baseRect.width, baseRect.height,
             converted ? 1 : 0, convertedRect.x, convertedRect.y,
             convertedRect.width, convertedRect.height,
             topArea, fontSize, xOffset, yOffset, colorMode,
             backdropOK ? 1 : 0, blendApplied ? 1 : 0,
             todayText.UTF8String ?: "");
    r_msg2(textObj, "release", 0, 0, 0, 0);
    if (!ok) return false;

    // Pre-schedule the next 30 midnight updates directly on the label. Each
    // invocation retains its date string; no process-side loop is needed.
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDateComponents *comp = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute |
                                             NSCalendarUnitSecond) fromDate:now];
    double sinceMidnight = (double)comp.hour * 3600.0 +
                           (double)comp.minute * 60.0 + (double)comp.second;
    int scheduled = 0;
    for (int offset = 1; offset <= 30; offset++) {
        NSDate *day = [cal dateByAddingUnit:NSCalendarUnitDay value:offset
                                     toDate:now options:0];
        if (!day) continue;
        NSString *dayText = [fmt stringFromDate:day];
        if (!dayText.length) continue;
        double delay = (double)offset * 86400.0 - sinceMidnight + 5.0;
        if (delay < 1.0) continue;
        uint64_t dayTextObj = r_nsstr_retained(dayText.UTF8String);
        if (!r_is_objc_ptr(dayTextObj)) continue;
        int rc = r_invoke_after_delay(label, "setText:", &dayTextObj,
                                      sizeof(dayTextObj), delay);
        r_msg2(dayTextObj, "release", 0, 0, 0, 0);
        if (rc == R_DELAY_SCHEDULED) scheduled++;
    }
    log_user("[SBSeconds] date overlay daily updates scheduled=%d\n", scheduled);
    return ok;
}

static bool quickloader_statusbar_clock_enable(bool showSeconds, bool withDate, double dateFontSize,
                                               double xOffset, double yOffset, int colorMode,
                                               bool nativeDateMode)
{
    uint64_t UIApplication = r_class("UIApplication");
    if (!r_is_objc_ptr(UIApplication)) return false;
    uint64_t app = r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0);
    if (!r_is_objc_ptr(app)) return false;

    uint64_t aggregator = 0;
    if (r_responds(app, "statusBarStateAggregator")) {
        aggregator = r_msg2_main(app, "statusBarStateAggregator", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(aggregator)) {
        uint64_t cls = r_class("SBStatusBarStateAggregator");
        if (r_is_objc_ptr(cls) && r_responds(cls, "sharedInstance")) {
            aggregator = r_msg2_main(cls, "sharedInstance", 0, 0, 0, 0);
        }
    }
    if (!r_is_objc_ptr(aggregator)) {
        log_user("[SBSeconds] status bar aggregator not found.\n");
        return false;
    }

    uint64_t key1 = r_nsstr_retained("_timeItemDateFormatter");
    uint64_t f1 = r_is_objc_ptr(key1) ? r_msg2(aggregator, "valueForKey:", key1, 0, 0, 0) : 0;
    if (r_is_objc_ptr(key1)) r_msg2(key1, "release", 0, 0, 0, 0);
    uint64_t key2 = r_nsstr_retained("_shortTimeItemDateFormatter");
    uint64_t f2 = r_is_objc_ptr(key2) ? r_msg2(aggregator, "valueForKey:", key2, 0, 0, 0) : 0;
    if (r_is_objc_ptr(key2)) r_msg2(key2, "release", 0, 0, 0, 0);

    bool use24 = true;
    uint64_t fmt = 0;
    if (r_is_objc_ptr(f1)) fmt = r_msg2(f1, "dateFormat", 0, 0, 0, 0);
    if (!r_is_objc_ptr(fmt) && r_is_objc_ptr(f2)) fmt = r_msg2(f2, "dateFormat", 0, 0, 0, 0);
    char existing[96] = {0};
    if (r_is_objc_ptr(fmt) && r_read_nsstring(fmt, existing, sizeof(existing))) {
        if (strstr(existing, "h") != NULL) use24 = false;
        if (strstr(existing, "H") != NULL || strstr(existing, "k") != NULL) use24 = true;
    }
    const char *timeFormat = showSeconds
        ? (use24 ? "HH:mm:ss" : "h:mm:ss")
        : (use24 ? "HH:mm" : "h:mm");
    char nativeFormat[64] = {0};
    const char *format = timeFormat;
    if (withDate && nativeDateMode) {
        snprintf(nativeFormat, sizeof(nativeFormat), "%s\nEEEE d/M", timeFormat);
        format = nativeFormat;
    }
    uint64_t formatStr = r_nsstr_retained(format);
    if (!r_is_objc_ptr(formatStr)) return false;

    uint64_t locale = 0;
    if (withDate) {
        uint64_t NSLocale = r_class("NSLocale");
        uint64_t localeId = r_nsstr_retained("vi_VN");
        if (r_is_objc_ptr(NSLocale) && r_is_objc_ptr(localeId)) {
            locale = r_msg2_main(NSLocale, "localeWithLocaleIdentifier:", localeId, 0, 0, 0);
        }
        if (r_is_objc_ptr(localeId)) r_msg2(localeId, "release", 0, 0, 0, 0);
    }

    bool patched = false;
    if (r_is_objc_ptr(f1)) {
        r_msg2(f1, "setDateFormat:", formatStr, 0, 0, 0);
        if (r_is_objc_ptr(locale)) r_msg2(f1, "setLocale:", locale, 0, 0, 0);
        patched = true;
    }
    if (r_is_objc_ptr(f2)) {
        r_msg2(f2, "setDateFormat:", formatStr, 0, 0, 0);
        if (r_is_objc_ptr(locale)) r_msg2(f2, "setLocale:", locale, 0, 0, 0);
        patched = true;
    }
    r_msg2(formatStr, "release", 0, 0, 0, 0);
    if (!patched) {
        log_user("[SBSeconds] no status bar time formatter found.\n");
        return false;
    }

    uint64_t clockView = 0;
    bool dateOK = false;
    r_msg2_main(aggregator, "_updateTimeItems", 0, 0, 0, 0);
    if (withDate && nativeDateMode) {
        clockView = quickloader_find_statusbar_clock();
        if (r_is_objc_ptr(clockView)) {
            QLRemoteRect frame = {0};
            bool haveFrame = r_msg2_main_struct_ret(clockView, "frame", &frame, sizeof(frame),
                                                    NULL, 0, NULL, 0, NULL, 0, NULL, 0);
            if (haveFrame) {
                r_msg2_main(clockView, "setNumberOfLines:", 2, 0, 0, 0);
                r_msg2_main(clockView, "setTextAlignment:", 1, 0, 0, 0);
                if (r_responds_main(clockView, "setLineBreakMode:"))
                    r_msg2_main(clockView, "setLineBreakMode:", 0, 0, 0, 0);
                // Let UIKit size the same native label from its two-line
                // formatter output rather than hard-coding a device geometry.
                if (r_responds_main(clockView, "sizeToFit"))
                    r_msg2_main(clockView, "sizeToFit", 0, 0, 0, 0);
                uint64_t ancestor = r_msg2_main(clockView, "superview", 0, 0, 0, 0);
                for (int depth = 1; depth <= 4 && r_is_objc_ptr(ancestor); depth++) {
                    QLRemoteRect parentFrame = {0};
                    bool hasParentFrame = r_msg2_main_struct_ret(
                        ancestor, "frame", &parentFrame, sizeof(parentFrame),
                        NULL, 0, NULL, 0, NULL, 0, NULL, 0);
                    bool clips = r_msg2_main(ancestor, "clipsToBounds", 0, 0, 0, 0) & 0xff;
                    log_user("[SBSeconds] native parent depth=%d frame=%.1f,%.1f %.1fx%.1f clips=%d frame_ok=%d\n",
                             depth, parentFrame.x, parentFrame.y, parentFrame.width,
                             parentFrame.height, clips ? 1 : 0, hasParentFrame ? 1 : 0);
                    ancestor = r_msg2_main(ancestor, "superview", 0, 0, 0, 0);
                }
                dateOK = r_last_main_ok();
                QLRemoteRect finalFrame = {0};
                bool haveFinalFrame = r_msg2_main_struct_ret(
                    clockView, "frame", &finalFrame, sizeof(finalFrame),
                    NULL, 0, NULL, 0, NULL, 0, NULL, 0);
                uint64_t shown = r_msg2_main(clockView, "text", 0, 0, 0, 0);
                char shownBuf[128] = {0};
                if (r_is_objc_ptr(shown) &&
                    r_read_nsstring(shown, shownBuf, sizeof(shownBuf))) {
                    for (size_t i = 0; shownBuf[i]; i++)
                        if (shownBuf[i] == '\n' || shownBuf[i] == '\r') shownBuf[i] = '|';
                    log_user("[SBSeconds] native clock frame=%.1f,%.1f %.1fx%.1f lines=2 text='%s'\n",
                             finalFrame.x, finalFrame.y, finalFrame.width, finalFrame.height, shownBuf);
                } else {
                    log_user("[SBSeconds] native clock frame=%.1f,%.1f %.1fx%.1f lines=2 text=(unreadable)\n",
                             finalFrame.x, finalFrame.y, finalFrame.width, finalFrame.height);
                }
                dateOK = dateOK && haveFinalFrame;
            }
        }
        uint64_t oldOverlayWin = 0;
        uint64_t oldOverlay = quickloader_find_overlay_label(app, &oldOverlayWin);
        if (r_is_objc_ptr(oldOverlay) && r_is_objc_ptr(oldOverlayWin))
            r_msg2_main(oldOverlayWin, "setHidden:", 1, 0, 0, 0);
        uint64_t oldInline = r_msg2_main(clockView, "viewWithTag:",
                                         kQuickLoaderOldDateOverlayTag, 0, 0, 0);
        if (r_is_objc_ptr(oldInline))
            r_msg2_main(oldInline, "setHidden:", 1, 0, 0, 0);
        log_user("[SBSeconds] native date layout=%s\n", dateOK ? "configured" : "clock-not-found");
    } else if (withDate) {
        clockView = quickloader_find_statusbar_clock();
        if (r_is_objc_ptr(clockView)) {
            dateOK = quickloader_statusbar_date_overlay(clockView, dateFontSize,
                                                        xOffset, yOffset, colorMode);
        }
        log_user("[SBSeconds] date overlay=%s\n", dateOK ? "ok" : "failed");
    }
    if (!gQuickLoaderStatusBarSecondsScheduled) {
        uint64_t timer = r_schedule_repeating_main(aggregator, "_updateTimeItems", 1.0);
        if (r_is_objc_ptr(timer)) {
            gQuickLoaderStatusBarSecondsScheduled = true;
            gQuickLoaderStatusBarSecondsTimer = timer;
        }
    }
    bool ok = gQuickLoaderStatusBarSecondsScheduled;
    log_user("[SBSeconds] format=%s 24h=%d timer=%s existing=%s\n",
             format, use24 ? 1 : 0, ok ? "scheduled" : "failed",
             existing[0] ? existing : "(unknown)");
    return ok;
}

static bool quickloader_statusbar_seconds_enable(void)
{
    return quickloader_statusbar_clock_enable(true, false, 11.0, 0.0, 0.0, 0, false);
}

static NSString * const kQuickLoaderHideHomeBarMaterialKitAssets =
    @"/System/Library/PrivateFrameworks/MaterialKit.framework/Assets.car";

// ==========================================
// 1: 64-Bit Pointer Translation Helpers
// ==========================================
static uint64_t js_to_uint64(JSValue *val) {
    if ([val isString]) {
        return strtoull([[val toString] UTF8String], NULL, 16);
    }
    return (uint64_t)[val toDouble];
}

static NSString* uint64_to_js(uint64_t val) {
    return [NSString stringWithFormat:@"0x%llx", val];
}

static NSMutableDictionary *quickloader_string_values_dictionary(id raw) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (![raw isKindOfClass:NSDictionary.class]) return out;
    [(NSDictionary *)raw enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
        (void)stop;
        if ([key isKindOfClass:NSString.class] && [obj isKindOfClass:NSString.class]) {
            out[key] = obj;
        }
    }];
    return out;
}

static NSString *quickloader_pref_string(NSDictionary *prefs, NSString *key) {
    if (![prefs isKindOfClass:NSDictionary.class] || ![key isKindOfClass:NSString.class]) return @"";
    id value = prefs[key];
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSString *quickloader_string_or_empty(id value) {
    return [value isKindOfClass:NSString.class] ? (NSString *)value : @"";
}

static BOOL quickloader_valid_identifier(NSString *name) {
    if (![name isKindOfClass:NSString.class] || name.length == 0) return NO;
    unichar first = [name characterAtIndex:0];
    if (![[NSCharacterSet letterCharacterSet] characterIsMember:first] && first != '_' && first != '$') return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$"];
    return [name rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

static NSString *quickloader_js_string_literal(NSString *value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[value ?: @""]
                                                   options:0
                                                     error:nil];
    NSString *arrayLiteral = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (arrayLiteral.length >= 2 && [arrayLiteral hasPrefix:@"["] && [arrayLiteral hasSuffix:@"]"]) {
        return [arrayLiteral substringWithRange:NSMakeRange(1, arrayLiteral.length - 2)];
    }
    return @"\"\"";
}

static NSString *quickloader_js_number_literal(NSString *value) {
    double number = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0.0;
    if (!isfinite(number)) number = 0.0;
    return [NSString stringWithFormat:@"%.12g", number];
}

static NSString * const kQuickLoaderSourceRepoURLKey = @"QuickLoaderSourceRepoURL";
static NSString * const kQuickLoaderSourceTweakIDKey = @"QuickLoaderSourceTweakID";

static NSString *quickloader_compiled_script_for_raw_script(NSString *rawScript,
                                                            NSMutableDictionary *values) {
    if (![rawScript isKindOfClass:NSString.class] || rawScript.length == 0) return nil;
    if (![values isKindOfClass:NSMutableDictionary.class]) values = [NSMutableDictionary dictionary];

    NSMutableString *finalScript = [NSMutableString stringWithString:@"//Variables injected by Cyanide\n"];
    NSArray *lines = [rawScript componentsSeparatedByString:@"\n"];
    for (NSString *line in lines) {
        if (![line containsString:@"@param:"]) continue;
        NSArray *parts = [line componentsSeparatedByString:@"|"];
        if (parts.count < 4) continue;

        NSArray *typeParts = [parts[0] componentsSeparatedByString:@"@param:"];
        if (typeParts.count < 2) continue;
        NSString *type = [quickloader_string_or_empty(typeParts[1]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *varName = [quickloader_string_or_empty(parts[1]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *defValue = [quickloader_string_or_empty(parts[3]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!quickloader_valid_identifier(varName)) continue;

        // A cleared text/color value is the user's choice: only a missing
        // (or non-string) value takes the default there.
        NSString *currentValue = quickloader_string_or_empty(values[varName]);
        BOOL emptyIsValue = [values[varName] isKindOfClass:NSString.class] &&
            ([type isEqualToString:@"text"] || [type isEqualToString:@"color"]);
        if (currentValue.length == 0 && !emptyIsValue) {
            currentValue = defValue;
            values[varName] = defValue ?: @"";
        }

        if ([type isEqualToString:@"switch"]) {
            [finalScript appendFormat:@"var %@ = %@;\n", varName, [currentValue boolValue] ? @"true" : @"false"];
        } else if ([type isEqualToString:@"text"] || [type isEqualToString:@"color"]) {
            [finalScript appendFormat:@"var %@ = %@;\n", varName, quickloader_js_string_literal(currentValue)];
        } else if ([type isEqualToString:@"slider"] || [type isEqualToString:@"number"]) {
            [finalScript appendFormat:@"var %@ = %@;\n", varName, quickloader_js_number_literal(currentValue)];
        }
    }

    [finalScript appendString:@"// --------------------------------------\n\n"];
    [finalScript appendString:rawScript];
    return finalScript;
}

// QuickLoader runs one script. When that slot goes to another repo tweak, to a
// local .js, or is cleared, the repo tweak that had it is not installed any
// more -- but its "installed version" key stayed, so Sources kept showing an
// update badge and an Update button for a tweak that was not installed (and
// tapping it replaced the current one). Pass the new owner, or nil for none.
void quickloader_forget_previous_repo_owner(NSString *newRepoURL, NSString *newTweakID) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *oldRepo = quickloader_string_or_empty([d stringForKey:kQuickLoaderSourceRepoURLKey]);
    NSString *oldID = quickloader_string_or_empty([d stringForKey:kQuickLoaderSourceTweakIDKey]);
    if (oldRepo.length == 0 || oldID.length == 0) return;
    if ([oldRepo isEqualToString:newRepoURL ?: @""] && [oldID isEqualToString:newTweakID ?: @""]) return;
    [d removeObjectForKey:repotweaks_installed_version_key(oldRepo, oldID)];
}

static bool quickloader_save_repo_tweak_internal(NSString *repoURL,
                                                 NSString *tweakID,
                                                 NSString *displayName,
                                                 NSString *rawScript,
                                                 NSDictionary *values,
                                                 BOOL logQueued) {
    NSString *safeRepo = quickloader_string_or_empty(repoURL);
    NSString *safeID = quickloader_string_or_empty(tweakID);
    NSString *safeName = quickloader_string_or_empty(displayName);
    if (safeRepo.length == 0 || safeID.length == 0 || rawScript.length == 0) return false;

    NSMutableDictionary *mutableValues = quickloader_string_values_dictionary(values);
    NSString *compiled = quickloader_compiled_script_for_raw_script(rawScript, mutableValues);
    if (compiled.length == 0) return false;

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    quickloader_forget_previous_repo_owner(safeRepo, safeID);
    [d setObject:safeName.length ? safeName : safeID forKey:@"QuickLoaderSourceScriptName"];
    [d setObject:rawScript forKey:@"QuickLoaderSourceRawJS"];
    [d setObject:mutableValues forKey:@"QuickLoaderSourceValues"];
    [d setObject:safeRepo forKey:kQuickLoaderSourceRepoURLKey];
    [d setObject:safeID forKey:kQuickLoaderSourceTweakIDKey];
    [d setObject:compiled forKey:@"QuickLoaderSavedJS"];
    [d setObject:mutableValues forKey:repotweaks_values_defaults_key(safeRepo, safeID)];
    [d synchronize];
    if (logQueued) {
        log_user("[QuickLoader] Queued repo package: %s\n", (safeName.length ? safeName : safeID).UTF8String);
    }
    return true;
}

bool quickloader_save_repo_tweak(NSString *repoURL,
                                 NSString *tweakID,
                                 NSString *displayName,
                                 NSString *rawScript,
                                 NSDictionary *values) {
    return quickloader_save_repo_tweak_internal(repoURL,
                                                tweakID,
                                                displayName,
                                                rawScript,
                                                values,
                                                YES);
}

bool quickloader_is_repo_tweak_installed(NSString *repoURL, NSString *tweakID) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *safeRepo = quickloader_string_or_empty(repoURL);
    NSString *safeID = quickloader_string_or_empty(tweakID);
    if (safeRepo.length == 0 || safeID.length == 0) return false;
    return [[d stringForKey:kQuickLoaderSourceRepoURLKey] isEqualToString:safeRepo] &&
           [[d stringForKey:kQuickLoaderSourceTweakIDKey] isEqualToString:safeID] &&
           [[d stringForKey:@"QuickLoaderSavedJS"] length] > 0;
}

void quickloader_clear_repo_tweak_if_matches(NSString *repoURL, NSString *tweakID) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *safeRepo = quickloader_string_or_empty(repoURL);
    NSString *safeID = quickloader_string_or_empty(tweakID);
    if (safeRepo.length == 0 || safeID.length == 0) return;
    BOOL activeMatch = quickloader_is_repo_tweak_installed(safeRepo, safeID);
    if (activeMatch) {
        // Stop before removing the ownership keys. Otherwise a running timer
        // can keep executing an orphaned script after the source disappears.
        quickloader_stop_in_session();
        [d setBool:NO forKey:kSettingsQuickLoaderEnabled];
        settings_mark_tweak_needs_apply(kSettingsQuickLoaderEnabled);
    }
    if (activeMatch) {
        [d removeObjectForKey:@"QuickLoaderSourceScriptName"];
        [d removeObjectForKey:@"QuickLoaderSourceRawJS"];
        [d removeObjectForKey:@"QuickLoaderSourceValues"];
        [d removeObjectForKey:kQuickLoaderSourceRepoURLKey];
        [d removeObjectForKey:kQuickLoaderSourceTweakIDKey];
        [d removeObjectForKey:@"QuickLoaderSavedJS"];
    }
    // PackageQueue uses this URL-scoped key to decide whether a repo package is
    // installed. Source deletion must clear it even when QuickLoader was not the
    // currently selected package.
    [d removeObjectForKey:repotweaks_installed_version_key(safeRepo, safeID)];
    [d synchronize];
}

bool quickloader_is_driven_by_repo_tweak(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *repoURL = quickloader_string_or_empty([d stringForKey:kQuickLoaderSourceRepoURLKey]);
    return repoURL.length > 0;
}

bool quickloader_refresh_active_repo_tweak(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *repoURL = quickloader_string_or_empty([d stringForKey:kQuickLoaderSourceRepoURLKey]);
    NSString *tweakID = quickloader_string_or_empty([d stringForKey:kQuickLoaderSourceTweakIDKey]);
    if (repoURL.length == 0 || tweakID.length == 0) return false;

    // Run the copy the user installed or last updated (Package's install path
    // stores it through quickloader_save_repo_tweak), not the source cache. The
    // cache is rewritten by every source refresh -- at launch and every three
    // hours -- so reading it here made a changed script run on the next Apply
    // with no badge and no tap, although repo updates are meant to be
    // user-driven (see PackageShouldAutoQueueForApply). A newer cached script
    // now only shows as an update (quickloader_repo_tweak_has_changed_script).
    NSString *rawScript = [d stringForKey:@"QuickLoaderSourceRawJS"];
    if (rawScript.length == 0) {
        // State from before the installed copy was kept: fall back to the
        // cache once; the save below then records it as the installed copy.
        rawScript = [d stringForKey:repotweaks_script_defaults_key(repoURL, tweakID)];
        if (rawScript.length == 0) {
            log_user("[QuickLoader] Selected repo package script is missing; refresh its source first.\n");
            return false;
        }
        if (!repotweaks_cached_script_is_current(repoURL, tweakID)) {
            log_user("[QuickLoader] Selected repo package script is out of date (its download failed); "
                     "refresh its source first.\n");
            return false;
        }
    }

    NSDictionary *values = [d dictionaryForKey:repotweaks_values_defaults_key(repoURL, tweakID)] ?: @{};
    NSString *displayName = [d stringForKey:@"QuickLoaderSourceScriptName"];
    return quickloader_save_repo_tweak_internal(repoURL,
                                                tweakID,
                                                displayName.length ? displayName : tweakID,
                                                rawScript,
                                                values,
                                                NO);
}


bool quickloader_repo_tweak_has_changed_script(NSString *repoURL, NSString *tweakID) {
    // Only the installed tweak has a pinned copy to compare against.
    if (!quickloader_is_repo_tweak_installed(repoURL, tweakID)) return false;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *installed = [d stringForKey:@"QuickLoaderSourceRawJS"];
    NSString *cached = [d stringForKey:repotweaks_script_defaults_key(repoURL, tweakID)];
    if (installed.length == 0 || cached.length == 0) return false;
    // A cache whose download failed is not an update to offer.
    if (!repotweaks_cached_script_is_current(repoURL, tweakID)) return false;
    return ![installed isEqualToString:cached];
}

// ==========================================
// Global variables for js daemon and kill switch
// ==========================================
static JSContext *g_quickloader_context = nil;
static NSMutableDictionary *g_quickloader_timers = nil;
static int g_quickloader_timer_id = 0;

static int g_quickloader_shutting_down = 0;
static char g_quickloader_queue_key;
static pthread_mutex_t g_quickloader_queue_lock = PTHREAD_MUTEX_INITIALIZER;
static dispatch_queue_t g_quickloader_queue = nil;
static uint64_t g_quickloader_generation = 1;

static dispatch_queue_t quickloader_create_js_queue_locked(void) {
    NSString *label = [NSString stringWithFormat:@"com.zeroxjf.cyanide.quickloader.js.%llu",
                       (unsigned long long)g_quickloader_generation];
    dispatch_queue_t q = dispatch_queue_create(label.UTF8String, DISPATCH_QUEUE_SERIAL);
    dispatch_queue_set_specific(q, &g_quickloader_queue_key, &g_quickloader_queue_key, NULL);
    return q;
}

static dispatch_queue_t quickloader_js_queue(void) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    if (!g_quickloader_queue) {
        g_quickloader_queue = quickloader_create_js_queue_locked();
    }
    dispatch_queue_t q = g_quickloader_queue;
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return q;
}

static uint64_t quickloader_current_generation(void) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    uint64_t generation = g_quickloader_generation;
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return generation;
}

static void quickloader_set_shutting_down(BOOL shuttingDown) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    g_quickloader_shutting_down = shuttingDown ? 1 : 0;
    pthread_mutex_unlock(&g_quickloader_queue_lock);
}

static uint64_t quickloader_begin_run_generation(void) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    g_quickloader_generation++;
    if (g_quickloader_generation == 0) g_quickloader_generation = 1;
    g_quickloader_shutting_down = 0;
    if (!g_quickloader_queue) {
        g_quickloader_queue = quickloader_create_js_queue_locked();
    }
    uint64_t generation = g_quickloader_generation;
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return generation;
}

static BOOL quickloader_generation_is_current(uint64_t generation) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    BOOL current = (generation == g_quickloader_generation);
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return current;
}

static BOOL quickloader_generation_is_active(uint64_t generation) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    BOOL active = !g_quickloader_shutting_down && generation == g_quickloader_generation;
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return active;
}

static void quickloader_cancel_timer_sources(NSArray *sources) {
    for (id timerSource in sources) {
        if (timerSource) dispatch_source_cancel((dispatch_source_t)timerSource);
    }
}

// The caller must hold g_quickloader_queue_lock. Clearing the registry while
// the lock is held prevents an old timer callback from racing the abandoning
// thread; cancellation itself happens after the lock is released.
static NSArray *quickloader_detach_timer_sources_locked(NSMutableDictionary *registry) {
    if (!registry) return @[];

    NSMutableArray *sources = [NSMutableArray array];
    [sources addObjectsFromArray:registry.allValues];
    [registry removeAllObjects];
    return [sources copy];
}

static NSArray *quickloader_replace_timer_registry(NSMutableDictionary *newRegistry) {
    NSArray *oldSources = nil;
    pthread_mutex_lock(&g_quickloader_queue_lock);
    NSMutableDictionary *oldRegistry = g_quickloader_timers;
    g_quickloader_timers = newRegistry;
    oldSources = quickloader_detach_timer_sources_locked(oldRegistry);
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return oldSources;
}

static int quickloader_next_timer_id(uint64_t generation) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    int timerID = 0;
    if (!g_quickloader_shutting_down && generation == g_quickloader_generation) {
        timerID = ++g_quickloader_timer_id;
        if (timerID == 0) timerID = ++g_quickloader_timer_id;
    }
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return timerID;
}

static BOOL quickloader_register_timer(uint64_t generation,
                                       NSMutableDictionary *timers,
                                       NSNumber *timerID,
                                       dispatch_source_t timer) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    BOOL active = !g_quickloader_shutting_down && generation == g_quickloader_generation;
    if (active) timers[timerID] = timer;
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return active;
}

static dispatch_source_t quickloader_remove_timer(NSMutableDictionary *timers,
                                                  NSNumber *timerID) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    id timerSource = timers[timerID];
    if (timerSource) [timers removeObjectForKey:timerID];
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return (dispatch_source_t)timerSource;
}

static void quickloader_abandon_js_queue_after_timeout(const char *reason, BOOL shuttingDown) {
    NSMutableDictionary *abandonedRegistry = nil;
    NSArray *abandonedSources = nil;

    pthread_mutex_lock(&g_quickloader_queue_lock);
    g_quickloader_generation++;
    if (g_quickloader_generation == 0) g_quickloader_generation = 1;
    g_quickloader_shutting_down = shuttingDown ? 1 : 0;
    abandonedRegistry = g_quickloader_timers;
    g_quickloader_timers = nil;
    abandonedSources = quickloader_detach_timer_sources_locked(abandonedRegistry);
    g_quickloader_queue = quickloader_create_js_queue_locked();
    g_quickloader_context = nil;
    pthread_mutex_unlock(&g_quickloader_queue_lock);

    // Do not enqueue cleanup on the old queue: it is the queue that timed out.
    // The generation was invalidated before these sources were cancelled.
    quickloader_cancel_timer_sources(abandonedSources);
    log_user("[QuickLoader] Abandoned wedged JS queue after %s; future runs will use a fresh queue.\n",
             reason ? reason : "timeout");
}

static bool quickloader_perform_sync_timeout(dispatch_block_t block, int64_t timeoutNsec) {
    if (!block) return true;
    if (dispatch_get_specific(&g_quickloader_queue_key)) {
        block();
        return true;
    }

    dispatch_semaphore_t sema = dispatch_semaphore_create(0);
    dispatch_async(quickloader_js_queue(), ^{
        block();
        dispatch_semaphore_signal(sema);
    });
    dispatch_time_t deadline = timeoutNsec < 0
        ? DISPATCH_TIME_FOREVER
        : dispatch_time(DISPATCH_TIME_NOW, timeoutNsec);
    return dispatch_semaphore_wait(sema, deadline) == 0;
}


static uint64_t quickloader_find_flag_window(uint64_t app)
{
    uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
    if (!r_is_objc_ptr(windows)) return 0;
    uint64_t count = r_msg2_main(windows, "count", 0, 0, 0, 0);
    if (count == 0 || count > 32) return 0;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t win = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
        if (!r_is_objc_ptr(win)) continue;
        if ((int64_t)r_msg2_main(win, "tag", 0, 0, 0, 0) ==
            (int64_t)kQuickLoaderFlagOverlayTag) return win;
    }
    return 0;
}

static bool quickloader_vietnam_flag_overlay(void)
{
    uint64_t appClass = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(appClass)
        ? r_msg2_main(appClass, "sharedApplication", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(app)) {
        log_user("[QuickLoader] flag overlay: sharedApplication unavailable\n");
        return false;
    }
    uint64_t existing = quickloader_find_flag_window(app);
    if (r_is_objc_ptr(existing)) {
        r_msg2_main(existing, "setHidden:", 0, 0, 0, 0);
        log_user("[QuickLoader] flag overlay already present win=0x%llx\n",
                 (unsigned long long)existing);
        return r_last_main_ok();
    }

    uint64_t scene = r_main_window_scene();
    if (!r_is_objc_ptr(scene) && r_responds(app, "keyWindow")) {
        uint64_t keyWin = r_msg2_main(app, "keyWindow", 0, 0, 0, 0);
        if (r_is_objc_ptr(keyWin))
            scene = r_msg2_main(keyWin, "windowScene", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(scene)) {
        log_user("[QuickLoader] flag overlay: window scene not found\n");
        return false;
    }

    uint64_t UIWindowClass = r_class("UIWindow");
    uint64_t UIImageClass = r_class("UIImage");
    uint64_t UIImageViewClass = r_class("UIImageView");
    uint64_t UIColorClass = r_class("UIColor");
    uint64_t numberClass = r_class("NSNumber");
    uint64_t animationClass = r_class("CABasicAnimation");
    if (!r_is_objc_ptr(UIWindowClass) || !r_is_objc_ptr(UIImageClass) ||
        !r_is_objc_ptr(UIImageViewClass) || !r_is_objc_ptr(numberClass) ||
        !r_is_objc_ptr(animationClass)) {
        log_user("[QuickLoader] flag overlay: classes unavailable\n");
        return false;
    }
    NSString *imagePath = [NSBundle.mainBundle pathForResource:@"revealer_squircle"
                                                         ofType:@"png"];
    if (imagePath.length == 0) {
        log_user("[QuickLoader] flag overlay: revealer_squircle.png missing\n");
        return false;
    }

    QLRemoteRect bounds = { 0.0, 0.0, 430.0, 932.0 };
    uint64_t screenClass = r_class("UIScreen");
    uint64_t screen = r_is_objc_ptr(screenClass)
        ? r_msg2_main(screenClass, "mainScreen", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(screen)) {
        QLRemoteRect b = {0};
        if (r_msg2_main_struct_ret(screen, "bounds", &b, sizeof(b),
                                   NULL, 0, NULL, 0, NULL, 0, NULL, 0) &&
            b.width >= 200.0 && b.height >= 400.0) {
            bounds = b;
        }
    }

    uint64_t winAlloc = r_msg2_main(UIWindowClass, "alloc", 0, 0, 0, 0);
    uint64_t overlayWin = r_is_objc_ptr(winAlloc)
        ? r_msg2_main(winAlloc, "initWithWindowScene:", scene, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(overlayWin)) {
        log_user("[QuickLoader] flag overlay: UIWindow create failed\n");
        return false;
    }
    r_msg2_main(overlayWin, "setTag:", kQuickLoaderFlagOverlayTag, 0, 0, 0);
    if (r_is_objc_ptr(UIColorClass)) {
        uint64_t clear = r_msg2_main(UIColorClass, "clearColor", 0, 0, 0, 0);
        if (r_is_objc_ptr(clear))
            r_msg2_main(overlayWin, "setBackgroundColor:", clear, 0, 0, 0);
    }
    double level = kQuickLoaderFlagWindowLevel;
    r_msg2_main_raw(overlayWin, "setWindowLevel:", &level, sizeof(level),
                    NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(overlayWin, "setUserInteractionEnabled:", 0, 0, 0, 0);
    if (r_responds_main(overlayWin, "_setWindowIgnoresHitTest:")) {
        r_msg2_main(overlayWin, "_setWindowIgnoresHitTest:", 1, 0, 0, 0);
    }
    r_msg2_main_raw(overlayWin, "setFrame:", &bounds, sizeof(bounds),
                    NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(overlayWin, "setHidden:", 1, 0, 0, 0);

    uint64_t pathStr = r_nsstr_retained(imagePath.UTF8String ?: "");
    uint64_t image = 0;
    if (r_is_objc_ptr(pathStr)) {
        image = r_msg2_main(UIImageClass, "imageWithContentsOfFile:",
                            pathStr, 0, 0, 0);
        r_msg2(pathStr, "release", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(image)) {
        uint64_t symbolName = r_nsstr_retained("flag.fill");
        if (r_is_objc_ptr(symbolName)) {
            image = r_msg2_main(UIImageClass, "systemImageNamed:",
                                symbolName, 0, 0, 0);
            r_msg2(symbolName, "release", 0, 0, 0, 0);
        }
    }
    if (!r_is_objc_ptr(image)) {
        r_msg2_main(overlayWin, "setHidden:", 1, 0, 0, 0);
        log_user("[QuickLoader] flag overlay: image load failed\n");
        return false;
    }

    uint64_t ivAlloc = r_msg2_main(UIImageViewClass, "alloc", 0, 0, 0, 0);
    uint64_t imageView = r_is_objc_ptr(ivAlloc)
        ? r_msg2_main(ivAlloc, "initWithImage:", image, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(imageView)) {
        r_msg2_main(overlayWin, "setHidden:", 1, 0, 0, 0);
        log_user("[QuickLoader] flag overlay: UIImageView create failed\n");
        return false;
    }
    const double flagSize = 50.0;
    double startX = 40.0;
    double startY = 90.0;
    double endX = bounds.width - 40.0 - flagSize;
    double endY = bounds.height - 140.0 - flagSize;
    if (endX < startX + 40.0) endX = startX + 40.0;
    if (endY < startY + 40.0) endY = startY + 40.0;
    QLRemoteRect imageFrame = { startX, startY, flagSize, flagSize };
    r_msg2_main(imageView, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main_raw(imageView, "setFrame:", &imageFrame, sizeof(imageFrame),
                    NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(overlayWin, "addSubview:", imageView, 0, 0, 0);
    r_msg2_main(overlayWin, "setHidden:", 0, 0, 0, 0);

    uint64_t layer = r_msg2_main(imageView, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) {
        log_user("[QuickLoader] flag overlay: layer unavailable\n");
        return false;
    }
    int cx0 = (int)(startX + flagSize / 2.0);
    int cx1 = (int)(endX + flagSize / 2.0);
    int cy0 = (int)(startY + flagSize / 2.0);
    int cy1 = (int)(endY + flagSize / 2.0);

    // Horizontal bounce: 2.4 s per leg, autoreverses forever (10^9 s).
    uint64_t keyPathX = r_nsstr_retained("position.x");
    uint64_t animX = r_is_objc_ptr(keyPathX)
        ? r_msg2_main(animationClass, "animationWithKeyPath:", keyPathX, 0, 0, 0) : 0;
    if (r_is_objc_ptr(keyPathX)) r_msg2(keyPathX, "release", 0, 0, 0, 0);
    if (r_is_objc_ptr(animX)) {
        uint64_t fromX = r_msg2_main(numberClass, "numberWithInt:", (uint64_t)cx0, 0, 0, 0);
        uint64_t toX = r_msg2_main(numberClass, "numberWithInt:", (uint64_t)cx1, 0, 0, 0);
        if (r_is_objc_ptr(fromX)) r_msg2_main(animX, "setFromValue:", fromX, 0, 0, 0);
        if (r_is_objc_ptr(toX)) r_msg2_main(animX, "setToValue:", toX, 0, 0, 0);
        double durationX = 2.4;
        double repeat = 1000000000.0;
        r_msg2_main_raw(animX, "setDuration:", &durationX, sizeof(durationX),
                        NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main_raw(animX, "setRepeatDuration:", &repeat, sizeof(repeat),
                        NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main(animX, "setAutoreverses:", 1, 0, 0, 0);
        uint64_t keyX = r_nsstr_retained("x");
        if (r_is_objc_ptr(keyX)) {
            r_msg2_main(layer, "addAnimation:forKey:", animX, keyX, 0, 0);
            r_msg2(keyX, "release", 0, 0, 0, 0);
        }
    }

    // Vertical bounce: 3.2 s per leg, autoreverses forever (10^9 s).
    uint64_t keyPathY = r_nsstr_retained("position.y");
    uint64_t animY = r_is_objc_ptr(keyPathY)
        ? r_msg2_main(animationClass, "animationWithKeyPath:", keyPathY, 0, 0, 0) : 0;
    if (r_is_objc_ptr(keyPathY)) r_msg2(keyPathY, "release", 0, 0, 0, 0);
    if (r_is_objc_ptr(animY)) {
        uint64_t fromY = r_msg2_main(numberClass, "numberWithInt:", (uint64_t)cy0, 0, 0, 0);
        uint64_t toY = r_msg2_main(numberClass, "numberWithInt:", (uint64_t)cy1, 0, 0, 0);
        if (r_is_objc_ptr(fromY)) r_msg2_main(animY, "setFromValue:", fromY, 0, 0, 0);
        if (r_is_objc_ptr(toY)) r_msg2_main(animY, "setToValue:", toY, 0, 0, 0);
        double durationY = 3.2;
        double repeat = 1000000000.0;
        r_msg2_main_raw(animY, "setDuration:", &durationY, sizeof(durationY),
                        NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main_raw(animY, "setRepeatDuration:", &repeat, sizeof(repeat),
                        NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main(animY, "setAutoreverses:", 1, 0, 0, 0);
        uint64_t keyY = r_nsstr_retained("y");
        if (r_is_objc_ptr(keyY)) {
            r_msg2_main(layer, "addAnimation:forKey:", animY, keyY, 0, 0);
            r_msg2(keyY, "release", 0, 0, 0, 0);
        }
    }

    bool ok = r_is_objc_ptr(animX) && r_is_objc_ptr(animY) && r_last_main_ok();
    log_user("[QuickLoader] flag overlay %s win=0x%llx imageView=0x%llx frame=%.0f,%.0f bounds=%.0fx%.0f\n",
             ok ? "installed" : "failed",
             (unsigned long long)overlayWin, (unsigned long long)imageView,
             startX, startY, bounds.width, bounds.height);
    return ok;
}

// ==========================================
// Session init with auto-load default settings
// ==========================================
bool quickloader_apply_in_session() {
    quickloader_set_shutting_down(NO);

    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *activeRepoURL = quickloader_string_or_empty([d stringForKey:kQuickLoaderSourceRepoURLKey]);
    NSString *activeTweakID = quickloader_string_or_empty([d stringForKey:kQuickLoaderSourceTweakIDKey]);
    NSString *activeName = quickloader_string_or_empty([d stringForKey:@"QuickLoaderSourceScriptName"]);
    BOOL hasRepoPackage = activeRepoURL.length > 0 && activeTweakID.length > 0;

    if (hasRepoPackage) {
        log_user("[QuickLoader] Active session detected. Checking selected repo package: %s...\n",
                 (activeName.length ? activeName : activeTweakID).UTF8String);
        if (!quickloader_refresh_active_repo_tweak()) {
            return false;
        }
    } else {
        log_user("[QuickLoader] Active session detected. Checking manually selected JS tweak...\n");
    }

    NSString *savedJS = [d stringForKey:@"QuickLoaderSavedJS"];

    if (savedJS && savedJS.length > 0) {

        // ===============================================================
        // auto-loading default settings
        // ===============================================================
        NSMutableDictionary *savedValues = quickloader_string_values_dictionary([d dictionaryForKey:@"QuickLoaderSourceValues"]);
        BOOL didUpdateDefaults = NO;

        NSArray *lines = [savedJS componentsSeparatedByString:@"\n"];
        for (NSString *line in lines) {
            if ([line containsString:@"@param:"]) {
                NSArray *parts = [line componentsSeparatedByString:@"|"];
                if (parts.count >= 4) {
                    //extracting variable name and default
                    NSString *varName = [parts[1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                    NSString *defValue = [parts[3] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                    if (!quickloader_valid_identifier(varName)) {
                        log_user("[QuickLoader] Skipping invalid parameter name: %s\n", varName.UTF8String);
                        continue;
                    }

                    //if new, use .js default values
                    if (!savedValues[varName]) {
                        savedValues[varName] = defValue;
                        didUpdateDefaults = YES;
                    }
                }
            }
        }

        //if defaults found, saves them in memory
        if (didUpdateDefaults) {
            [d setObject:savedValues forKey:@"QuickLoaderSourceValues"];
            [d synchronize];
        }
        // ===============================================================

        if (hasRepoPackage) {
            log_user("[QuickLoader] Executing repo package: %s\n",
                     (activeName.length ? activeName : activeTweakID).UTF8String);
        } else {
            log_user("[QuickLoader] Executing user-provided JS file...\n");
        }
        bool runOK = quickloader_run_js_string(savedJS);
        if (runOK && [d boolForKey:kQuickLoaderVietnamFlagEnabledKey]) {
            bool flagOK = quickloader_vietnam_flag_overlay();
            log_user("[QuickLoader] Vietnam flag overlay companion: %s\n",
                     flagOK ? "ok" : "failed");
        }
        if (runOK && quickloader_ios27_safe_mode()) {
            log_user("[QuickLoader] iOS 27 safe mode: one-shot script finished; releasing JS context.\n");
            quickloader_stop_in_session();
            if (gQuickLoaderStatusBarSecondsScheduled) {
                log_user("[QuickLoader] SpringBoard status bar seconds timer stays active until respring.\n");
            }
        }
        return runOK;
    } else {
        log_user("[QuickLoader] No JS file loaded.\n");
    }

    return false;
}

// ==========================================
// Javascript interpreter engine
// ==========================================
bool quickloader_run_js_string(NSString *jsCode) {
    if (!jsCode || jsCode.length == 0) return false;

    __block bool ok = true;
    uint64_t runGeneration = quickloader_begin_run_generation();
    bool completed = quickloader_perform_sync_timeout(^{
        if (!quickloader_generation_is_current(runGeneration)) return;
        log_user("[JS Engine] Initializing long-living environment...\n");

        NSMutableDictionary *timers = [[NSMutableDictionary alloc] init];
        NSArray *oldTimerSources = quickloader_replace_timer_registry(timers);
        quickloader_cancel_timer_sources(oldTimerSources);

        JSContext *context = [[JSContext alloc] init];
        pthread_mutex_lock(&g_quickloader_queue_lock);
        BOOL contextInstalled = !g_quickloader_shutting_down && runGeneration == g_quickloader_generation;
        if (contextInstalled) g_quickloader_context = context;
        pthread_mutex_unlock(&g_quickloader_queue_lock);
        if (!contextInstalled) return;

        context.exceptionHandler = ^(JSContext *ctx, JSValue *exception) {
            log_user("[JS ERROR] %s\n", [[exception toString] UTF8String]);
        };

        // Timers target the same serial queue as the JSContext. JavaScriptCore
        // contexts are not safe to touch concurrently, and SpringBoard
        // RemoteCall state is single-session by design.
        context[@"setInterval"] = ^JSValue*(JSValue *func, JSValue *delay) {
            if (!quickloader_generation_is_active(runGeneration)) return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            if (quickloader_ios27_safe_mode()) {
                static BOOL loggedInterval;
                if (!loggedInterval) {
                    loggedInterval = YES;
                    log_user("[QuickLoader] Timers are disabled in iOS 27 safe mode (one-shot scripts only).\n");
                }
                return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            }
            int tId = quickloader_next_timer_id(runGeneration);
            if (tId == 0) return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            uint64_t ms = [delay toUInt32];
            if (ms < 16) ms = 16;

            dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, quickloader_js_queue());
            dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, ms * NSEC_PER_MSEC), ms * NSEC_PER_MSEC, (ms / 10) * NSEC_PER_MSEC);
            dispatch_source_set_event_handler(timer, ^{
                if (quickloader_generation_is_active(runGeneration)) {
                    [func callWithArguments:@[]];
                }
            });

            dispatch_resume(timer);
            if (!quickloader_register_timer(runGeneration, timers, @(tId), timer)) {
                dispatch_source_cancel(timer);
                return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            }
            return [JSValue valueWithInt32:tId inContext:[JSContext currentContext]];
        };

        context[@"clearInterval"] = ^(JSValue *timerId) {
            if (!quickloader_generation_is_active(runGeneration)) return;
            int tId = [timerId toInt32];
            dispatch_source_t timer = quickloader_remove_timer(timers, @(tId));
            if (timer) {
                dispatch_source_cancel(timer);
            }
        };

        context[@"setTimeout"] = ^JSValue*(JSValue *func, JSValue *delay) {
            if (!quickloader_generation_is_active(runGeneration)) return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            if (quickloader_ios27_safe_mode()) {
                static BOOL loggedTimeout;
                if (!loggedTimeout) {
                    loggedTimeout = YES;
                    log_user("[QuickLoader] Timers are disabled in iOS 27 safe mode (one-shot scripts only).\n");
                }
                return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            }
            int tId = quickloader_next_timer_id(runGeneration);
            if (tId == 0) return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            uint64_t ms = [delay toUInt32];

            dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, quickloader_js_queue());
            dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, ms * NSEC_PER_MSEC), DISPATCH_TIME_FOREVER, 0);
            dispatch_source_set_event_handler(timer, ^{
                if (quickloader_generation_is_active(runGeneration)) {
                    [func callWithArguments:@[]];
                }
                dispatch_source_cancel(timer);
                (void)quickloader_remove_timer(timers, @(tId));
            });

            dispatch_resume(timer);
            if (!quickloader_register_timer(runGeneration, timers, @(tId), timer)) {
                dispatch_source_cancel(timer);
                return [JSValue valueWithInt32:0 inContext:[JSContext currentContext]];
            }
            return [JSValue valueWithInt32:tId inContext:[JSContext currentContext]];
        };

        context[@"clearTimeout"] = ^(JSValue *timerId) {
            if (!quickloader_generation_is_active(runGeneration)) return;
            int tId = [timerId toInt32];
            dispatch_source_t timer = quickloader_remove_timer(timers, @(tId));
            if (timer) {
                dispatch_source_cancel(timer);
            }
        };

        //Bridge ipc core (safe with kill-switch)
        context[@"log"] = ^(NSString *msg) {
            if (!quickloader_generation_is_active(runGeneration)) return;
            log_user("[JS] %s\n", [msg UTF8String]);
        };

        // Native fork helper for the status bar seconds experiment.
        context[@"sb_seconds_enable"] = ^NSNumber*() {
            if (!quickloader_generation_is_active(runGeneration)) return @(NO);
            return @(quickloader_statusbar_seconds_enable());
        };

        // Optional second line under the clock: "Th? Ba 29/12".
        context[@"sb_clock_enable"] = ^NSNumber*(JSValue *seconds, JSValue *date,
                                                 JSValue *dateFontSize, JSValue *xOffValue,
                                                 JSValue *yOffValue, JSValue *colorModeValue,
                                                 JSValue *nativeDateValue) {
            if (!quickloader_generation_is_active(runGeneration)) return @(NO);
            bool showSeconds = [seconds isUndefined] ? true : [seconds toBool];
            bool withDate = [date isUndefined] ? false : [date toBool];
            double fontSize = [dateFontSize isUndefined] ? 11.0 : [dateFontSize toDouble];
            double xOffset = [xOffValue isUndefined] ? 0.0 : [xOffValue toDouble];
            double yOffset = [yOffValue isUndefined] ? 0.0 : [yOffValue toDouble];
            int colorMode = [colorModeValue isUndefined] ? 0 : [colorModeValue toInt32];
            bool nativeDateMode = ![nativeDateValue isUndefined] && [nativeDateValue toBool];
            if (!(fontSize >= 8.0) || fontSize > 14.0) fontSize = 11.0;
            if (!(xOffset >= -80.0) || xOffset > 80.0) xOffset = 0.0;
            if (!(yOffset >= -40.0) || yOffset > 40.0) yOffset = 0.0;
            if (colorMode < 0 || colorMode > 5) colorMode = 0;
            log_user("[SBSeconds] clock requested seconds=%d date=%d font=%.1f off=%.1f,%.1f color=%d native=%d\n",
                     showSeconds ? 1 : 0, withDate ? 1 : 0, fontSize,
                     xOffset, yOffset, colorMode, nativeDateMode ? 1 : 0);
            return @(quickloader_statusbar_clock_enable(showSeconds, withDate, fontSize,
                                                        xOffset, yOffset, colorMode, nativeDateMode));
        };

        // Optional bouncing 50x50 circular Vietnam flag in the same session.
        context[@"sb_flag_enable"] = ^NSNumber*() {
            if (!quickloader_generation_is_active(runGeneration)) return @(NO);
            return @(quickloader_vietnam_flag_overlay());
        };

        context[@"dz_zero_system_file_page"] = ^NSNumber*(NSString *path, JSValue *offsetValue) {
            if (!quickloader_generation_is_active(runGeneration)) return @(NO);
            if (![path isKindOfClass:NSString.class] || path.length == 0) {
                log_user("[QuickLoader] dz_zero_system_file_page missing path.\n");
                return @(NO);
            }
            // Only the Hide Home Bar asset: this zeroes a page of a system
            // file in the page cache, so a script must not aim it elsewhere.
            if (![path isEqualToString:kQuickLoaderHideHomeBarMaterialKitAssets]) {
                log_user("[QuickLoader] dz_zero_system_file_page refused for %s (not allowlisted).\n",
                         path.UTF8String);
                return @(NO);
            }
            uint64_t offset = offsetValue ? js_to_uint64(offsetValue) : 0;
            // Only the page Hide Home Bar zeroes; see the same check in RepoTweaks.m.
            if (offset != 0) {
                log_user("[QuickLoader] dz_zero_system_file_page refused: only offset 0 is allowed.\n");
                return @(NO);
            }
            log_user("[QuickLoader] Stable page-zero request: %s offset=%llu\n",
                     path.UTF8String,
                     (unsigned long long)offset);
            int rc = zero_system_file_page(path.UTF8String, (off_t)offset);
            if (rc == 0 &&
                offset == 0 &&
                [path isEqualToString:kQuickLoaderHideHomeBarMaterialKitAssets]) {
                settings_note_hide_home_bar_respring_pending();
            }
            return @(rc == 0);
        };

        context[@"r_pref_num"] = ^NSNumber*(NSString *key) {
            if (!quickloader_generation_is_active(runGeneration)) return @(0);
            NSDictionary *prefs = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"QuickLoaderSourceValues"];
            return @([quickloader_pref_string(prefs, key) doubleValue]);
        };

        context[@"r_pref_str"] = ^NSString*(NSString *key) {
            if (!quickloader_generation_is_active(runGeneration)) return @"";
            NSDictionary *prefs = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"QuickLoaderSourceValues"];
            return quickloader_pref_string(prefs, key);
        };

        context[@"r_pref_bool"] = ^NSNumber*(NSString *key) {
            if (!quickloader_generation_is_active(runGeneration)) return @(0);
            NSDictionary *prefs = [[NSUserDefaults standardUserDefaults] dictionaryForKey:@"QuickLoaderSourceValues"];
            return @([quickloader_pref_string(prefs, key) boolValue]);
        };

        context[@"r_class"] = ^(NSString *className) {
            if (!quickloader_generation_is_active(runGeneration)) return uint64_to_js(0);
            uint64_t cls = r_class([className UTF8String]);
            return uint64_to_js(cls);
        };

        context[@"r_responds"] = ^() {
            if (!quickloader_generation_is_active(runGeneration)) return @(0);
            NSArray *args = [JSContext currentArguments];
            if (args.count < 2) return @(0);

            uint64_t target = js_to_uint64(args[0]);
            NSString *selector = [args[1] toString];
            return @(r_responds(target, [selector UTF8String]));
        };

        context[@"r_sel"] = ^NSString*(NSString *selName) {
            if (!quickloader_generation_is_active(runGeneration)) return uint64_to_js(0);
            if (![selName isKindOfClass:NSString.class]) return uint64_to_js(0);
            uint64_t selPtr = r_sel([selName UTF8String]);
            return uint64_to_js(selPtr);
        };

        context[@"r_msg2"] = ^() {
            if (!quickloader_generation_is_active(runGeneration)) return uint64_to_js(0);
            NSArray *args = [JSContext currentArguments];
            if (args.count < 2) return uint64_to_js(0);
            uint64_t target = js_to_uint64(args[0]);
            NSString *selector = [args[1] toString];

            uint64_t a1 = args.count > 2 ? js_to_uint64(args[2]) : 0;
            uint64_t a2 = args.count > 3 ? js_to_uint64(args[3]) : 0;
            uint64_t a3 = args.count > 4 ? js_to_uint64(args[4]) : 0;
            uint64_t a4 = args.count > 5 ? js_to_uint64(args[5]) : 0;

            uint64_t res = r_msg2(target, [selector UTF8String], a1, a2, a3, a4);
            return uint64_to_js(res);
        };

        context[@"r_msg2_main"] = ^() {
            if (!quickloader_generation_is_active(runGeneration)) return uint64_to_js(0);
            NSArray *args = [JSContext currentArguments];
            if (args.count < 2) return uint64_to_js(0);
            uint64_t target = js_to_uint64(args[0]);
            NSString *selector = [args[1] toString];

            uint64_t a1 = args.count > 2 ? js_to_uint64(args[2]) : 0;
            uint64_t a2 = args.count > 3 ? js_to_uint64(args[3]) : 0;
            uint64_t a3 = args.count > 4 ? js_to_uint64(args[4]) : 0;
            uint64_t a4 = args.count > 5 ? js_to_uint64(args[5]) : 0;

            uint64_t res = r_msg2_main(target, [selector UTF8String], a1, a2, a3, a4);
            return uint64_to_js(res);
        };

        context[@"r_nsstr"] = ^NSString*(NSString *str) {
            if (!quickloader_generation_is_active(runGeneration)) return uint64_to_js(0);
            if (!str) return uint64_to_js(0);
            uint64_t ptr = r_nsstr_retained([str UTF8String]);
            return uint64_to_js(ptr);
        };

        log_user("[JS Engine] Executing user script...\n");
        [context evaluateScript:jsCode];
        if (context.exception) {
            ok = false;
        } else {
            log_user("[JS Engine] Execution complete.\n");
        }
    }, 15 * NSEC_PER_SEC);

    if (!completed) {
        ok = false;
        quickloader_abandon_js_queue_after_timeout("run timeout", NO);
    }

    return ok;
}

// ==========================================
// Teardown engine
// ==========================================
bool quickloader_has_active_timers(void) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    bool active = !g_quickloader_shutting_down && g_quickloader_timers.count > 0;
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    return active;
}

void quickloader_request_stop(void) {
    pthread_mutex_lock(&g_quickloader_queue_lock);
    g_quickloader_shutting_down = 1;
    NSArray *sources = quickloader_detach_timer_sources_locked(g_quickloader_timers);
    pthread_mutex_unlock(&g_quickloader_queue_lock);
    quickloader_cancel_timer_sources(sources);
}

bool quickloader_stop_in_session(void) {
    //Order timers to stop
    quickloader_set_shutting_down(YES);
    uint64_t stopGeneration = quickloader_current_generation();

    bool stopped = quickloader_perform_sync_timeout(^{
        if (!quickloader_generation_is_current(stopGeneration)) return;
        log_user("[QuickLoader] Clean Up: Green light, safely stopping JS timer...\n");

        NSArray *sources = nil;
        pthread_mutex_lock(&g_quickloader_queue_lock);
        sources = quickloader_detach_timer_sources_locked(g_quickloader_timers);
        g_quickloader_context = nil;
        pthread_mutex_unlock(&g_quickloader_queue_lock);
        quickloader_cancel_timer_sources(sources);
    }, 2 * NSEC_PER_SEC);

    if (!stopped) {
        log_user("[QuickLoader] Clean Up timed out; the script may be stuck in a long-running loop.\n");
        quickloader_abandon_js_queue_after_timeout("cleanup timeout", YES);
    }

    return stopped;
}
