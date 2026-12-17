// 模型配置：全局唯一配置层。供应商预设写死在注册表里（现在两家：MiniMax / 美团 LongCat），
// 每家配 API Key / 模型 / 接入点，再选一个全局默认模型。
// Key 只存本机 Models/models.json（0600、原子写 + .bak），不进 NSUserDefaults、不进日志。
// 以后项目里任何用到模型的地方，只许从 activeRoute 取参数走 DeskModelClient，
// 不许自写 URL、自存 Key。与签到中心的 MiniMax 设备码 OAuth 完全独立，互不复用。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class DeskModelRoute;   // 下面有按 route 反查能力的函数，先前向声明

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

// —— 模型能力上限（官方文档 + 实测边界，2026-12-01）——
// 每家能拉到多大的「思考强度」和「最大输出」，以及档位列表。
// 注意两家都没有可调的思考强度旋钮：
//   LongCat  thinking_budget 固定 65536，传别的值被忽略；只能开/关思考（thinking:{type:enabled|disabled}）。
//   MiniMax  M3 系列不提供推理深度档位，thinking:{type:adaptive} 就是上限；
//            M3.1-Flash 强制思考，传 disabled 直接 400（实测）。
// 所以「思考强度」这一项在两家都只有「最大」一档可选 —— 菜单如实反映厂商能力，不造假旋钮。
typedef NS_ENUM(NSInteger, DeskModelThinking) {
    DeskModelThinkingMax = 0,      // 思考拉满（LongCat 开思考 / MiniMax adaptive）
};

// 该模型的最大输出 token 数（= max_tokens / max_completion_tokens 的硬上限）。
// LongCat-2.5 = 262144（超了 400）；MiniMax-M3 = 524288，M3.1-Flash = 204800。
NSInteger DeskModelProviderMaxOutputTokens(DeskModelProvider p, NSString *model);
// 该模型可用的思考档位（目前两家都只有「最大」一档）。
NSArray<NSNumber *> *DeskModelProviderThinkingLevels(DeskModelProvider p, NSString *model);
// 档位的中文显示名。
NSString *DeskModelThinkingLevelLabel(DeskModelProvider p, NSString *model, DeskModelThinking level);
// 该档位对应的 thinking_budget（LongCat 固定 65536；MiniMax 无此参数 → 0 表示不发）。
NSInteger DeskModelProviderThinkingBudget(DeskModelProvider p, NSString *model, DeskModelThinking level);
// 该模型/供应商是否强制开启思考（关不掉 → 菜单不给「关闭」选项）。
BOOL DeskModelProviderThinkingMandatory(DeskModelProvider p, NSString *model);
// 该供应商是否支持服务端联网搜索（MiniMax 的 web_search Server Tool）。
// MiniMax：支持，走 Anthropic Messages 通道，同一把 Key、不用额外申请。
// LongCat：暂未确认可用，按不可用处理 —— 依赖联网的功能会自动退到本地直抓兜底。
BOOL DeskModelProviderSupportsServerWebSearch(DeskModelProvider p);
// 按 route.providerID 反查供应商能力（providerID 认不出来一律按不支持处理）。
BOOL DeskModelRouteSupportsServerWebSearch(DeskModelRoute *route);
// 档位化的最大输出候选（按模型上限往下切的几档），供菜单勾选。
NSArray<NSNumber *> *DeskModelProviderOutputLevels(DeskModelProvider p, NSString *model);

// 一次调用的完整参数（不可变）。
@interface DeskModelRoute : NSObject
@property (nonatomic, copy, readonly) NSString *providerID;
@property (nonatomic, copy, readonly) NSString *providerName;
@property (nonatomic, copy, readonly) NSString *baseURL;
@property (nonatomic, copy, readonly) NSString *apiKey;
@property (nonatomic, copy, readonly) NSString *model;
// 思考强度与最大输出（用户在「模型配置」里设的，已折算成请求参数）。
@property (nonatomic, readonly) DeskModelThinking thinking;
@property (nonatomic, readonly) NSInteger maxOutputTokens;
- (instancetype)initWithProviderID:(NSString *)pid
                      providerName:(NSString *)name
                           baseURL:(NSString *)baseURL
                            apiKey:(NSString *)apiKey
                             model:(NSString *)model
                          thinking:(DeskModelThinking)thinking
                   maxOutputTokens:(NSInteger)maxOutputTokens NS_DESIGNATED_INITIALIZER;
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

// 思考强度与最大输出：默认就是该模型的上限（厂商能力拉满）。
// 换模型时这两个值要重算 —— 上限是跟着模型走的（见 DeskModelProviderMaxOutputTokens）。
- (DeskModelThinking)thinkingForProvider:(DeskModelProvider)p;
- (BOOL)setThinking:(DeskModelThinking)level forProvider:(DeskModelProvider)p;
- (NSInteger)maxOutputTokensForProvider:(DeskModelProvider)p;
- (BOOL)setMaxOutputTokens:(NSInteger)tokens forProvider:(DeskModelProvider)p;  // 必须在档位列表内

// 无 key → nil。activeRoute 是默认模型的 route；默认模型没配 Key 也是 nil。
- (nullable DeskModelRoute *)routeForProvider:(DeskModelProvider)p;
- (nullable DeskModelRoute *)activeRoute;
@end

NS_ASSUME_NONNULL_END