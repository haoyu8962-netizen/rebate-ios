#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
void CLBaichuanStart(void (^reply)(BOOL));
void CLBaichuanAuthorize(NSString *appKey, UIViewController *owner,
                         void (^reply)(BOOL cancelled, NSString * _Nullable token, NSString * _Nullable seconds));
BOOL CLBaichuanConsumeURL(NSURL *url);
NS_ASSUME_NONNULL_END
