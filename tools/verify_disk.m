// 磁盘空间的回归断言：不依赖界面、不联网。用法：verify_disk
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import "disk_rules.h"
#import "disk_scan.h"
#import "disk_ai.h"
#import "disk_view.h"

static int gFail = 0;
static int gPass = 0;

static void ok(BOOL cond, NSString *what) {
    if (cond) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n", what.UTF8String);
}

static void eqStr(NSString *got, NSString *want, NSString *what) {
    BOOL same = (got == want) || [got isEqualToString:want];
    if (same) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %s\n      实得 %s\n",
            what.UTF8String, want.UTF8String, got.UTF8String);
}

static void eqInt(long got, long want, NSString *what) {
    if (got == want) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %ld\n      实得 %ld\n", what.UTF8String, want, got);
}

static void eqDouble(double got, double want, double eps, NSString *what) {
    if (fabs(got - want) <= eps) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %.4f\n      实得 %.4f\n", what.UTF8String, want, got);
}

#pragma mark - 规则层

static void testRules(void) {
    // 系统与本体：勿动
    eqInt(DeskDiskRuleLevelForPath(@"/System"), DeskDiskLevelKeep, @"/System 应为勿动");
    eqInt(DeskDiskRuleLevelForPath(@"/Applications"), DeskDiskLevelKeep, @"/Applications 应为勿动");
    eqInt(DeskDiskRuleLevelForPath(@"/private/var/folders"), DeskDiskLevelKeep, @"/private 应为勿动");
    eqInt(DeskDiskRuleLevelForPath(@"/Library"), DeskDiskLevelKeep, @"/Library 应为勿动");
    // 可再生：可清理（/Library/Caches 要压在 /Library 前面命中）
    eqInt(DeskDiskRuleLevelForPath(@"/Library/Caches"), DeskDiskLevelClean, @"/Library/Caches 应为可清理");
    eqInt(DeskDiskRuleLevelForPath(@"/Library/Logs"), DeskDiskLevelClean, @"/Library/Logs 应为可清理");
    eqInt(DeskDiskRuleLevelForPath(@"~/Library/Caches"), DeskDiskLevelClean, @"~/Library/Caches 应为可清理");
    eqInt(DeskDiskRuleLevelForPath(@"~/.Trash"), DeskDiskLevelClean, @"~/.Trash 应为可清理");
    eqInt(DeskDiskRuleLevelForPath(@"~/Library/Developer/Xcode/DerivedData"),
          DeskDiskLevelClean, @"DerivedData 应为可清理");
    // 需要人看一眼
    eqInt(DeskDiskRuleLevelForPath(@"~/Downloads"), DeskDiskLevelConfirm, @"~/Downloads 应为需确认");
    eqInt(DeskDiskRuleLevelForPath(@"~/Movies"), DeskDiskLevelConfirm, @"~/Movies 应为需确认");
    eqInt(DeskDiskRuleLevelForPath(@"/Users/x/proj/node_modules"),
          DeskDiskLevelConfirm, @"node_modules 应为需确认");
    // 在用的数据：勿动
    eqInt(DeskDiskRuleLevelForPath(@"~/Library/Application Support/SomeApp"),
          DeskDiskLevelKeep, @"Application Support 应为勿动");
    // 判不出来就是未知，绝不能是「可清理」
    eqInt(DeskDiskRuleLevelForPath(@"/Users/x/某目录/某文件"),
          DeskDiskLevelUnknown, @"杂项路径应为未知");
    ok(DeskDiskRuleLevelForPath(@"/Users/x/某目录") != DeskDiskLevelClean,
       @"判不出来的路径不许判成可清理");

    // 中文名：不该把英文目录名直接甩给用户
    eqStr(DeskDiskRuleNameForPath(@"/Applications"), @"已安装的软件", @"/Applications 中文名");
    eqStr(DeskDiskRuleNameForPath(@"~/Downloads"), @"下载文件夹", @"~/Downloads 中文名");
    eqStr(DeskDiskRuleNameForPath(@"~/.Trash"), @"废纸篓", @"~/.Trash 中文名");
    eqStr(DeskDiskRuleNameForPath(@"/Users/x/某目录"), @"某目录", @"杂项路径取末级目录名");

    // 白话：不许带行话
    NSString *plain = DeskDiskRulePlainForPath(@"/Users/x/proj/node_modules", DeskDiskLevelConfirm);
    ok(plain.length > 0 && plain.length <= 40, @"白话长度应在 40 字内");
    ok([plain rangeOfString:@"dependency"].location == NSNotFound, @"白话里不该出现 dependency");
    ok([plain rangeOfString:@"runtime"].location == NSNotFound, @"白话里不该出现 runtime");
    NSString *clean = DeskDiskRulePlainForPath(@"~/Library/Caches", DeskDiskLevelClean);
    ok(clean.length > 0 && clean.length <= 40, @"缓存白话长度应在 40 字内");

    // 家目录替换
    eqStr(DeskDiskTildePath([NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"]),
          @"~/Downloads", @"家目录应替换成 ~");
    eqStr(DeskDiskTildePath(@"/System"), @"/System", @"非家目录路径不该动");

    // 档位枚举与文案
    eqStr(DeskDiskLevelKey(DeskDiskLevelClean), @"clean", @"clean 键");
    eqStr(DeskDiskLevelKey(DeskDiskLevelConfirm), @"confirm", @"confirm 键");
    eqStr(DeskDiskLevelKey(DeskDiskLevelKeep), @"keep", @"keep 键");
    eqStr(DeskDiskLevelKey(DeskDiskLevelUnknown), @"unknown", @"unknown 键");
    eqInt(DeskDiskLevelFromKey(@"confirm"), DeskDiskLevelConfirm, @"confirm 反解");
    eqInt(DeskDiskLevelFromKey(@"随便写的"), DeskDiskLevelUnknown, @"认不出的键应回落未知");
    ok(DeskDiskLevelIsActionable(DeskDiskLevelClean), @"可清理算值得管");
    ok(!DeskDiskLevelIsActionable(DeskDiskLevelKeep), @"勿动不算值得管");

    // 缓存键：体积桶变化才换键
    NSString *k1 = [DeskDiskVerdict cacheKeyForPath:@"~/Downloads" sizeBytes:100.0 * 1024 * 1024];
    NSString *k2 = [DeskDiskVerdict cacheKeyForPath:@"~/Downloads" sizeBytes:110.0 * 1024 * 1024];
    NSString *k3 = [DeskDiskVerdict cacheKeyForPath:@"~/Downloads" sizeBytes:900.0 * 1024 * 1024];
    ok([k1 isEqualToString:k2], @"同一桶内的体积变化不该换缓存键");
    ok(![k1 isEqualToString:k3], @"跨桶的体积变化该换缓存键");
}

#pragma mark - 扫描层

static void testScan(void) {
    // du 输出解析
    NSString *out = @"1234\t/Users/x/Library/Caches\n5678\t/Users/x/Downloads\n";
    NSArray *rows = DeskDiskParseDuOutput(out);
    eqInt((long)rows.count, 2, @"du 输出应解析出两行");
    eqDouble([rows[0][@"kb"] doubleValue], 1234, 0.001, @"第一行体积");
    eqStr(rows[0][@"path"], @"/Users/x/Library/Caches", @"第一行路径");
    eqInt((long)DeskDiskParseDuOutput(@"").count, 0, @"空输出应解析出零行");
    eqInt((long)DeskDiskParseDuOutput(@"乱写的行\n").count, 0, @"没有制表符的行不该被解析");
    eqInt((long)DeskDiskParseDuOutput(@"-5\t/x\n").count, 0, @"负体积该被丢掉");

    // 权限受限计数
    NSString *err = @"du: /System/Volumes/Data/.Spotlight-V100: Operation not permitted\n"
                    @"du: /System/Volumes/Data/Library/Trial: Permission denied\n"
                    @"du: /Users/x/Library/Caches: Permission denied\n";
    eqInt(DeskDiskCountRestricted(err), 3, @"受限路径数");
    eqInt(DeskDiskCountRestricted(@""), 0, @"空 stderr 不算受限");
    eqInt(DeskDiskCountRestricted(@"du: /x: something else\n"), 0, @"别的错误不该算受限");

    // 卷过滤
    ok(DeskDiskShouldScanVolume(@"/System/Volumes/Data", YES, NO, NO), @"主数据卷要扫");
    ok(DeskDiskShouldScanVolume(@"/Library/Developer/CoreSimulator/Volumes/iOS_22G86", YES, YES, NO),
       @"只读的模拟器卷要扫（那 18.8 GB 是真占地方的）");
    ok(DeskDiskShouldScanVolume(@"/Volumes/外置盘", YES, NO, NO), @"用户挂载的卷要扫");
    ok(!DeskDiskShouldScanVolume(@"/Volumes/某个映像", YES, YES, YES),
       @"可弹出的只读映像不扫（内容在映像文件里已算过）");
    ok(!DeskDiskShouldScanVolume(@"/", YES, YES, NO), @"只读系统卷不扫");
    ok(!DeskDiskShouldScanVolume(@"/System/Volumes/Data/home", YES, NO, NO), @"firmlink 重复项不扫");
    ok(!DeskDiskShouldScanVolume(@"/System/Volumes/Preboot", YES, NO, NO), @"Preboot 不扫");
    ok(!DeskDiskShouldScanVolume(@"/Volumes/网络盘", NO, NO, NO), @"网络卷不扫");

    // 体积格式化
    eqStr(DeskDiskFormatBytes(0), @"0 B", @"0 字节");
    eqStr(DeskDiskFormatBytes(1024), @"1 KB", @"1 KB");
    eqStr(DeskDiskFormatBytes(1024.0 * 1024 * 1024 * 15.5), @"15.5 GB", @"GB 档");
    eqStr(DeskDiskFormatBytes(-1), @"—", @"负数显示破折号");
    eqDouble(DeskDiskGB(1024.0 * 1024 * 1024 * 2.345), 2.35, 0.001, @"GB 换算保留两位");

    // 差集
    DeskDiskItem *a = [[DeskDiskItem alloc] init];
    a.path = @"/a"; a.sizeBytes = 100;
    DeskDiskItem *b = [[DeskDiskItem alloc] init];
    b.path = @"/b"; b.sizeBytes = 200;
    DeskDiskItem *a2 = [[DeskDiskItem alloc] init];
    a2.path = @"/a"; a2.sizeBytes = 180;
    NSArray *deltas = DeskDiskDiffItems(@[a2, b], @[a, b]);
    eqInt((long)deltas.count, 1, @"没变的条目不该进差集");
    eqDouble([deltas[0] deltaBytes], 80, 0.001, @"增量");
    eqStr(((DeskDiskItem *)deltas[0]).path, @"/a", @"差集路径");

    // 快照存读
    DeskDiskSnapshot *snap = [[DeskDiskSnapshot alloc] init];
    snap.scannedAt = 1000;
    snap.restrictedCount = 7;
    snap.complete = YES;
    DeskDiskVolume *v = [[DeskDiskVolume alloc] init];
    v.name = @"Macintosh HD"; v.path = @"/System/Volumes/Data";
    v.totalBytes = 500; v.usedBytes = 200; v.freeBytes = 300; v.purgeableBytes = 20;
    snap.volumes = @[v];
    snap.items = @[a2];
    NSDictionary *dict = DeskDiskSnapshotToDictionary(snap);
    DeskDiskSnapshot *back = DeskDiskSnapshotFromDictionary(dict);
    ok(back != nil, @"快照应能读回来");
    eqInt((long)back.restrictedCount, 7, @"受限数往返");
    eqInt((long)back.volumes.count, 1, @"卷数往返");
    eqInt((long)back.items.count, 1, @"条目数往返");
    eqDouble(back.volumes[0].purgeableBytes, 20, 0.001, @"可回收空间往返");
    ok(DeskDiskSnapshotFromDictionary(@{@"garbage": @1}) == nil, @"坏字典不该还原出快照");
}

#pragma mark - 模型层

static void testAI(void) {
    // 消息构造
    DeskDiskCandidate *c = [DeskDiskCandidate withPath:@"~/Downloads" sizeBytes:17.8 * 1024 * 1024 * 1024 isDir:YES];
    NSArray<NSDictionary *> *msgs = DeskDiskAIMessages(@[c]);
    eqInt((long)msgs.count, 2, @"应有 system + user 两条消息");
    NSString *sys = [msgs[0] objectForKey:@"content"];
    ok([sys containsString:@"不许出现行话"], @"system prompt 必须写死白话规矩");
    ok([sys containsString:@"不许替用户做决定"], @"system prompt 必须写死不替用户决定");
    ok([sys containsString:@"不许承诺"], @"system prompt 必须写死不许承诺");
    ok([[msgs[1] objectForKey:@"content"] containsString:@"~/Downloads"], @"user 消息里应带候选路径");
    ok([[msgs[1] objectForKey:@"content"] rangeOfString:@"\\/"].location == NSNotFound,
       @"候选路径不能被转义成 \\/（模型照抄就���对不上）");

    // 正常返回
    NSString *good = @"{\"items\":[{\"path\":\"~/Downloads\",\"name\":\"下载文件夹\","
                     "\"level\":\"confirm\",\"plain\":\"下载堆在那儿的东西，自己挑挑。\","
                     "\"tech\":\"下载物\"}]}";
    NSString *err = nil;
    NSArray *v = DeskDiskAIParseResponse(good, @[c], &err);
    ok(v.count == 1, @"合法 JSON 应解析出一条");
    if (v.count) {
        DeskDiskVerdict *dv = v[0];
        eqInt(dv.level, DeskDiskLevelConfirm, @"档位");
        eqStr(dv.name, @"下载文件夹", @"中文名");
        eqStr(dv.plain, @"下载堆在那儿的东西，自己挑挑。", @"白话");
        eqStr(dv.source, @"模型", @"来源标记");
    }
    ok(err == nil, @"合法 JSON 不该带错误");

    // 路径不在候选集 → 整批作废
    NSString *alien = @"{\"items\":[{\"path\":\"/etc/passwd\",\"level\":\"clean\","
                       "\"plain\":\"随便说说\",\"tech\":\"x\"}]}";
    err = nil;
    ok(DeskDiskAIParseResponse(alien, @[c], &err) == nil, @"模型编的路径必须整批作废");
    ok(err.length > 0, @"作废要带原因");

    // 档位不认识 → 作废
    NSString *badLevel = @"{\"items\":[{\"path\":\"~/Downloads\",\"level\":\"随便\","
                         "\"plain\":\"说说\",\"tech\":\"x\"}]}";
    err = nil;
    ok(DeskDiskAIParseResponse(badLevel, @[c], &err) == nil, @"不认识的档位必须作废");

    // 白话缺失 → 作废（不许拿半截话糊弄）
    NSString *noPlain = @"{\"items\":[{\"path\":\"~/Downloads\",\"level\":\"confirm\","
                        "\"tech\":\"下载物\"}]}";
    err = nil;
    ok(DeskDiskAIParseResponse(noPlain, @[c], &err) == nil, @"缺白话必须作废");

    // JSON 畸形 → 作废
    err = nil;
    ok(DeskDiskAIParseResponse(@"完全不是 JSON", @[c], &err) == nil, @"畸形返回必须作废");
    ok(err.length > 0, @"畸形返回要带原因");

    // 裹了代码围栏也能取到
    NSString *fenced = [NSString stringWithFormat:@"```json\n%@\n```", good];
    err = nil;
    ok(DeskDiskAIParseResponse(fenced, @[c], &err).count == 1, @"带围栏的 JSON 也该认");

    // 绝对路径写法也要认（模型可能把 ~ 展开）
    NSString *abs = [NSString stringWithFormat:@"{\"items\":[{\"path\":\"%@\",\"level\":\"confirm\","
                        @"\"plain\":\"说说\",\"tech\":\"x\"}]}",
                        [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"]];
    err = nil;
    ok(DeskDiskAIParseResponse(abs, @[c], &err).count == 1, @"绝对路径写法该认成同一个");

    // 15 条一批：30 条一批的白话输出会把 max_tokens 顶穿 → JSON 截断 → 整批判废
    eqInt((long)DeskDiskAIBatchSize(), 15, @"每批 15 条");
}

#pragma mark - 父子去重

static DeskDiskVerdict *V(NSString *path, double gb) {
    return [[DeskDiskVerdict alloc] initWithPath:path name:path.lastPathComponent
                                           level:DeskDiskLevelConfirm plain:@"x" tech:@"y"
                                          source:@"规则" sizeBytes:gb * 1073741824.0];
}

static void testCollapseNested(void) {
    // 子条目几乎占满父条目（≥90%）：换成更具体的子条目
    NSArray *r1 = DeskDiskCollapseNested(@[V(@"/Users", 95.5), V(@"/Users/hujie", 95.3)]);
    eqInt((long)r1.count, 1, @"父+几乎同样大的子 只留一条");
    eqStr(((DeskDiskVerdict *)r1[0]).path, @"/Users/hujie", @"留更具体的子条目");

    // 子条目远小于父条目：不是重复，两条都留（父里还有别的东西）
    NSArray *r2 = DeskDiskCollapseNested(@[V(@"/Users", 95.5), V(@"/Users/hujie/Downloads", 10.0)]);
    eqInt((long)r2.count, 2, @"父+远小的子 不是重复，都留");

    // 目录边界：/a/b 不是 /a/bc 的父级
    NSArray *r3 = DeskDiskCollapseNested(@[V(@"/a/b", 10.0), V(@"/a/bc", 9.0)]);
    eqInt((long)r3.count, 2, @"/a/b 与 /a/bc 不是父子，都留");

    // 无关的同级条目不动
    NSArray *r4 = DeskDiskCollapseNested(@[V(@"/Applications", 23.0), V(@"/System", 20.0), V(@"~/Downloads", 17.0)]);
    eqInt((long)r4.count, 3, @"同级条目都留");

    // 三层嵌套只留最具体的一条
    NSArray *r5 = DeskDiskCollapseNested(@[V(@"/Users", 95.5), V(@"/Users/hujie", 95.3), V(@"/Users/hujie/Library", 40.0)]);
    eqInt((long)r5.count, 2, @"三层：95.5/95.3 合一，40 那条另算");
    eqStr(((DeskDiskVerdict *)r5[0]).path, @"/Users/hujie", @"三层：留下更具体的 95.3");
    eqStr(((DeskDiskVerdict *)r5[1]).path, @"/Users/hujie/Library", @"三层：40 那条保留");
}

#pragma mark - 有效条目集（父子不重复计）

static void testEffectiveItems(void) {
    // 父 Users 101 GB + 子 Users/hujie 95.3 GB：子顶替父，总量只算一次
    DeskDiskVerdict *parent = V(@"/Users", 101);
    DeskDiskVerdict *child  = V(@"/Users/hujie", 95.3);
    DeskDiskVerdict *other  = V(@"/Applications", 24.7);
    NSArray *eff = DeskDiskEffectiveItems(@[parent, child, other]);
    eqInt((long)eff.count, 2, @"父被子顶替后剩两条");
    double sumGB = 0;
    for (DeskDiskVerdict *v in eff) sumGB += v.sizeBytes / 1073741824.0;
    eqDouble(sumGB, 95.3 + 24.7, 0.01, @"总量不能把父子算两遍");
    // 三层：只留最深的
    DeskDiskVerdict *g = V(@"/Users/hujie/Library", 40);
    NSArray *eff3 = DeskDiskEffectiveItems(@[parent, child, g, other]);
    eqInt((long)eff3.count, 2, @"三层只留最深的与无关项");
    // 没有父子关系时全留
    NSArray *eff4 = DeskDiskEffectiveItems(@[V(@"/a", 1), V(@"/b", 2)]);
    eqInt((long)eff4.count, 2, @"无父子关系时全留");
    // 目录边界：/a/b 与 /a/bc 不算父子
    NSArray *eff5 = DeskDiskEffectiveItems(@[V(@"/a/b", 1), V(@"/a/bc", 2)]);
    eqInt((long)eff5.count, 2, @"/a/b 与 /a/bc 不是父子");
}

#pragma mark - 详情弹层

static id NewDiskPopup(void) {
    Class cls = NSClassFromString(@"DeskDiskPopupView");
    return cls ? [[cls alloc] initWithFrame:NSMakeRect(0, 0, 430, 704)] : nil;
}

static BOOL PopupResponds(id v, SEL sel) {
    return v && [v respondsToSelector:sel];
}

static NSSize PopupSize(id v) {
    return ((NSSize (*)(id, SEL))objc_msgSend)(v, @selector(sizeForContent));
}

static NSRect PopupItemRect(id v, NSInteger index) {
    return ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(itemRectAtIndex:), index);
}

static NSInteger PopupExpandedIndex(id v) {
    return ((NSInteger (*)(id, SEL))objc_msgSend)(v, @selector(expandedIndex));
}

static void PopupToggleItem(id v, NSInteger index) {
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(toggleItemAtIndex:), index);
}

static void PopupSetScroll(id v, CGFloat offset) {
    ((void (*)(id, SEL, CGFloat))objc_msgSend)(v, @selector(setScrollOffset:), offset);
}

static CGFloat PopupScroll(id v) {
    return ((CGFloat (*)(id, SEL))objc_msgSend)(v, @selector(scrollOffset));
}

static CGFloat PopupMaxScroll(id v) {
    return ((CGFloat (*)(id, SEL))objc_msgSend)(v, @selector(maxScrollOffset));
}

static NSArray<NSString *> *PopupTitles(id v) {
    return ((NSArray<NSString *> *(*)(id, SEL))objc_msgSend)(v, @selector(rowTitlesForVerify));
}

static NSRect PopupRectFor(NSRect card, NSSize panel, NSRect visible, NSArray<NSValue *> *obstacles) {
    Class cls = NSClassFromString(@"DeskDiskPopupView");
    if (!cls || ![cls respondsToSelector:@selector(popupRectForCard:panel:visible:obstacles:)]) return NSZeroRect;
    return ((NSRect (*)(id, SEL, NSRect, NSSize, NSRect, NSArray<NSValue *> *))objc_msgSend)
        (cls, @selector(popupRectForCard:panel:visible:obstacles:), card, panel, visible, obstacles);
}

static void testPopupDesign(void) {
    id v = NewDiskPopup();
    ok(v != nil, @"详情弹层类应存在");
    if (!v) return;

    NSSize size = PopupSize(v);
    eqDouble(size.width, 430, 0.5, @"弹层默认宽度");
    eqDouble(size.height, 704, 0.5, @"弹层默认高度");
    Class popupClass = NSClassFromString(@"DeskDiskPopupView");
    if (popupClass && [popupClass respondsToSelector:@selector(textAttributesForFont:color:)]) {
        NSFont *font = [NSFont systemFontOfSize:9 weight:NSFontWeightRegular];
        NSDictionary *attrs = ((NSDictionary *(*)(id, SEL, NSFont *, NSColor *))objc_msgSend)
            (popupClass, @selector(textAttributesForFont:color:), font, [NSColor whiteColor]);
        ok(attrs[NSShadowAttributeName] == nil, @"弹层小字不能带模糊投影，实色底上应保持锐利");
    } else {
        ok(NO, @"弹层文字属性应可验证");
    }
    if (popupClass && [popupClass respondsToSelector:@selector(sizeForVisibleFrame:)]) {
        NSSize narrow = ((NSSize (*)(id, SEL, NSRect))objc_msgSend)
            (popupClass, @selector(sizeForVisibleFrame:), NSMakeRect(0, 0, 300, 600));
        ok(narrow.width <= 300 && narrow.height <= 600, @"极窄屏弹层尺寸不能超过可视区");
    }
    ok([v isOpaque], @"弹层内容区应不透明，背后的组件文字不能透上来");

    DeskDiskViewModel *m = [[DeskDiskViewModel alloc] init];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSInteger i = 0; i < 7; i++) {
        DeskDiskVerdict *row = V([NSString stringWithFormat:@"/item/%ld", (long)i], 10.0 - i);
        rows[i] = row;
    }
    m.verdicts = rows;
    [v performSelector:@selector(setModel:) withObject:m];
    eqInt((long)PopupTitles(v).count, 7, @"弹层应显示全量条目，不再只取前 6 条");

    ok(PopupResponds(v, @selector(itemRectAtIndex:)), @"条目几何应可验证");
    ok(PopupResponds(v, @selector(toggleItemAtIndex:)), @"条目展开应可验证");
    if (PopupResponds(v, @selector(itemRectAtIndex:)) && PopupResponds(v, @selector(toggleItemAtIndex:))) {
        NSRect r0 = PopupItemRect(v, 0), r1 = PopupItemRect(v, 1);
        ok(!NSIntersectsRect(r0, r1), @"相邻条目卡片不能重叠");
        PopupToggleItem(v, 0);
        eqInt(PopupExpandedIndex(v), 0, @"点击第一条应展开第一条");
        NSRect e0 = PopupItemRect(v, 0), e1 = PopupItemRect(v, 1);
        ok(NSHeight(e0) > NSHeight(r0), @"展开后条目应增高");
        ok(NSMinY(e1) > NSMinY(r1), @"展开应把后续条目向下推，不能覆盖");
        ok(!NSIntersectsRect(e0, e1), @"展开后仍不能覆盖下一条");
        PopupToggleItem(v, 0);
        eqInt(PopupExpandedIndex(v), -1, @"再次点击应收起");
    }

    ok(PopupResponds(v, @selector(setScrollOffset:)) && PopupResponds(v, @selector(maxScrollOffset)),
       @"滚动夹取应可验证");
    if (PopupResponds(v, @selector(setScrollOffset:)) && PopupResponds(v, @selector(maxScrollOffset))) {
        PopupSetScroll(v, 99999);
        eqDouble(PopupScroll(v), PopupMaxScroll(v), 0.01, @"向下滚动应夹到内容底部");
        PopupSetScroll(v, -99999);
        eqDouble(PopupScroll(v), 0, 0.01, @"向上滚动应夹到顶部");
    }

    ok(PopupResponds(v, @selector(closeButtonRect)), @"关闭按钮命中区应可验证");
    ok(PopupResponds(v, @selector(tabRectAtIndex:)), @"页签命中区应可验证");
    ok(PopupResponds(v, @selector(modeButtonRectAtIndex:)), @"模式命中区应可验证");
    ok(PopupResponds(v, @selector(tagRectForItemAtIndex:)) &&
       PopupResponds(v, @selector(tagTextRectForItemAtIndex:)), @"标签文字垂直居中应可验证");
    ok(PopupResponds(v, @selector(modeTextRectAtIndex:)), @"模式文字垂直居中应可验证");
    if (PopupResponds(v, @selector(closeButtonRect)) && PopupResponds(v, @selector(tabRectAtIndex:)) &&
        PopupResponds(v, @selector(modeButtonRectAtIndex:))) {
        NSRect close = ((NSRect (*)(id, SEL))objc_msgSend)(v, @selector(closeButtonRect));
        NSRect tab0 = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(tabRectAtIndex:), 0);
        NSRect tab1 = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(tabRectAtIndex:), 1);
        NSRect mode0 = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(modeButtonRectAtIndex:), 0);
        ok(NSWidth(close) >= 28 && NSHeight(close) >= 28, @"关闭按钮触达尺寸不能过小");
        ok(!NSIntersectsRect(tab0, tab1), @"两个页签不能重叠");
        ok(!NSIntersectsRect(mode0, tab0), @"模式按钮不能压住页签");
    }
    if (PopupResponds(v, @selector(tagRectForItemAtIndex:)) &&
        PopupResponds(v, @selector(tagTextRectForItemAtIndex:))) {
        NSRect tag = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(tagRectForItemAtIndex:), 0);
        NSRect text = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(tagTextRectForItemAtIndex:), 0);
        eqDouble(NSMidY(text), NSMidY(tag), 0.5, @"档位标签文字必须在胶囊内垂直居中");
    }
    if (PopupResponds(v, @selector(modeButtonRectAtIndex:)) && PopupResponds(v, @selector(modeTextRectAtIndex:))) {
        NSRect mode = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(modeButtonRectAtIndex:), 0);
        NSRect text = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(modeTextRectAtIndex:), 0);
        eqDouble(NSMidY(text), NSMidY(mode), 0.5, @"模式按钮文字必须在按钮内垂直居中");
    }
    ok(PopupResponds(v, @selector(finderTextRectForItemAtIndex:)) &&
       PopupResponds(v, @selector(copyTextRectForItemAtIndex:)), @"操作按钮文字垂直居中应可验证");
    if (PopupResponds(v, @selector(finderButtonRectForItemAtIndex:)) &&
        PopupResponds(v, @selector(finderTextRectForItemAtIndex:))) {
        NSRect button = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(finderButtonRectForItemAtIndex:), 0);
        NSRect text = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(finderTextRectForItemAtIndex:), 0);
        eqDouble(NSMidY(text), NSMidY(button), 0.5, @"Finder 按钮文字必须在按钮内垂直居中");
    }
    if (PopupResponds(v, @selector(copyButtonRectForItemAtIndex:)) &&
        PopupResponds(v, @selector(copyTextRectForItemAtIndex:))) {
        NSRect button = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(copyButtonRectForItemAtIndex:), 0);
        NSRect text = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(v, @selector(copyTextRectForItemAtIndex:), 0);
        eqDouble(NSMidY(text), NSMidY(button), 0.5, @"复制路径按钮文字必须在按钮内垂直居中");
    }
}

