#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface DeskLongCatLoginWindow : NSWindowController
@property (nonatomic, readonly, copy) NSString *message;
- (instancetype)initWithURL:(NSURL *)url
                  onCookies:(void (^_Nullable)(NSArray<NSHTTPCookie *> *cookies))onCookies
                   onCancel:(void (^_Nullable)(void))onCancel;
- (void)showError:(NSString *)message;
- (void)finish;
@end

NS_ASSUME_NONNULL_END
