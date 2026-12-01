// 磁盘档位与判定结果：扫描层、模型层、视图层共用同一份词汇。
// 四档：可直接清理 / 需确认 / 勿动 / 未知（未知绝不等于可清理）。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeskDiskLevel) {
    DeskDiskLevelUnknown = 0,   // 判不出来 → 标「未知 · 需人工确认」
    DeskDiskLevelClean,          // 可直接清理
    DeskDiskLevelConfirm,        // 需确认
    DeskDiskLevelKeep,           // 勿动
};

// 档位文案（界面与模型协议共用一套，避免各处另写）
NSString *DeskDiskLevelText(DeskDiskLevel level);          // 可清理 / 需确认 / 勿动 / 未知
NSString *DeskDiskLevelTag(DeskDiskLevel level);           // 浮层里的标签词
NSString *DeskDiskLevelName(DeskDiskLevel level);          // 「可直接清理」这类长名
NSString *DeskDiskLevelKey(DeskDiskLevel level);           // 机器可读：clean/confirm/keep/unknown
// 字符串 → 档位。认不出来返回 Unknown（不猜）。
DeskDiskLevel DeskDiskLevelFromKey(NSString *_Nullable key);
// 颜色统一走 palette 的角色色，这里只给语义名，视图自己取色
BOOL DeskDiskLevelIsActionable(DeskDiskLevel level);       // clean / confirm 算「值得管」

// 一条占用的判定结果。
@interface DeskDiskVerdict : NSObject
@property (nonatomic, copy) NSString *path;     // 显示用路径（家目录已替换成 ~）
@property (nonatomic, copy) NSString *name;     // 中文名（模型给或规则给）
@property (nonatomic, assign) DeskDiskLevel level;
@property (nonatomic, copy) NSString *plain;    // 白话解说（给非技术用户看）
@property (nonatomic, copy) NSString *tech;     // 技术备注（给想看依据的人看）
@property (nonatomic, copy) NSString *source;   // 「模型」/「规则」
@property (nonatomic, assign) double sizeBytes;
@property (nonatomic, assign) double deltaBytes; // 变化检测：与基线快照的差
@property (nonatomic, assign) NSTimeInterval mtime;

- (instancetype)initWithPath:(NSString *)path
                        name:(NSString *)name
                       level:(DeskDiskLevel)level
                       plain:(NSString *)plain
                        tech:(NSString *)tech
                      source:(NSString *)source
                  sizeBytes:(double)sizeBytes;

// 缓存键：路径 + 体积桶。体积涨到另一个桶才重新问模型，
// 否则同一个目录会因为几 MB 的抖动反复烧 token。
+ (NSString *)cacheKeyForPath:(NSString *)path sizeBytes:(double)sizeBytes;
@end

// —— 兜底规则（纯函数，断言直接喂路径）——
// 家目录一律换成 ~ 再比对：规则表、模型输入、界面显示用同一套路径写法。
NSString *DeskDiskTildePath(NSString *path);
DeskDiskLevel DeskDiskRuleLevelForPath(NSString *path);
NSString *DeskDiskRuleNameForPath(NSString *path);
NSString *DeskDiskRulePlainForPath(NSString *path, DeskDiskLevel level);
NSString *DeskDiskRuleTechForPath(NSString *path, DeskDiskLevel level);
DeskDiskVerdict *DeskDiskRuleVerdictForPath(NSString *path, double sizeBytes);

// 去掉父子重复：按体积从大到小过一遍，后到的条目如果落在已保留条目的子树里就丢掉；
// 反之若子条目几乎占满父条目（≥90%），用更具体的子条目替换父条目。
// 例：「用户总目录 95.5 GB」和「个人文件 95.3 GB」只该留一个。
NSArray<DeskDiskVerdict *> *DeskDiskCollapseNested(NSArray<DeskDiskVerdict *> *items);

// 「有效条目集」：把有下级的父条目换成它的下级，同一块地方只算一次。
// 扫描会同时拿到卷下一级（depth 0）和下钻子项（depth 1），直接全加就重复计了
// （本机重复了 190 GB：Users 101 GB + Users/hujie 95.3 GB 算了两次）。
// 替换后：Users 被它的子项顶替，Users/hujie 没有子项就留着 —— 总量与列表都对得上。
NSArray<DeskDiskVerdict *> *DeskDiskEffectiveItems(NSArray<DeskDiskVerdict *> *items);

NS_ASSUME_NONNULL_END
