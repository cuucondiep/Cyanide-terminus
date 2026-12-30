#import "CyanideLanguage.h"
#import <assert.h>

int main(void) {
    @autoreleasepool {
        // This standalone executable has its own defaults domain.
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSString *key = CyanideLanguagePreferenceKey;
        id original = [defaults objectForKey:key];
        for (id bad in @[@"", @"unknown", @12, @[@"de"], @{@"lang": @"fr"}]) {
            [defaults setObject:bad forKey:key];
            assert(CyanideLanguageOverride() == nil);
            assert([CyanideLanguageDisplayName() containsString:CyanideLanguageNativeName(CyanideLanguageSystemCode())]);
        }
        for (NSString *code in CyanideLanguageSupportedCodes()) {
            CyanideLanguageSetCode(code);
            assert([CyanideLanguageOverride() isEqual:code]);
            CyanideLanguageSetCode(@"unknown");
            assert([CyanideLanguageCurrentCode() isEqual:code]);
            assert([CyanideLanguageOverride() isEqual:code]);
        }
        CyanideLanguageSetCode(@"vi");
        assert([CyanideLocalized(@"Free RAM") isEqual:@"RAM trống"]);
        assert([CyanideLocalized(@"2 apps selected.") isEqual:@"Đã chọn 2 ứng dụng."]);
        assert([CyanideLocalized(@"Every 3 seconds") isEqual:@"Mỗi 3 giây"]);
        assert([CyanideLocalized(@"CPU: 12.5% busy") isEqual:@"CPU: bận 12.5%"]);
        assert([CyanideLocalized(@"My apps") isEqual:@"My apps"]);
        CyanideDisplayVerbatim(^{
            assert([CyanideLocalized(@"Free RAM") isEqual:@"Free RAM"]);
        });
        CyanideLanguageSetCode(@"en");
        assert([CyanideLocalized(@"Every 3 seconds") isEqual:@"Every 3 seconds"]);
        CyanideLanguageSetCode(nil);
        assert(!CyanideLanguageOverride());
        assert([CyanideLanguageCurrentCode() isEqual:CyanideLanguageSystemCode()]);
        if (original) [defaults setObject:original forKey:key];
    }
}
