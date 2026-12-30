//
//  CyanideLanguage.m
//  Cyanide
//

#import "CyanideLanguage.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

NSString * const CyanideLanguageEnglish = @"en";
NSString * const CyanideLanguageSimplifiedChinese = @"zh-Hans";
NSString * const CyanideLanguagePreferenceKey = @"CyanideLanguageCode";

static NSString *gLanguageCode;
static NSDictionary<NSString *, NSString *> *gStrings;
static NSArray<NSDictionary *> *gPatterns;
static NSDictionary<NSString *, NSArray<NSDictionary *> *> *gFormatBuckets;
static NSArray<NSDictionary *> *gFormatWildcardPatterns;
static NSString * const kCyanideVietnameseOverlay = @"CyanideLocalizationOverlay-vi";

static NSCache<NSString *, NSString *> *CyanideLocalizationCache(void) {
    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 4096;
    });
    return cache;
}

NSArray<NSString *> *CyanideLanguageSupportedCodes(void) {
    return @[ CyanideLanguageEnglish, CyanideLanguageSimplifiedChinese, @"de", @"fr",
               @"es", @"it", @"ja", @"ko", @"pl", @"cs", @"pt-BR", @"ru", @"th", @"tr",
               @"vi", @"ar" ];
}

static BOOL CyanideLanguageIsSupported(NSString *code) {
    return [code isKindOfClass:NSString.class] && [CyanideLanguageSupportedCodes() containsObject:code];
}

NSString *CyanideLanguageNativeName(NSString *code) {
    if ([code isEqualToString:CyanideLanguageEnglish]) return @"English";
    if ([code isEqualToString:CyanideLanguageSimplifiedChinese]) return @"简体中文";
    if ([code isEqualToString:@"de"]) return @"Deutsch";
    if ([code isEqualToString:@"fr"]) return @"Français";
    if ([code isEqualToString:@"es"]) return @"Español";
    if ([code isEqualToString:@"it"]) return @"Italiano";
    if ([code isEqualToString:@"ja"]) return @"日本語";
    if ([code isEqualToString:@"ko"]) return @"한국어";
    if ([code isEqualToString:@"pl"]) return @"Polski";
    if ([code isEqualToString:@"cs"]) return @"Čeština";
    if ([code isEqualToString:@"pt-BR"]) return @"Português (Brasil)";
    if ([code isEqualToString:@"ru"]) return @"Русский";
    if ([code isEqualToString:@"th"]) return @"ไทย";
    if ([code isEqualToString:@"tr"]) return @"Türkçe";
    if ([code isEqualToString:@"vi"]) return @"Tiếng Việt";
    if ([code isEqualToString:@"ar"]) return @"العربية";
    return code ?: @"";
}

static NSString *CyanideLanguageSystemName(void) {
    return CyanideLanguageNativeName(CyanideLanguageSystemCode());
}

NSString *CyanideLanguageSystemCode(void) {
    for (NSString *preferred in [NSLocale preferredLanguages]) {
        if ([preferred isEqualToString:@"en"] || [preferred hasPrefix:@"en-"]) {
            return CyanideLanguageEnglish;
        }
        if ([preferred hasPrefix:@"zh"]) return CyanideLanguageSimplifiedChinese;
        if ([preferred hasPrefix:@"de"]) return @"de";
        if ([preferred hasPrefix:@"fr"]) return @"fr";
        if ([preferred hasPrefix:@"es"]) return @"es";
        if ([preferred hasPrefix:@"it"]) return @"it";
        if ([preferred hasPrefix:@"ja"]) return @"ja";
        if ([preferred hasPrefix:@"ko"]) return @"ko";
        if ([preferred hasPrefix:@"pl"]) return @"pl";
        if ([preferred hasPrefix:@"cs"]) return @"cs";
        if ([preferred hasPrefix:@"pt"]) return @"pt-BR";
        if ([preferred hasPrefix:@"ru"]) return @"ru";
        if ([preferred hasPrefix:@"th"]) return @"th";
        if ([preferred hasPrefix:@"tr"]) return @"tr";
        if ([preferred hasPrefix:@"vi"]) return @"vi";
        if ([preferred hasPrefix:@"ar"]) return @"ar";
    }
    return CyanideLanguageEnglish;
}

