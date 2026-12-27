#import "RechargeBridge.h"
#import <AlipaySDK/AlipaySDK.h>

static NSString *const callbackScheme = @"gdagc2alipay";

void GDAGPay(NSString *order, void (^completion)(NSString *)) {
    [[AlipaySDK defaultService] payOrder:order fromScheme:callbackScheme callback:^(NSDictionary *result) {
        completion([result[@"resultStatus"] description] ?: @"");
    }];
}

BOOL GDAGHandlePaymentURL(NSURL *url) {
    if (![url.scheme.lowercaseString isEqualToString:callbackScheme] ||
        ![url.host.lowercaseString isEqualToString:@"safepay"]) return NO;
    // SDK 在 standbyCallback 为空时沿用 payOrder 的回调。
    [[AlipaySDK defaultService] processOrderWithPaymentResult:url standbyCallback:nil];
    return YES;
}