#pragma mark - 弹层摆位（避开其他组件）

static void testPopupRect(void) {
    NSRect visible = NSMakeRect(0, 0, 1512, 890);
    NSSize panel = NSMakeSize(430, 704);
    NSRect card = NSMakeRect(600, 350, 272, 188);
    NSRect rightCandidate = NSMakeRect(886, 350, 430, 188);
    NSArray<NSValue *> *obstacles = @[[NSValue valueWithRect:rightCandidate]];
    NSRect r = PopupRectFor(card, panel, visible, obstacles);
    ok(!NSEqualRects(r, NSZeroRect), @"弹层摆位函数应存在");
    if (NSEqualRects(r, NSZeroRect)) return;
    ok(!NSIntersectsRect(r, card), @"弹层不能压住自己的磁盘卡");
    ok(!NSIntersectsRect(r, rightCandidate), @"右侧候选被占时应避开其他组件");
    ok(NSMinX(r) < NSMinX(card), @"右侧被占时应改放左侧");
    ok(NSMinX(r) >= NSMinX(visible) && NSMaxX(r) <= NSMaxX(visible)
       && NSMinY(r) >= NSMinY(visible) && NSMaxY(r) <= NSMaxY(visible),
       @"弹层必须留在屏幕可视区内");

    NSRect narrow = NSMakeRect(0, 0, 500, 700);
    NSRect nr = PopupRectFor(NSMakeRect(20, 250, 272, 188), NSMakeSize(430, 650), narrow, @[]);
    ok(NSMinX(nr) >= 0 && NSMaxX(nr) <= 500 && NSMinY(nr) >= 0 && NSMaxY(nr) <= 700,
       @"窄屏里弹层也不能越界");

    NSRect crowded = PopupRectFor(card, panel, visible,
        @[[NSValue valueWithRect:NSMakeRect(0, 0, 1512, 890)]]);
    ok(NSMinX(crowded) >= 0 && NSMaxX(crowded) <= 1512
       && NSMinY(crowded) >= 0 && NSMaxY(crowded) <= 890,
       @"没有空位时仍应夹在屏内，不能跑出桌面");
}