NSString *CyanideLanguageOverride(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:CyanideLanguagePreferenceKey];
    return CyanideLanguageIsSupported(stored) ? stored : nil;
}

NSString *CyanideLanguageCurrentCode(void) {
    if (gLanguageCode.length) return gLanguageCode;
    gLanguageCode = [(CyanideLanguageOverride() ?: CyanideLanguageSystemCode()) copy];
    return gLanguageCode;
}

static NSArray<NSDictionary *> *CyanideLanguageCompilePatterns(NSArray *raw) {
    NSMutableArray *out = [NSMutableArray array];
    if (![raw isKindOfClass:NSArray.class]) return [out copy];
    for (id obj in raw) {
        if (![obj isKindOfClass:NSDictionary.class]) continue;
        NSString *pattern = obj[@"pattern"];
        NSString *template = obj[@"template"];
        if (![pattern isKindOfClass:NSString.class] || !pattern.length ||
            ![template isKindOfClass:NSString.class] || !template.length) continue;
        NSError *error = nil;
        NSRegularExpression *regex = [NSRegularExpression
            regularExpressionWithPattern:pattern options:0 error:&error];
        if (!regex || error) continue;
        [out addObject:@{ @"regex": regex, @"template": template }];
    }
    return [out copy];
}

#pragma mark - Format templates

static NSRegularExpression *CyanideFormatTokenRegex(void) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:
                 @"%%|%[-+0#]*[0-9.*]*(?:hh|h|ll|l|q|L|z|t|j)?[@diuoxXfFeEgGaAcCsSp]"
                 options:0 error:nil];
    });
    return regex;
}

static BOOL CyanideFormatTokenIsLiteralPercent(NSString *text, NSTextCheckingResult *match) {
    if (match.range.length != 2) return NO;
    return [text characterAtIndex:match.range.location + 1] == '%';
}

