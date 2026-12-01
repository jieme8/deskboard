// 兜底规则：模型不可用 / 429 / JSON 畸形 / 校验不过时接管这一档判定。
// 规则只看路径形状，命中不了就交回「未知」，绝不静默判成「可清理」——
// 把重要文件误标成能删，比说不知道严重得多。
#import "disk_rules.h"

NSString *DeskDiskLevelText(DeskDiskLevel level) {
    switch (level) {
        case DeskDiskLevelClean:   return @"可清理";
        case DeskDiskLevelConfirm: return @"需确认";
        case DeskDiskLevelKeep:    return @"勿动";
        case DeskDiskLevelUnknown:
        default:                   return @"未知";
    }
}

NSString *DeskDiskLevelTag(DeskDiskLevel level) {
    switch (level) {
        case DeskDiskLevelClean:   return @"可清理";
        case DeskDiskLevelConfirm: return @"需确认";
        case DeskDiskLevelKeep:    return @"勿动";
        case DeskDiskLevelUnknown:
        default:                   return @"未知";
    }
}

NSString *DeskDiskLevelName(DeskDiskLevel level) {
    switch (level) {
        case DeskDiskLevelClean:   return @"可直接清理";
        case DeskDiskLevelConfirm: return @"需确认";
        case DeskDiskLevelKeep:    return @"勿动";
        case DeskDiskLevelUnknown:
        default:                   return @"未知 · 需人工确认";
    }
}

NSString *DeskDiskLevelKey(DeskDiskLevel level) {
    switch (level) {
        case DeskDiskLevelClean:   return @"clean";
        case DeskDiskLevelConfirm: return @"confirm";
        case DeskDiskLevelKeep:    return @"keep";
        case DeskDiskLevelUnknown:
        default:                   return @"unknown";
    }
}

DeskDiskLevel DeskDiskLevelFromKey(NSString *key) {
    if ([key isEqualToString:@"clean"])   return DeskDiskLevelClean;
    if ([key isEqualToString:@"confirm"]) return DeskDiskLevelConfirm;
    if ([key isEqualToString:@"keep"])    return DeskDiskLevelKeep;
    return DeskDiskLevelUnknown;
}

BOOL DeskDiskLevelIsActionable(DeskDiskLevel level) {
    return level == DeskDiskLevelClean || level == DeskDiskLevelConfirm;
}

@implementation DeskDiskVerdict

- (instancetype)initWithPath:(NSString *)path
                        name:(NSString *)name
                       level:(DeskDiskLevel)level
                       plain:(NSString *)plain
                        tech:(NSString *)tech
                      source:(NSString *)source
                  sizeBytes:(double)sizeBytes {
    if ((self = [super init])) {
        _path = [path copy] ?: @"";
        _name = [name copy] ?: @"";
        _level = level;
        _plain = [plain copy] ?: @"";
        _tech = [tech copy] ?: @"";
        _source = [source copy] ?: @"规则";
        _sizeBytes = sizeBytes;
    }
    return self;
}

// 体积桶按 16 MB 一档：几 MB 的抖动不该让缓存失效，
// 但涨了几百 MB 就该重新问一次模型。
+ (NSString *)cacheKeyForPath:(NSString *)path sizeBytes:(double)sizeBytes {
    unsigned long long bucket = (unsigned long long)(sizeBytes / (16.0 * 1024.0 * 1024.0));
    return [NSString stringWithFormat:@"%@|%llu", path ?: @"", bucket];
}

@end

#pragma mark - 规则表

typedef NS_ENUM(NSInteger, DeskDiskMatch) {
    DeskDiskMatchPrefix = 0,   // 前缀匹配
    DeskDiskMatchSuffix,       // 后缀匹配
    DeskDiskMatchEqual,        // 全等
};

typedef struct {
    __unsafe_unretained NSString *pattern;
    DeskDiskMatch match;
    DeskDiskLevel level;
    __unsafe_unretained NSString *name;    // 中文名，nil = 取路径末级
    __unsafe_unretained NSString *plain;   // 白话，nil = 用档位通用话
    __unsafe_unretained NSString *tech;    // 技术备注
} DeskDiskRule;

