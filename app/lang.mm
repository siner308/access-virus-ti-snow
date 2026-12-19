// lang.mm - 앱 문구 언어 설정
#import "lang.h"

static NSString *const kDefLanguage = @"language";

NSString *VSLanguageSetting(void)
{
    NSString *v = [NSUserDefaults.standardUserDefaults stringForKey:kDefLanguage];
    return [v isEqualToString:@"ko"] || [v isEqualToString:@"en"] ? v : @"auto";
}

void VSSetLanguageSetting(NSString *value) { [NSUserDefaults.standardUserDefaults setObject:value forKey:kDefLanguage]; }

BOOL VSKorean(void)
{
    NSString *v = VSLanguageSetting();
    if (![v isEqualToString:@"auto"])
        return [v isEqualToString:@"ko"];
    NSString *first = NSLocale.preferredLanguages.firstObject ?: @"en";
    return [first hasPrefix:@"ko"];
}