// Compiles every string with a printf-style specifier into an anchored regex
// whose capture groups feed the translated literal pieces. This lets
// CyanideLocalized() translate already-formatted labels such as "3 apps".
static void CyanideLanguageBuildFormatTemplates(NSDictionary<NSString *, NSString *> *strings) {
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *buckets = [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *wildcard = [NSMutableArray array];
    NSRegularExpression *token = CyanideFormatTokenRegex();
    if (!token || !strings.count) {
        gFormatBuckets = @{};
        gFormatWildcardPatterns = @[];
        return;
    }
    for (NSString *key in strings) {
        if (![key isKindOfClass:NSString.class] || key.length < 2) continue;
        NSString *translation = strings[key];
        if (![translation isKindOfClass:NSString.class] || !translation.length ||
            [key isEqualToString:translation]) continue;
        NSRange keyRange = NSMakeRange(0, key.length);
        NSArray<NSTextCheckingResult *> *keyMatches = [token matchesInString:key options:0 range:keyRange];
        if (!keyMatches.count) continue;

        NSMutableString *regexPattern = [NSMutableString stringWithString:@"\\A"];
        NSMutableString *leadingLiteral = [NSMutableString string];
        BOOL seenSpecifier = NO;
        NSUInteger specifierCount = 0;
        NSUInteger cursor = 0;
        NSString *longestLiteral = @"";
        NSUInteger literalWeight = 0;

        for (NSTextCheckingResult *match in keyMatches) {
            NSString *literal = [key substringWithRange:NSMakeRange(cursor, match.range.location - cursor)];
            if (literal.length) {
                [regexPattern appendString:[NSRegularExpression escapedPatternForString:literal]];
                literalWeight += literal.length;
                if (literal.length > longestLiteral.length) longestLiteral = literal;
                if (!seenSpecifier) [leadingLiteral appendString:literal];
            }
            if (CyanideFormatTokenIsLiteralPercent(key, match)) {
                [regexPattern appendString:@"%"];
                if (!seenSpecifier) [leadingLiteral appendString:@"%"];
            } else {
                // Do not let counts match arbitrary names, or carry the
                // English plural suffix into Vietnamese.
                unichar type = [key characterAtIndex:NSMaxRange(match.range) - 1];
                if ((type == '@' || type == 's') &&
                    [literal rangeOfString:@"\\b(app|file|wallpaper|daemon|folder|change|item|second|package|update|IPA|notice|plist)$"
                                    options:NSRegularExpressionSearch].location != NSNotFound) {
                    [regexPattern appendString:@"s?()"];
                } else if (type == 'd' || type == 'i' || type == 'u' || type == 'o') {
                    [regexPattern appendString:@"([-+]?[0-9]+)"];
                } else if (type == 'x' || type == 'X') {
                    [regexPattern appendString:@"([0-9a-fA-F]+)"];
                } else if (type == 'f' || type == 'g') {
                    [regexPattern appendString:@"([-+]?[0-9]+(?:[.,][0-9]+)?)"];
                } else {
                    [regexPattern appendString:@"([^\\r\\n]{0,512}?)"];
                }
                seenSpecifier = YES;
                specifierCount++;
            }
            cursor = NSMaxRange(match.range);
        }
        if (specifierCount == 0) continue;
        NSString *tailLiteral = [key substringFromIndex:cursor];
        if (tailLiteral.length) {
            [regexPattern appendString:[NSRegularExpression escapedPatternForString:tailLiteral]];
            literalWeight += tailLiteral.length;
            if (tailLiteral.length > longestLiteral.length) longestLiteral = tailLiteral;
            if (!seenSpecifier) [leadingLiteral appendString:tailLiteral];
        }
        [regexPattern appendString:@"\\z"];

        // Split the translation into literal pieces around its own specifiers.
        NSRange translationRange = NSMakeRange(0, translation.length);
        NSArray<NSTextCheckingResult *> *translationMatches =
            [token matchesInString:translation options:0 range:translationRange];
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        NSMutableString *chunk = [NSMutableString string];
        NSUInteger translationSpecifiers = 0;
        cursor = 0;
        for (NSTextCheckingResult *match in translationMatches) {
            [chunk appendString:[translation substringWithRange:
                                 NSMakeRange(cursor, match.range.location - cursor)]];
            if (CyanideFormatTokenIsLiteralPercent(translation, match)) {
                // Already-formatted display text: collapse "%%" to "%".
                [chunk appendString:@"%"];
            } else {
                [parts addObject:[chunk copy]];
                chunk = [NSMutableString string];
                translationSpecifiers++;
            }
            cursor = NSMaxRange(match.range);
        }
        [chunk appendString:[translation substringFromIndex:cursor]];
        [parts addObject:[chunk copy]];
        if (translationSpecifiers != specifierCount) continue;

        NSError *error = nil;
        NSRegularExpression *regex = [NSRegularExpression
            regularExpressionWithPattern:regexPattern options:0 error:&error];
        if (!regex || error) continue;

        NSDictionary *item = @{ @"regex": regex,
                                @"parts": [parts copy],
                                @"required": longestLiteral ?: @"",
                                @"weight": @(literalWeight) };
        NSString *bucketKey = leadingLiteral.length ? [leadingLiteral substringToIndex:1] : nil;
        if (bucketKey.length) {
            NSMutableArray *bucket = buckets[bucketKey];
            if (!bucket) {
                bucket = [NSMutableArray array];
                buckets[bucketKey] = bucket;
            }
            [bucket addObject:item];
        } else {
            [wildcard addObject:item];
        }
    }

    NSComparator bySpecificity = ^NSComparisonResult(id a, id b) {
        NSUInteger wa = [a[@"weight"] unsignedIntegerValue];
        NSUInteger wb = [b[@"weight"] unsignedIntegerValue];
        if (wa > wb) return NSOrderedAscending;
        if (wa < wb) return NSOrderedDescending;
        return NSOrderedSame;
    };
    [wildcard sortUsingComparator:bySpecificity];
    NSMutableDictionary *frozen = [NSMutableDictionary dictionaryWithCapacity:buckets.count];
    for (NSString *bucketKey in buckets) {
        [buckets[bucketKey] sortUsingComparator:bySpecificity];
        frozen[bucketKey] = [buckets[bucketKey] copy];
    }
    gFormatBuckets = [frozen copy];
    gFormatWildcardPatterns = [wildcard copy];
}

static NSString *CyanideLocalizedFormatMatch(NSArray<NSDictionary *> *items,
                                             NSString *english, NSRange full) {
    for (NSDictionary *item in items) {
        NSString *required = item[@"required"];
        if (required.length && [english rangeOfString:required].location == NSNotFound) continue;
        NSRegularExpression *regex = item[@"regex"];
        if (![regex isKindOfClass:NSRegularExpression.class]) continue;
        NSTextCheckingResult *match = [regex firstMatchInString:english options:0 range:full];
        if (!match) continue;
        NSArray<NSString *> *parts = item[@"parts"];
        if (![parts isKindOfClass:NSArray.class]) continue;
        NSMutableString *result = [NSMutableString string];
        for (NSUInteger i = 0; i < parts.count; i++) {
            NSString *piece = parts[i];
            if ([piece isKindOfClass:NSString.class]) [result appendString:piece];
            if (i + 1 < parts.count) {
                NSRange capture = [match rangeAtIndex:i + 1];
                if (capture.location != NSNotFound) {
                    [result appendString:[english substringWithRange:capture]];
                }
            }
        }
        return [result copy];
    }
    return nil;
}

static void CyanideLanguageReload(void) {
    gStrings = @{};
    gPatterns = @[];
    gFormatBuckets = @{};
    gFormatWildcardPatterns = @[];
    [CyanideLocalizationCache() removeAllObjects];
    NSString *code = CyanideLanguageCurrentCode();
    if ([code isEqualToString:CyanideLanguageEnglish]) return;

    NSString *resource = [@"Localization-" stringByAppendingString:code];
    NSString *path = [[NSBundle mainBundle] pathForResource:resource ofType:@"plist"];
    NSDictionary *root = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    if (![root isKindOfClass:NSDictionary.class]) {
        NSLog(@"[LANGUAGE] %@ pack missing or malformed at %@", code, path ?: @"(nil)");
        return;
    }
    NSDictionary *strings = root[@"strings"];
    NSMutableDictionary<NSString *, NSString *> *merged = [NSMutableDictionary dictionary];
    if ([strings isKindOfClass:NSDictionary.class]) [merged addEntriesFromDictionary:strings];
    NSArray *patterns = CyanideLanguageCompilePatterns(root[@"patterns"]);

    // The Vietnamese overlay adds the strings that were not part of the
    // original equal-key pack, without disturbing the pack parity tests.
    if ([code isEqualToString:@"vi"]) {
        NSString *overlayPath = [[NSBundle mainBundle] pathForResource:kCyanideVietnameseOverlay
                                                               ofType:@"plist"];
        NSDictionary *overlay = overlayPath ? [NSDictionary dictionaryWithContentsOfFile:overlayPath] : nil;
        if ([overlay isKindOfClass:NSDictionary.class]) {
            NSDictionary *extraStrings = overlay[@"strings"];
            if ([extraStrings isKindOfClass:NSDictionary.class]) {
                for (id key in extraStrings) {
                    id value = extraStrings[key];
                    if ([key isKindOfClass:NSString.class] && [key length] &&
                        [value isKindOfClass:NSString.class] && [value length]) {
                        merged[key] = value;
                    }
                }
            }
            NSArray *extraPatterns = overlay[@"patterns"];
            if ([extraPatterns isKindOfClass:NSArray.class] && extraPatterns.count) {
                patterns = [patterns arrayByAddingObjectsFromArray:
                            CyanideLanguageCompilePatterns(extraPatterns)];
            }
        } else {
            NSLog(@"[LANGUAGE] vi overlay missing at %@", overlayPath ?: @"(nil)");
        }
        CyanideLanguageBuildFormatTemplates(merged);
    }

    gStrings = [merged copy];
    gPatterns = patterns;
    NSLog(@"[LANGUAGE] loaded %@ (%lu strings, %lu patterns)",
          code, (unsigned long)gStrings.count, (unsigned long)gPatterns.count);
}

static _Thread_local BOOL displayingVerbatim;

void CyanideDisplayVerbatim(void (^display)(void)) {
    BOOL previous = displayingVerbatim;
    displayingVerbatim = YES;
    @try {
        display();
    } @finally {
        displayingVerbatim = previous;
    }
}

NSString *CyanideLocalized(NSString *english) {
    if (displayingVerbatim) return english;
    if (![english isKindOfClass:NSString.class] || english.length == 0) return english;
    if (gStrings.count == 0) return english;
    NSString *exact = gStrings[english];
    if (exact.length) return exact;
    NSCache *cache = gFormatBuckets.count && english.length <= 1024 ? CyanideLocalizationCache() : nil;
    NSString *cached = [cache objectForKey:english];
    if (cached) return cached;

    NSString *result = nil;
    NSRange full = NSMakeRange(0, english.length);
    if (cache) {
        NSString *bucketKey = [english substringToIndex:1];
        result = CyanideLocalizedFormatMatch(gFormatBuckets[bucketKey], english, full);
        if (!result.length && gFormatWildcardPatterns.count) {
            result = CyanideLocalizedFormatMatch(gFormatWildcardPatterns, english, full);
        }
    }
    if (!result.length) {
        for (NSDictionary *item in gPatterns) {
            NSRegularExpression *regex = item[@"regex"];
            NSString *template = item[@"template"];
            if (![regex isKindOfClass:NSRegularExpression.class] ||
                ![template isKindOfClass:NSString.class]) continue;
            if ([regex firstMatchInString:english options:0 range:full]) {
                result = [regex stringByReplacingMatchesInString:english
                                                         options:0
                                                           range:full
                                                    withTemplate:template];
                break;
            }
        }
    }
    if (cache && result.length) [cache setObject:[result copy] forKey:[english copy]];
    return result.length ? result : english;
}

BOOL CyanideStringMatchesEnglish(NSString *actual, NSString *english) {
    if (![actual isKindOfClass:NSString.class] || ![english isKindOfClass:NSString.class]) return NO;
    if ([actual isEqualToString:english]) return YES;
    NSString *translated = CyanideLocalized(english);
    return translated.length > 0 && [actual isEqualToString:translated];
}

NSString *CyanideLanguageDisplayName(void) {
    NSString *stored = CyanideLanguageOverride();
    if (stored) return CyanideLanguageNativeName(stored);
    return [NSString stringWithFormat:@"%@ (%@)",
            CyanideLocalized(@"Follow System"), CyanideLanguageSystemName()];
}

void CyanideLanguageSetCode(NSString *code) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (code && !CyanideLanguageIsSupported(code)) return;
    if (code) {
        [defaults setObject:code forKey:CyanideLanguagePreferenceKey];
    } else {
        [defaults removeObjectForKey:CyanideLanguagePreferenceKey];
    }
    [defaults synchronize];
    gLanguageCode = nil;
    CyanideLanguageReload();
}

