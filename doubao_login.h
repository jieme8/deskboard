#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

// 豆包工作登录窗：内嵌 WKWebView 完成网页登录后，回传 doubao.com Cookie。
// 复用 LongCat 登录窗的交互形态，但独立文件，不改既有 LongCat 链路。
@interface DeskDoubaoLoginWindow : NSWindowController
@property (nonatomic, readonly, copy) NSString *message;
- (instancetype)initWithURL:(NSURL *)url
                  onCookies:(void (^_Nullable)(NSArray<NSHTTPCookie *> *cookies))onCookies
                   onCancel:(void (^_Nullable)(void))onCancel;
- (void)showError:(NSString *)message;
- (void)finish;
@end

NS_ASSUME_NONNULL_END
