#import "longcat_login.h"
#import "longcat_credits.h"
#import <WebKit/WebKit.h>

@interface DeskLongCatLoginWindow () <NSWindowDelegate>
@property (nonatomic, copy) NSURL *url;
@property (nonatomic, copy) void (^onCookies)(NSArray<NSHTTPCookie *> *);
@property (nonatomic, copy) void (^onCancel)(void);
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) NSTextField *messageLabel;
@property (nonatomic, strong) NSButton *completeButton;
@property (nonatomic, assign) BOOL loaded;
@property (nonatomic, assign) BOOL finished;
@end

@implementation DeskLongCatLoginWindow

- (instancetype)initWithURL:(NSURL *)url
                  onCookies:(void (^)(NSArray<NSHTTPCookie *> *))onCookies
                   onCancel:(void (^)(void))onCancel {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560, 680)
                                                   styleMask:NSWindowStyleMaskTitled |
                                                            NSWindowStyleMaskClosable |
                                                            NSWindowStyleMaskResizable
                                                     backing:NSBackingStoreBuffered defer:NO];
    window.title = @"登录 LongCat · 只读取 Token 余量";
    window.releasedWhenClosed = NO;
    window.minSize = NSMakeSize(440, 520);
    self = [super initWithWindow:window];
    if (!self) return nil;
    _url = [url copy];
    _onCookies = [onCookies copy];
    _onCancel = [onCancel copy];
    _message = @"请在网页中登录，完成后点「完成登录」。";
    window.delegate = self;
    [self buildContent];
    return self;
}

- (void)buildContent {
    NSView *content = self.window.contentView;
    CGFloat width = NSWidth(content.bounds);
    CGFloat height = NSHeight(content.bounds);
    CGFloat toolbarHeight = 68;

    NSVisualEffectView *toolbar = [[NSVisualEffectView alloc] initWithFrame:
        NSMakeRect(0, height - toolbarHeight, width, toolbarHeight)];
    toolbar.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    toolbar.material = NSVisualEffectMaterialWindowBackground;
    toolbar.state = NSVisualEffectStateActive;
    [content addSubview:toolbar];

    NSTextField *title = [[NSTextField alloc] initWithFrame:NSMakeRect(18, toolbarHeight - 25, width - 36, 18)];
    title.bezeled = NO;
    title.editable = NO;
    title.selectable = NO;
    title.drawsBackground = NO;
    title.stringValue = @"登录 LongCat";
    title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    [toolbar addSubview:title];

    _messageLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(18, toolbarHeight - 47, width - 210, 16)];
    _messageLabel.bezeled = NO;
    _messageLabel.editable = NO;
    _messageLabel.selectable = NO;
    _messageLabel.drawsBackground = NO;
    _messageLabel.stringValue = _message;
    _messageLabel.font = [NSFont systemFontOfSize:10];
    _messageLabel.textColor = [NSColor secondaryLabelColor];
    [toolbar addSubview:_messageLabel];

    _completeButton = [[NSButton alloc] initWithFrame:NSMakeRect(width - 188, toolbarHeight - 50, 92, 24)];
    _completeButton.title = @"完成登录";
    _completeButton.bezelStyle = NSBezelStyleRounded;
    _completeButton.keyEquivalent = @"\r";
    _completeButton.target = self;
    _completeButton.action = @selector(completeLogin);
    [toolbar addSubview:_completeButton];

    NSButton *cancel = [[NSButton alloc] initWithFrame:NSMakeRect(width - 88, toolbarHeight - 50, 70, 24)];
    cancel.title = @"取消";
    cancel.bezelStyle = NSBezelStyleRounded;
    cancel.target = self;
    cancel.action = @selector(cancelLogin);
    [toolbar addSubview:cancel];

    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    configuration.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    _webView = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, width, height - toolbarHeight)
                                  configuration:configuration];
    _webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:_webView];
    toolbar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    title.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _messageLabel.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    _completeButton.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    cancel.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
}

- (void)showWindow:(id)sender {
    if (!_loaded) {
        _loaded = YES;
        [_webView loadRequest:[NSURLRequest requestWithURL:_url]];
    }
    [super showWindow:sender];
    [self.window makeKeyAndOrderFront:sender];
}

- (void)completeLogin {
    _completeButton.enabled = NO;
    [self showError:@"正在验证登录并读取 Token 余量…"];
    __weak typeof(self) weakSelf = self;
    [_webView.configuration.websiteDataStore.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_finished) return;
            NSMutableArray *allowed = [NSMutableArray array];
            for (NSHTTPCookie *cookie in cookies) {
                if (DeskLongCatCookieAllowed(cookie)) [allowed addObject:cookie];
            }
            if (allowed.count == 0) {
                [strongSelf showError:@"还没有检测到 LongCat 登录凭据，请先完成网页登录。"];
                return;
            }
            if (strongSelf->_onCookies) strongSelf->_onCookies(allowed);
        });
    }];
}

- (void)showError:(NSString *)message {
    _message = [message copy];
    _messageLabel.stringValue = _message;
    _messageLabel.textColor = [message containsString:@"正在验证"] ? [NSColor secondaryLabelColor]
                                                                  : [NSColor systemRedColor];
    _completeButton.enabled = ![message containsString:@"正在验证"];
}

- (void)cancelLogin {
    if (_finished) return;
    _finished = YES;
    if (_onCancel) _onCancel();
    [self.window close];
}

- (void)finish {
    _finished = YES;
    [self.window close];
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    if (!_finished) [self cancelLogin];
    return YES;
}

@end
