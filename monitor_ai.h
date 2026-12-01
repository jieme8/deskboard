// 模型解读层：把一次告警的证据快照交给大模型，拿回一句「是什么问题」和几条建议。
//
// 三条硬规矩写死在 system prompt 里，任何一条违反就整条丢弃、回落本地结论：
//   1. 不许出现行话与英文缩写（kernel_task / runtime / XPC 这类等于没说）。
//   2. 顺序固定：这是什么 → 占多大 → 你该怎么办。
//   3. 不许替用户做决定，不许承诺「关掉绝对没事」。
//
// 校验是硬的，两道闸一起把关（照 disk_ai 的路子 —— 模型不听提示就当校验不过）：
//   · 数字回指：输出里的每个数字都必须能在本地输入里找得到。找不到 = 模型编的，丢。
//   · 禁数字禁单位：输出里一个字都不许有数字、百分号和单位。当前值、占比、温度
//     全部由本地渲染（模型说「占用 96%」既是重复，也可能口径不同 —— 界面上会骗人）。
//     单位尤其危险：模型会把 GiB 翻成「吉字节」，和卡面上的写法对不上。
//
// 还有一道本地闸：榜首占比太低时（本层判为「归因不成立」），即使模型自己说
// 「证据充分」，我们也强制降级成「无法判断」—— 宁可说不知道，也不硬凑一个元凶。
#import <Foundation/Foundation.h>
#import "monitor_alert.h"
#import "model_config.h"

NS_ASSUME_NONNULL_BEGIN

// 模型给的结论。
@interface DeskAlertAIVerdict : NSObject
@property (nonatomic, copy)   NSString *headline;     // 一句话结论
@property (nonatomic, copy)   NSString *plain;        // 大白话说明
@property (nonatomic, copy)   NSArray<NSString *> *advice;   // 2~3 条建议
@property (nonatomic, copy)   NSString *confidence;   // ok / warn / unk
@property (nonatomic, copy)   NSString *source;       // 「AI 解读 · MiniMax-M3.1-Flash · 11:42:05」
@property (nonatomic, copy, nullable) NSString *modelName;
@end

// —— 纯函数（断言直接喂样本，不联网）——

// 构造发给模型的消息数组。载荷是**纯文本**，不是 JSON：
// NSJSONSerialization 会把 / 转义成 \/（"~\/Downloads"），模型照抄回来就对不上，
// 整批会被判废 —— 这条路在磁盘分类上走过弯路，别再改回 JSON。
NSArray<NSDictionary *> *DeskAlertAIMessages(DeskAlertSnapshot *snap);

// 载荷正文（纯文本），单独露出来给校验和日志看。
NSString *DeskAlertAIPayloadText(DeskAlertSnapshot *snap);

// 解析 + 硬校验模型返回。返回 nil 表示这条不可用（errOut 带原因）。
NSString *_Nullable DeskAlertAIExtractJSON(NSString *text);
DeskAlertAIVerdict *_Nullable DeskAlertAIParseResponse(NSString *text,
                                                        DeskAlertSnapshot *snap,
                                                        NSString *_Nullable *_Nullable errOut);

// 置信度的本地复核：归因不成立就强制「无法判断」，不许模型自己拍。
NSString *DeskAlertAIConfidence(NSString *modelConfidence, DeskAlertSnapshot *snap);

// 解读层。
@interface DeskMonitorAI : NSObject

- (instancetype)initWithConfig:(nullable DeskModelConfig *)config NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

// 解读一次告警。completion 在主线程。
// 失败（没配 Key / 请求出错 / 正文为空 / 校验不过）一律回 nil + err，
// 调用方负责回落本地结论 —— 这一层不自己兜底，也不吞错误。
// 冷却不在这一层（那是告警层的事），菜单「解读当前状态…」直接调它。
- (void)explainSnapshot:(DeskAlertSnapshot *)snap
              completion:(void (^)(DeskAlertAIVerdict *_Nullable verdict, NSError *_Nullable err))completion;

@end

NS_ASSUME_NONNULL_END
