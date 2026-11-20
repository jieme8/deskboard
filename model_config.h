// 模型配置：全局唯一配置层。供应商预设写死在注册表里（现在两家：MiniMax / 美团 LongCat），
// 每家配 API Key / 模型 / 接入点，再选一个全局默认模型。
// Key 只存本机 Models/models.json（0600、原子写 + .bak），不进 NSUserDefaults、不进日志。
// 以后项目里任何用到模型的地方，只许从 activeRoute 取参数走 DeskModelClient，
// 不许自写 URL、自存 Key。与签到中心的 MiniMax 设备码 OAuth 完全独立，互不复用。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeskModelProvider) {
    DeskModelProviderMiniMax = 0,
    DeskModelProviderLongCat = 1,
};

// —— 预设注册表（纯函数，不可变；加第三家只改这里）——
NSInteger DeskModelProviderCount(void);
BOOL DeskModelProviderValid(DeskModelProvider p);
NSString *DeskModelProviderID(DeskModelProvider p);        // "minimax" / "longcat"
NSString *DeskModelProviderName(DeskModelProvider p);      // "MiniMax" / "美团 LongCat"
NSArray<NSString *> *DeskModelProviderModels(DeskModelProvider p);
NSString *DeskModelProviderDefaultModel(DeskModelProvider p);
NSArray<NSString *> *DeskModelProviderBaseURLs(DeskModelProvider p);   // 都含 /v1，无尾斜杠
NSString *DeskModelProviderDefaultBaseURL(DeskModelProvider p);
NSString *DeskModelProviderKeyPageURL(DeskModelProvider p);
NSString *DeskModelProviderKeyHint(DeskModelProvider p);
// 菜单里的接入点显示名（国内 api.minimaxi.com / 国际 api.minimax.io / api.longcat.chat）
NSString *DeskModelBaseURLLabel(DeskModelProvider p, NSString *baseURL);
// Key 掩码：≥12 位露前 4…后 4，更短一律 @"…"，空 key 返回 @""。完整 key 永不上屏。
NSString *DeskModelMaskKey(NSString *key);

// 一次调用的完整参数（不可变）。
@interface DeskModelRoute : NSObject
@property (nonatomic, copy, readonly) NSString *providerID;
@property (nonatomic, copy, readonly) NSString *providerName;
@property (nonatomic, copy, readonly) NSString *baseURL;
@property (nonatomic, copy, readonly) NSString *apiKey;
@property (nonatomic, copy, readonly) NSString *model;
- (instancetype)initWithProviderID:(NSString *)pid
                      providerName:(NSString *)name
                           baseURL:(NSString *)baseURL
                            apiKey:(NSString *)apiKey
                             model:(NSString *)model NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface DeskModelConfig : NSObject
// path 是 models.json 的完整路径（…/DeskBoard/Models/models.json）。
- (instancetype)initWithPath:(NSString *)path NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

- (BOOL)load;   // 文件不在 / 坏了 → 回预设默认，不崩；坏文件会留档 models.json.bad
- (BOOL)save;   // 0600 + 原子写；覆盖前把旧文件备份成 .bak（0600）

- (DeskModelProvider)defaultProvider;
- (BOOL)setDefaultProvider:(DeskModelProvider)p;

- (BOOL)hasKeyForProvider:(DeskModelProvider)p;
- (nullable NSString *)apiKeyForProvider:(DeskModelProvider)p;   // 原始 key，只给调用口
- (NSString *)maskedKeyForProvider:(DeskModelProvider)p;         // 菜单/日志用；无 key → @""
// key  trim 后非空才接受；成功即落盘。返回 NO 时 err 带原因。
- (BOOL)setApiKey:(NSString *)key forProvider:(DeskModelProvider)p
            error:(NSError *_Nullable *_Nullable)err;
// 清 key；模型与接入点回预设默认。成功即落盘。
- (BOOL)clearProvider:(DeskModelProvider)p;

- (NSString *)modelForProvider:(DeskModelProvider)p;
- (BOOL)setModel:(NSString *)model forProvider:(DeskModelProvider)p;    // 必须在预设列表
- (NSString *)baseURLForProvider:(DeskModelProvider)p;
- (BOOL)setBaseURL:(NSString *)url forProvider:(DeskModelProvider)p;    // 必须在预设接入点列表

// 无 key → nil。activeRoute 是默认模型的 route；默认模型没配 Key 也是 nil。
- (nullable DeskModelRoute *)routeForProvider:(DeskModelProvider)p;
- (nullable DeskModelRoute *)activeRoute;
@end

NS_ASSUME_NONNULL_END