static void DiskClick(NSView *view, NSWindow *window, NSPoint point) {
    NSPoint windowPoint = [view convertPoint:point toView:nil];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                       location:windowPoint modifierFlags:0 timestamp:now
                                    windowNumber:window.windowNumber context:nil
                                      eventNumber:1 clickCount:1 pressure:1.0];
    NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                     location:windowPoint modifierFlags:0 timestamp:now
                                  windowNumber:window.windowNumber context:nil
                                    eventNumber:2 clickCount:1 pressure:1.0];
    [view mouseDown:down];
    [view mouseUp:up];
}

static void testCardActivation(void) {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 272, 164)
                                                  styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered defer:NO];
    DeskDiskView *card = [[DeskDiskView alloc] initWithFrame:NSMakeRect(0, 0, 272, 164)];
    window.contentView = card;
    __block BOOL activated = NO;
    card.onActivate = ^{ activated = YES; };
    DiskClick(card, window, NSMakePoint(40, 40));
    ok(activated, @"单击磁盘卡且未拖动时应打开详情弹层");
}

static void testPopupClicks(void) {
    Class cls = NSClassFromString(@"DeskDiskPopupView");
    if (!cls) return;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 430, 704)
                                                  styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered defer:NO];
    id popup = [[cls alloc] initWithFrame:NSMakeRect(0, 0, 430, 704)];
    window.contentView = popup;
    DeskDiskViewModel *model = [[DeskDiskViewModel alloc] init];
    model.verdicts = @[V(@"/Applications", 23)];
    [popup performSelector:@selector(setModel:) withObject:model];
    __block BOOL closed = NO, tabChanged = NO, modeChanged = NO, finder = NO, copied = NO;
    [popup setValue:[^{ closed = YES; } copy] forKey:@"onClose"];
    [popup setValue:[^(NSInteger tab) { (void)tab; tabChanged = YES; } copy] forKey:@"onTabChanged"];
    [popup setValue:[^(BOOL plain) { (void)plain; modeChanged = YES; } copy] forKey:@"onModeChanged"];
    [popup setValue:[^(NSString *path) { (void)path; finder = YES; } copy] forKey:@"onShowInFinder"];
    [popup setValue:[^(NSString *path) { (void)path; copied = YES; } copy] forKey:@"onCopyPath"];

    NSRect close = ((NSRect (*)(id, SEL))objc_msgSend)(popup, @selector(closeButtonRect));
    NSRect tab1 = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(popup, @selector(tabRectAtIndex:), 1);
    NSRect mode1 = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(popup, @selector(modeButtonRectAtIndex:), 1);
    NSRect item0 = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(popup, @selector(itemRectAtIndex:), 0);
    DiskClick(popup, window, NSMakePoint(NSMidX(mode1), NSMidY(mode1)));
    DiskClick(popup, window, NSMakePoint(NSMidX(item0), NSMidY(item0)));
    ok(modeChanged, @"点击模式按钮应回调模式变化");
    eqInt(((NSInteger (*)(id, SEL))objc_msgSend)(popup, @selector(expandedIndex)), 0,
          @"点击条目应展开该条目");
    NSRect finderRect = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(popup, @selector(finderButtonRectForItemAtIndex:), 0);
    NSRect copyRect = ((NSRect (*)(id, SEL, NSInteger))objc_msgSend)(popup, @selector(copyButtonRectForItemAtIndex:), 0);
    DiskClick(popup, window, NSMakePoint(NSMidX(finderRect), NSMidY(finderRect)));
    DiskClick(popup, window, NSMakePoint(NSMidX(copyRect), NSMidY(copyRect)));
    ok(finder, @"展开条目后点击 Finder 按钮应回调路径");
    ok(copied, @"展开条目后点击复制按钮应回调路径");
    DiskClick(popup, window, NSMakePoint(NSMidX(tab1), NSMidY(tab1)));
    ok(tabChanged, @"点击页签应回调页签变化");
    DiskClick(popup, window, NSMakePoint(NSMidX(close), NSMidY(close)));
    ok(closed, @"点击关闭按钮应回调关闭");
}

int main(int argc, const char *argv[]) {
    (void)argc; (void)argv;
    testRules();
    testScan();
    testAI();
    testCollapseNested();
    testEffectiveItems();
    testPopupDesign();
    testPopupRect();
    testCardActivation();
    testPopupClicks();
    fprintf(stderr, "\n磁盘断言：%d 通过，%d 失败\n", gPass, gFail);
    return gFail ? 1 : 0;
}