// 顺序即优先级：先命中先用。系统/应用本体排在前面，
// 因为「/Library/Caches 可清理」和「/Library 是公共库」必须靠顺序区分。
static const DeskDiskRule kRules[] = {
    // —— 勿动：系统与应用本体 ——
    { @"/System",        DeskDiskMatchPrefix, DeskDiskLevelKeep, @"macOS 系统",     nil, @"系统文件"},
    { @"/Applications",  DeskDiskMatchPrefix, DeskDiskLevelKeep, @"已安装的软件", nil, @"应用本体"},
    { @"/private",       DeskDiskMatchPrefix, DeskDiskLevelKeep, @"系统临时文件", nil, @"系统缓存与交换数据"},
    { @"/usr",           DeskDiskMatchPrefix, DeskDiskLevelKeep, @"系统程序",     nil, @"系统自带程序"},
    { @"/opt",           DeskDiskMatchPrefix, DeskDiskLevelKeep, @"第三方工具",   nil, @"安装的第三方工具"},
    { @"/bin",           DeskDiskMatchPrefix, DeskDiskLevelKeep, @"系统命令",     nil, @"系统命令"},
    { @"/sbin",          DeskDiskMatchPrefix, DeskDiskLevelKeep, @"系统命令",     nil, @"系统命令"},
    { @"/Volumes",       DeskDiskMatchPrefix, DeskDiskLevelKeep, @"外置磁盘",     nil, @"已挂载的卷"},
    { @"/Library/Caches", DeskDiskMatchPrefix, DeskDiskLevelClean, @"系统缓存",   @"系统和应用临时存资料的地方，删掉会自己长回来。", @"系统与应用缓存"},
    { @"/Library/Logs",  DeskDiskMatchPrefix, DeskDiskLevelClean, @"系统日志",   @"系统留下的流水账，平时没人看。", @"历史日志"},
    { @"/Library",       DeskDiskMatchPrefix, DeskDiskLevelKeep, @"软件公共库",   nil, @"所有软件共用的公共库"},

    // —— 用户目录里在用的数据 ——
    { @"~/Library/Application Support", DeskDiskMatchPrefix, DeskDiskLevelKeep, @"应用数据", nil, @"软件的用户数据"},
    { @"~/Library/Containers",         DeskDiskMatchPrefix, DeskDiskLevelKeep, @"应用数据", nil, @"沙盒应用数据"},
    { @"~/Library/Group Containers",   DeskDiskMatchPrefix, DeskDiskLevelKeep, @"应用数据", nil, @"共享应用数据"},
    { @"~/Library/Mail",               DeskDiskMatchPrefix, DeskDiskLevelKeep, @"邮件",     nil, @"邮件数据"},
    { @"~/Library/Messages",           DeskDiskMatchPrefix, DeskDiskLevelKeep, @"聊天记录", nil, @"消息数据"},
    { @"~/Library/Keychains",          DeskDiskMatchPrefix, DeskDiskLevelKeep, @"钥匙串",   nil, @"凭据"},
    { @"~/Library/Developer/Xcode/DerivedData", DeskDiskMatchPrefix, DeskDiskLevelClean, @"编译缓存", @"编译时留下的中间产物，删了下次编译会重来一遍。", @"DerivedData"},
    { @"~/Library/Developer/CoreSimulator/Caches", DeskDiskMatchPrefix, DeskDiskLevelClean, @"模拟器缓存", @"模拟器的临时资料，删掉会自己长回来。", @"模拟器缓存"},
    { @"~/Library/Developer/CoreSimulator",       DeskDiskMatchPrefix, DeskDiskLevelClean, @"iPhone 模拟器", @"以前下的一整套 iPhone 模拟器，用不上了，删了不影响现在的项目。", @"模拟器 runtime"},
    { @"~/Library/Caches", DeskDiskMatchPrefix, DeskDiskLevelClean, @"临时缓存", @"系统和应用临时存资料的地方，删掉会自己长回来。", @"缓存"},
    { @"~/Library/Logs",   DeskDiskMatchPrefix, DeskDiskLevelClean, @"运行日志", @"程序以前留下的流水账，平时没人看。", @"日志"},
    { @"~/.Trash", DeskDiskMatchEqual, DeskDiskLevelClean, @"废纸篓", @"扔进废纸篓还没清的东西，清空就真没了。", @"废纸篓"},

    // —— 需确认：可能有价值 ——
    { @"~/Downloads", DeskDiskMatchPrefix, DeskDiskLevelConfirm, @"下载文件夹", @"下载堆在那儿的东西，多半是装完就没理的安装包，自己挑挑。", @"下载物"},
    { @"~/Documents", DeskDiskMatchPrefix, DeskDiskLevelConfirm, @"文稿",       @"你自己的文档，得自己看看有没有用。", @"个人文件"},
    { @"~/Desktop",   DeskDiskMatchPrefix, DeskDiskLevelConfirm, @"桌面",       @"桌面上摊着的文件，自己挑挑。", @"个人文件"},
    { @"~/Movies",    DeskDiskMatchPrefix, DeskDiskLevelConfirm, @"影片文件夹", @"你的影视文件，删了就没了，你自己拿主意。", @"影视文件"},
    { @"~/Music",     DeskDiskMatchPrefix, DeskDiskLevelConfirm, @"音乐",       @"你的音乐文件，删了就没了，你自己拿主意。", @"媒体文件"},
    { @"~/Pictures",  DeskDiskMatchPrefix, DeskDiskLevelConfirm, @"图片",       @"你的照片，删了就没了，你自己拿主意。", @"图片"},
    { @"/node_modules", DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"项目依赖包", @"项目自动下载的零件包，删了下次做项目重装就有。", @"依赖目录"},
    { @"/Pods",          DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"项目依赖包", @"iOS 项目自动下载的零件包，删了下次 pod install 会重来。", @"依赖目录"},
    { @"/.build",        DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"编译产物", @"swift 编译留下的中间产物，重编译会重来。", @"构建目录"},
    { @"/target",        DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"编译产物", @"Java 项目编译留下的中间产物，重编译会重来。", @"构建目录"},
    { @"/.venv",         DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"虚拟环境", @"Python 虚拟环境，删了下次重建就有。", @"虚拟环境"},
    { @"/.npm",          DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"npm 缓存",  @"下载 npm 包时留的存货，删了下次装包会重新下载。", @"包管理器缓存"},
    { @"/.gradle",       DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"Gradle 缓存", @"构建时留的存货，删了下次构建会重新下载。", @"构建缓存"},
    { @"/.cargo",        DeskDiskMatchSuffix, DeskDiskLevelConfirm, @"Rust 缓存", @"Rust 工具链的存货，删了下次编译会重新下载。", @"包管理器缓存"},
};

