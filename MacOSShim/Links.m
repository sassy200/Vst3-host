// Web links a plug-in opens ("update available", "log in") are passed to the host, which can show them.
#import <UIKit/UIKit.h>
#import "ShimBase.h"

@interface NSWorkspace : SHStub @end

@implementation NSWorkspace (Links)
- (BOOL)openURL:(NSURL *)url {
    if (![url.scheme.lowercaseString hasPrefix:@"http"]) return NO;
    [NSNotificationCenter.defaultCenter postNotificationName:@"SHOpenLink" object:url];
    return YES;
}
- (void)openURL:(NSURL *)url configuration:(id)configuration completionHandler:(void (^)(id, NSError *))done {
    [self openURL:url];
    if (done) done(nil, nil);
}
@end
