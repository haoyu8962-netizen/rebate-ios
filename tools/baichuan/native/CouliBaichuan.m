// 只在隔离的 Staging 工程中编译，宿主不保存、打印或自行解释 SDK 的授权凭证。
#if !COULI_BAICHUAN_STAGE
#error This SDK bridge is for the dedicated Staging device build only.
#endif

#import "CouliBaichuan.h"
#import <AlibcTradeUltimateSDK/AlibcTradeUltimateSDK.h>

void CLBaichuanStart(void (^reply)(BOOL)) {
    AlibcTradeUltimateSDK *sdk = [AlibcTradeUltimateSDK sharedInstance];
    [sdk setDebugLogOpen:NO];
    [sdk asyncInitWithSuccess:^{ reply(YES); } failure:^(NSError *error){ reply(NO); }];
}

void CLBaichuanAuthorize(NSString *appKey, UIViewController *owner,
                         void (^reply)(BOOL, NSString *, NSString *)) {
    NSString *appName = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"];
    id<AlibcTradeUltimateSDKService> service = [AlibcTradeUltimateSDK sharedInstance].tradeService;
    if (!service || !appKey.length || !appName.length || !owner.viewIfLoaded.window) {
        reply(NO, nil, nil);
        return;
    }
    NSArray *files = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"];
    UIImage *logo = files.count ? [UIImage imageNamed:files.lastObject] : nil;
    [service authorize4AppKey:appKey appName:appName appLogo:logo currentVC:owner
                     callBack:^(NSError *error, NSString *token, NSString *expire) {
        BOOL cancelled = ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSUserCancelledError) ||
                         ([error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled);
        if (error || ![token isKindOfClass:NSString.class] || ![expire isKindOfClass:NSString.class]) {
            reply(cancelled, nil, nil);
            return;
        }
        reply(NO, token, expire);
    }];
}

BOOL CLBaichuanConsumeURL(NSURL *url) {
    return [[AlibcTradeUltimateSDK sharedInstance] application:UIApplication.sharedApplication openURL:url options:@{}];
}
