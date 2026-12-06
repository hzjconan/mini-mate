#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const MMObjCExceptionErrorDomain;

@interface MMObjCExceptionCatcher : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (BOOL)perform:(void (NS_NOESCAPE ^)(void))block
          error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
