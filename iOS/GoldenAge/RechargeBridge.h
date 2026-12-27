#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
void GDAGPay(NSString *order, void (^completion)(NSString *status));
BOOL GDAGHandlePaymentURL(NSURL *url);
NS_ASSUME_NONNULL_END
