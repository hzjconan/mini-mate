#import "MMObjCExceptionCatcher.h"

NSErrorDomain const MMObjCExceptionErrorDomain = @"ai.minimate.mmaudio.objc-exception";

@implementation MMObjCExceptionCatcher

+ (BOOL)perform:(void (NS_NOESCAPE ^)(void))block
          error:(NSError * _Nullable * _Nullable)error {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (error != NULL) {
            NSString *name = exception.name ?: @"NSException";
            NSString *reason = exception.reason ?: @"Unknown Objective-C exception";
            NSString *description = [NSString stringWithFormat:@"%@: %@", name, reason];
            *error = [NSError errorWithDomain:MMObjCExceptionErrorDomain
                                         code:-1
                                     userInfo:@{
                NSLocalizedDescriptionKey: description,
                @"MMObjCExceptionName": name,
                @"MMObjCExceptionReason": reason,
            }];
        }
        return NO;
    }
}

@end