static const NSUInteger kRuleCount = sizeof(kRules) / sizeof(kRules[0]);

// 把家目录换成 ~：规则表按 ~ 写，模型看到的路径也按 ~ 写，两边同一把尺。
NSString *DeskDiskTildePath(NSString *path) {
    if (!path.length) return path ?: @"";
    NSString *home = NSHomeDirectory();
    if (home.length && [path hasPrefix:home]) {
        NSString *rest = [path substringFromIndex:home.length];
        if ([rest isEqualToString:@"/"] || [rest hasPrefix:@"/"]) {
            return [@"~" stringByAppendingString:rest];
        }
    }
    return path;
}

static BOOL DeskDiskRuleMatches(const DeskDiskRule *rule, NSString *path) {
    switch (rule->match) {
        case DeskDiskMatchPrefix: return [path hasPrefix:rule->pattern];
        case DeskDiskMatchSuffix: return [path hasSuffix:rule->pattern];
        case DeskDiskMatchEqual:  return [path isEqualToString:rule->pattern];
    }
    return NO;
}

static const DeskDiskRule *DeskDiskFindRule(NSString *path) {
    for (NSUInteger i = 0; i < kRuleCount; i++) {
        if (DeskDiskRuleMatches(&kRules[i], path)) return &kRules[i];
    }
    return NULL;
}

// 末级目录名（去掉尾斜杠）
static NSString *DeskDiskLastComponent(NSString *path) {
    NSString *p = path;
    while ([p hasSuffix:@"/"] && p.length > 1) p = [p substringToIndex:p.length - 1];
    NSRange slash = [p rangeOfString:@"/" options:NSBackwardsSearch];
    if (slash.location == NSNotFound) return p;
    return [p substringFromIndex:slash.location + 1];
}

// 通用话术：规则命中但没写专属白话时用这个。
static NSString *DeskDiskGenericPlain(DeskDiskLevel level, NSString *name) {
    switch (level) {
        case DeskDiskLevelClean:
            return [NSString stringWithFormat:@"%@，可以清掉，删了会自己长回来。", name ?: @"这块"];
        case DeskDiskLevelConfirm:
            return @"这块得你自己看一眼再决定要不要动。";
        case DeskDiskLevelKeep:
            return @"这是系统或软件的一部分，不用管。";
        case DeskDiskLevelUnknown:
        default:
            return @"看不出具体是什么，得你自己打开看看。";
    }
}

// 纯函数：路径 → 档位。断言直接喂路径。
DeskDiskLevel DeskDiskRuleLevelForPath(NSString *path) {
    const DeskDiskRule *r = DeskDiskFindRule(DeskDiskTildePath(path ?: @""));
    return r ? r->level : DeskDiskLevelUnknown;
}