#pragma mark - UIKit hooks

static void CYSwizzleInstance(Class cls, SEL original, SEL replacement) {
    Method a = class_getInstanceMethod(cls, original);
    Method b = class_getInstanceMethod(cls, replacement);
    if (a && b) method_exchangeImplementations(a, b);
}

static void CYSwizzleClass(Class cls, SEL original, SEL replacement) {
    Method a = class_getClassMethod(cls, original);
    Method b = class_getClassMethod(cls, replacement);
    if (a && b) method_exchangeImplementations(a, b);
}

@implementation UILabel (CyanideLanguage)
- (void)cy_language_setText:(NSString *)text {
    [self cy_language_setText:CyanideLocalized(text)];
}
@end

@implementation UIButton (CyanideLanguage)
- (void)cy_language_setTitle:(NSString *)title forState:(UIControlState)state {
    [self cy_language_setTitle:CyanideLocalized(title) forState:state];
}
@end

@implementation UIViewController (CyanideLanguage)
- (void)cy_language_setTitle:(NSString *)title {
    [self cy_language_setTitle:CyanideLocalized(title)];
}
@end

@implementation UINavigationItem (CyanideLanguage)
- (void)cy_language_setTitle:(NSString *)title {
    [self cy_language_setTitle:CyanideLocalized(title)];
}
- (void)cy_language_setPrompt:(NSString *)prompt {
    [self cy_language_setPrompt:CyanideLocalized(prompt)];
}
@end

