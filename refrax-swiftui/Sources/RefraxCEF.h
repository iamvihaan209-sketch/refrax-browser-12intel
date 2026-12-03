#import <Cocoa/Cocoa.h>

// Objective-C face of the CEF engine, called from Swift.
@interface RefraxCEF : NSObject
+ (void)startEngine;
+ (void)stopEngine;
+ (NSView*)createBrowserViewWithURL:(NSString*)url;
@end