// 纯函数：路径 → 中文名。
NSString *DeskDiskRuleNameForPath(NSString *path) {
    NSString *p = DeskDiskTildePath(path ?: @"");
    const DeskDiskRule *r = DeskDiskFindRule(p);
    if (r && r->name) return r->name;
    NSString *last = DeskDiskLastComponent(p);
    return last.length ? last : @"未知名";
}

// 纯函数：路径 → 白话解说。
NSString *DeskDiskRulePlainForPath(NSString *path, DeskDiskLevel level) {
    NSString *p = DeskDiskTildePath(path ?: @"");
    const DeskDiskRule *r = DeskDiskFindRule(p);
    if (r && r->plain) return r->plain;
    return DeskDiskGenericPlain(level, DeskDiskRuleNameForPath(p));
}

// 纯函数：路径 → 技术备注。
NSString *DeskDiskRuleTechForPath(NSString *path, DeskDiskLevel level) {
    NSString *p = DeskDiskTildePath(path ?: @"");
    const DeskDiskRule *r = DeskDiskFindRule(p);
    if (r && r->tech) return r->tech;
    return DeskDiskLevelName(level);
}

// 父子关系：child 是否在 parent 的子树里（按目录边界比，/a/b 不算 /a/bc 的父级）
static BOOL DeskDiskIsDescendant(NSString *child, NSString *parent) {
    if (!child.length || !parent.length || [child isEqualToString:parent]) return NO;
    NSString *prefix = [parent hasSuffix:@"/"] ? parent : [parent stringByAppendingString:@"/"];
    return [child hasPrefix:prefix];
}

NSArray<DeskDiskVerdict *> *DeskDiskCollapseNested(NSArray<DeskDiskVerdict *> *items) {
    NSArray<DeskDiskVerdict *> *sorted = [items sortedArrayUsingComparator:^NSComparisonResult(DeskDiskVerdict *a, DeskDiskVerdict *b) {
        if (a.sizeBytes > b.sizeBytes) return NSOrderedAscending;
        if (a.sizeBytes < b.sizeBytes) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray<DeskDiskVerdict *> *kept = [NSMutableArray array];
    for (DeskDiskVerdict *v in sorted) {
        NSInteger replaceAt = -1;
        BOOL drop = NO;
        for (NSInteger i = 0; i < (NSInteger)kept.count; i++) {
            DeskDiskVerdict *k = kept[i];
            if (DeskDiskIsDescendant(v.path, k.path)) {
                // v 是 k 的后代（按体积降序，父一定先到）。
                // 只有「几乎一样大」才算重复：用更具体的 v 替换 k。
                // 远小于父条目的子条目不是重复（父里还有别的东西），两条都留 ——
                // 比如「个人文件 95.3 GB」和它里面的「Library 40 GB」，都有信息量。
                if (k.sizeBytes > 0 && v.sizeBytes >= k.sizeBytes * 0.9) replaceAt = i;
                break;
            }
            if (DeskDiskIsDescendant(k.path, v.path)) {
                // 理论上不会发生（按体积降序），保险起见按同一套规则处理
                drop = YES;
                break;
            }
        }
        if (replaceAt >= 0) kept[replaceAt] = v;
        else if (!drop) [kept addObject:v];
    }
    return kept;
}

NSArray<DeskDiskVerdict *> *DeskDiskEffectiveItems(NSArray<DeskDiskVerdict *> *items) {
    NSMutableArray<DeskDiskVerdict *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *replaced = [NSMutableSet set];
    for (DeskDiskVerdict *v in items) {
        for (DeskDiskVerdict *w in items) {
            if (w == v) continue;
            if (DeskDiskIsDescendant(w.path, v.path)) { [replaced addObject:v.path]; break; }
        }
    }
    for (DeskDiskVerdict *v in items) {
        if ([replaced containsObject:v.path]) continue;
        [out addObject:v];
    }
    return out;
}

// 兜底出一条完整判定。模型层判不出来时用它。
DeskDiskVerdict *DeskDiskRuleVerdictForPath(NSString *path, double sizeBytes) {
    NSString *p = DeskDiskTildePath(path ?: @"");
    DeskDiskLevel level = DeskDiskRuleLevelForPath(p);
    return [[DeskDiskVerdict alloc] initWithPath:p
                                            name:DeskDiskRuleNameForPath(p)
                                           level:level
                                           plain:DeskDiskRulePlainForPath(p, level)
                                            tech:DeskDiskRuleTechForPath(p, level)
                                          source:@"规则"
                                      sizeBytes:sizeBytes];
}