@implementation UIBarButtonItem (CyanideLanguage)
- (instancetype)cy_language_initWithTitle:(NSString *)title
                                   style:(UIBarButtonItemStyle)style
                                  target:(id)target
                                  action:(SEL)action {
    return [self cy_language_initWithTitle:CyanideLocalized(title)
                                    style:style target:target action:action];
}
- (void)cy_language_setTitle:(NSString *)title {
    [self cy_language_setTitle:CyanideLocalized(title)];
}
@end

@implementation UITabBarItem (CyanideLanguage)
- (instancetype)cy_language_initWithTitle:(NSString *)title image:(UIImage *)image tag:(NSInteger)tag {
    return [self cy_language_initWithTitle:CyanideLocalized(title) image:image tag:tag];
}
- (instancetype)cy_language_initWithTitle:(NSString *)title
                                   image:(UIImage *)image
                           selectedImage:(UIImage *)selectedImage {
    return [self cy_language_initWithTitle:CyanideLocalized(title)
                                    image:image selectedImage:selectedImage];
}
- (void)cy_language_setTitle:(NSString *)title {
    [self cy_language_setTitle:CyanideLocalized(title)];
}
@end

@implementation UISegmentedControl (CyanideLanguage)
- (instancetype)cy_language_initWithItems:(NSArray *)items {
    NSMutableArray *translated = [NSMutableArray arrayWithCapacity:items.count];
    for (id item in items) {
        [translated addObject:[item isKindOfClass:NSString.class]
                               ? CyanideLocalized(item) : item];
    }
    return [self cy_language_initWithItems:translated];
}
- (void)cy_language_setTitle:(NSString *)title forSegmentAtIndex:(NSUInteger)segment {
    [self cy_language_setTitle:CyanideLocalized(title) forSegmentAtIndex:segment];
}
@end

