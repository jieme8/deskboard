#import <AppKit/AppKit.h>
#import "disk_view.h"

NS_ASSUME_NONNULL_BEGIN

extern const NSSize kDiskPopupSize;

NSRect DeskDiskPopupRect(NSRect card, NSSize panel, NSRect visible,
                         NSArray<NSValue *> *obstacles);

@interface DeskDiskPopupView : NSView
@property (nonatomic, assign) DeskStyle style;
@property (nonatomic, strong, nullable) DeskDiskViewModel *model;
@property (nonatomic, assign) BOOL plainMode;
@property (nonatomic, assign) NSInteger tab;
@property (nonatomic, assign) NSInteger expandedIndex;
@property (nonatomic, assign) CGFloat scrollOffset;
@property (nonatomic, assign) NSRect screenRect;

@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, copy, nullable) void (^onTabChanged)(NSInteger tab);
@property (nonatomic, copy, nullable) void (^onModeChanged)(BOOL plainMode);
@property (nonatomic, copy, nullable) void (^onShowInFinder)(NSString *path);
@property (nonatomic, copy, nullable) void (^onCopyPath)(NSString *path);
@property (nonatomic, copy, nullable) void (^onRequestFullDiskAccess)(void);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

+ (NSSize)size;
+ (NSDictionary *)textAttributesForFont:(NSFont *)font color:(NSColor *)color;
+ (NSSize)sizeForVisibleFrame:(NSRect)visible;
+ (NSRect)popupRectForCard:(NSRect)card panel:(NSSize)panel
                   visible:(NSRect)visible obstacles:(NSArray<NSValue *> *)obstacles;
- (NSSize)sizeForContent;
- (void)toggleItemAtIndex:(NSInteger)index;
- (CGFloat)maxScrollOffset;

- (NSRect)closeButtonRect;
- (NSRect)tabRectAtIndex:(NSInteger)index;
- (NSRect)modeButtonRectAtIndex:(NSInteger)index;
- (NSRect)authorizeButtonRect;
- (NSRect)itemRectAtIndex:(NSInteger)index;
- (NSRect)tagRectForItemAtIndex:(NSInteger)index;
- (NSRect)tagTextRectForItemAtIndex:(NSInteger)index;
- (NSRect)modeTextRectAtIndex:(NSInteger)index;
- (NSRect)finderButtonRectForItemAtIndex:(NSInteger)index;
- (NSRect)copyButtonRectForItemAtIndex:(NSInteger)index;
- (NSRect)finderTextRectForItemAtIndex:(NSInteger)index;
- (NSRect)copyTextRectForItemAtIndex:(NSInteger)index;

- (NSString *)capacityTextForVerify;
- (NSArray<NSString *> *)tierTextsForVerify;
- (NSString *)summaryForVerify;
- (NSString *)headerTextForVerify;
- (NSArray<NSString *> *)rowTitlesForVerify;
- (NSArray<NSString *> *)rowBodiesForVerify;
- (NSArray<NSString *> *)rowPathsForVerify;
@end

NS_ASSUME_NONNULL_END