@implementation UISearchBar (CyanideLanguage)
- (void)cy_language_setPlaceholder:(NSString *)placeholder {
    [self cy_language_setPlaceholder:CyanideLocalized(placeholder)];
}
@end

@implementation UITextField (CyanideLanguage)
- (void)cy_language_setPlaceholder:(NSString *)placeholder {
    [self cy_language_setPlaceholder:CyanideLocalized(placeholder)];
}
@end

@implementation UIAlertAction (CyanideLanguage)
+ (instancetype)cy_language_actionWithTitle:(NSString *)title
                                     style:(UIAlertActionStyle)style
                                   handler:(void (^)(UIAlertAction *))handler {
    return [self cy_language_actionWithTitle:CyanideLocalized(title)
                                      style:style handler:handler];
}
@end

@implementation UIAlertController (CyanideLanguage)
+ (instancetype)cy_language_alertControllerWithTitle:(NSString *)title
                                            message:(NSString *)message
                                     preferredStyle:(UIAlertControllerStyle)preferredStyle {
    return [self cy_language_alertControllerWithTitle:CyanideLocalized(title)
                                              message:CyanideLocalized(message)
                                       preferredStyle:preferredStyle];
}
@end

@implementation UIAction (CyanideLanguage)
+ (instancetype)cy_language_actionWithTitle:(NSString *)title
                                     image:(UIImage *)image
                                identifier:(UIActionIdentifier)identifier
                                   handler:(UIActionHandler)handler {
    return [self cy_language_actionWithTitle:CyanideLocalized(title)
                                       image:image identifier:identifier handler:handler];
}
@end

@implementation UIMenu (CyanideLanguage)
+ (instancetype)cy_language_menuWithTitle:(NSString *)title
                                children:(NSArray<UIMenuElement *> *)children {
    return [self cy_language_menuWithTitle:CyanideLocalized(title) children:children];
}
+ (instancetype)cy_language_menuWithTitle:(NSString *)title
                                   image:(UIImage *)image
                              identifier:(UIMenuIdentifier)identifier
                                 options:(UIMenuOptions)options
                                children:(NSArray<UIMenuElement *> *)children {
    return [self cy_language_menuWithTitle:CyanideLocalized(title)
                                    image:image identifier:identifier
                                  options:options children:children];
}
@end

@implementation UIListContentConfiguration (CyanideLanguage)
- (void)cy_language_setText:(NSString *)text {
    [self cy_language_setText:CyanideLocalized(text)];
}
- (void)cy_language_setSecondaryText:(NSString *)text {
    [self cy_language_setSecondaryText:CyanideLocalized(text)];
}
@end

@implementation UIButtonConfiguration (CyanideLanguage)
- (void)cy_language_setTitle:(NSString *)title {
    [self cy_language_setTitle:CyanideLocalized(title)];
}
- (void)cy_language_setSubtitle:(NSString *)subtitle {
    [self cy_language_setSubtitle:CyanideLocalized(subtitle)];
}
@end

void CyanideLanguageInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CYSwizzleInstance(UILabel.class, @selector(setText:), @selector(cy_language_setText:));
        CYSwizzleInstance(UIButton.class, @selector(setTitle:forState:),
                          @selector(cy_language_setTitle:forState:));
        CYSwizzleInstance(UIViewController.class, @selector(setTitle:),
                          @selector(cy_language_setTitle:));
        CYSwizzleInstance(UINavigationItem.class, @selector(setTitle:),
                          @selector(cy_language_setTitle:));
        CYSwizzleInstance(UINavigationItem.class, @selector(setPrompt:),
                          @selector(cy_language_setPrompt:));
        CYSwizzleInstance(UIBarButtonItem.class, @selector(initWithTitle:style:target:action:),
                          @selector(cy_language_initWithTitle:style:target:action:));
        CYSwizzleInstance(UIBarButtonItem.class, @selector(setTitle:),
                          @selector(cy_language_setTitle:));
        CYSwizzleInstance(UITabBarItem.class, @selector(initWithTitle:image:tag:),
                          @selector(cy_language_initWithTitle:image:tag:));
        CYSwizzleInstance(UITabBarItem.class, @selector(initWithTitle:image:selectedImage:),
                          @selector(cy_language_initWithTitle:image:selectedImage:));
        CYSwizzleInstance(UITabBarItem.class, @selector(setTitle:),
                          @selector(cy_language_setTitle:));
        CYSwizzleInstance(UISegmentedControl.class, @selector(initWithItems:),
                          @selector(cy_language_initWithItems:));
        CYSwizzleInstance(UISegmentedControl.class, @selector(setTitle:forSegmentAtIndex:),
                          @selector(cy_language_setTitle:forSegmentAtIndex:));
        CYSwizzleInstance(UISearchBar.class, @selector(setPlaceholder:),
                          @selector(cy_language_setPlaceholder:));
        CYSwizzleInstance(UITextField.class, @selector(setPlaceholder:),
                          @selector(cy_language_setPlaceholder:));
        CYSwizzleClass(UIAlertAction.class, @selector(actionWithTitle:style:handler:),
                       @selector(cy_language_actionWithTitle:style:handler:));
        CYSwizzleClass(UIAlertController.class,
                       @selector(alertControllerWithTitle:message:preferredStyle:),
                       @selector(cy_language_alertControllerWithTitle:message:preferredStyle:));
        CYSwizzleClass(UIAction.class, @selector(actionWithTitle:image:identifier:handler:),
                       @selector(cy_language_actionWithTitle:image:identifier:handler:));
        CYSwizzleClass(UIMenu.class, @selector(menuWithTitle:children:),
                       @selector(cy_language_menuWithTitle:children:));
        CYSwizzleClass(UIMenu.class,
                       @selector(menuWithTitle:image:identifier:options:children:),
                       @selector(cy_language_menuWithTitle:image:identifier:options:children:));
        Class listContentClass = NSClassFromString(@"UIListContentConfiguration");
        if (listContentClass) {
            CYSwizzleInstance(listContentClass, @selector(setText:),
                              @selector(cy_language_setText:));
            CYSwizzleInstance(listContentClass, @selector(setSecondaryText:),
                              @selector(cy_language_setSecondaryText:));
        }
        Class buttonConfigClass = NSClassFromString(@"UIButtonConfiguration");
        if (buttonConfigClass) {
            CYSwizzleInstance(buttonConfigClass, @selector(setTitle:),
                              @selector(cy_language_setTitle:));
            CYSwizzleInstance(buttonConfigClass, @selector(setSubtitle:),
                              @selector(cy_language_setSubtitle:));
        }
        CyanideLanguageReload();
        BOOL rtl = [CyanideLanguageCurrentCode() isEqualToString:@"ar"];
        [UIView appearance].semanticContentAttribute =
            rtl ? UISemanticContentAttributeForceRightToLeft
                : UISemanticContentAttributeForceLeftToRight;
    });
}
