// ETBirthExport.m
// 注入中华万年历主程序，做四件事：
//   1) 从 App 数据库读出所有生日，写进 App Group（组件自动读到）
//   2) 从 App 自己的节假日接口拉年度放假安排（休/班），写进 App Group
//   3) 把用户在「文件」App 里放进 Documents 的 manual_birthdays.txt 搬到 App Group
//   4) 把执行日志写进 Documents，方便排查
//
// 数据来源： Documents/mydb  →  ecalendarBaseTable
//   筛选： lineType = 2 （生日/纪念日） 且 cycle = 1 （每年重复）
//   字段： title 名字 / isNormal 0=农历 1=阳历 / smonth+sdate 公历 / nmonth+ndate 农历
//
// 节假日来源： https://v2-static.etouch.cn/apis/holiday-in-law.json 的 holidays.cn
//   0 = 放假(休)  1 = 调休上班(班)；缓存 3 天，且必须覆盖今年+明年才复用
//
// 输出：
//   group.tang0508qq/zwnl_birthdays.txt     自动导出
//   group.tang0508qq/zwnl_holidays.txt      官方放假安排（可与 手动节假日.txt 合并）
//   group.tang0508qq/manual_birthdays.txt   从 Documents 搬过来的（你不放就没有这个文件）
//   Documents/注入模块日志.txt              执行日志

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <sqlite3.h>
#import <dlfcn.h>

static NSString *const kAutoName = @"自动生日.txt";
static NSString *const kLogName = @"注入模块日志.txt";
static NSString *const kDBName = @"mydb";

/// 需要在 Documents ↔ App Group 之间同步的手动文件（中文名优先，英文名兼容旧版）
/// 注意：节假日不走这里了，改由 ETHoliday 自己合并（见下面的「节假日」段）
static NSArray<NSString *> *ETManualFiles(void) {
    return @[@"手动生日.txt", @"manual_birthdays.txt"];
}

static NSString *const kHolidayOut = @"zwnl_holidays.txt";
static NSString *const kHolidayCache = @"holiday-in-law-cache.json";
static NSString *const kHolidayManual = @"手动节假日.txt";

#pragma mark - 通知组件刷新

/// ReloadBridge.swift 里导出的 C 函数；取不到就安静跳过
static void ETTriggerReload(void) {
    static void (*fn)(void) = NULL;
    static BOOL looked = NO;
    if (!looked) {
        looked = YES;
        fn = (void (*)(void))dlsym(RTLD_DEFAULT, "ETReloadWidgets");
    }
    if (fn) {
        fn();
        NSLog(@"[ETBirthExport] 已通知组件刷新");
    } else {
        NSLog(@"[ETBirthExport] 找不到 ETReloadWidgets，跳过刷新");
    }
}

#pragma mark - 路径

static NSString *ETDocumentsPath(void) {
    NSArray *d = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return d.count ? d[0] : NSTemporaryDirectory();
}

static NSURL *ETGroupContainer(void) {
    static NSArray<NSString *> *groups = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        groups = @[@"group.tang0508qq", @"group.tang0508qqzz", @"group.tang0508qq0"];
    });
    for (NSString *g in groups) {
        NSURL *u = [[NSFileManager defaultManager]
                    containerURLForSecurityApplicationGroupIdentifier:g];
        if (u) return u;
    }
    return nil;
}

#pragma mark - 日志

static void ETLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);

    NSLog(@"[ETBirthExport] %@", msg);

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [df stringFromDate:[NSDate date]], msg];

    NSString *path = [ETDocumentsPath() stringByAppendingPathComponent:kLogName];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) {
        [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:path];
    }
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
}

#pragma mark - 数据库

static NSArray<NSString *> *ETReadBirthdays(void) {
    NSString *dbPath = [ETDocumentsPath() stringByAppendingPathComponent:kDBName];
    if (![[NSFileManager defaultManager] fileExistsAtPath:dbPath]) {
        ETLog(@"找不到数据库 %@", dbPath);
        return nil;
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2([dbPath fileSystemRepresentation], &db,
                             SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL);
    if (rc != SQLITE_OK || !db) {
        ETLog(@"打开数据库失败 rc=%d", rc);
        if (db) sqlite3_close(db);
        return nil;
    }

    const char *sql =
        "SELECT title, isNormal, smonth, sdate, nmonth, ndate "
        "FROM ecalendarBaseTable "
        "WHERE lineType = 2 AND cycle = 1 "
        "ORDER BY isNormal DESC, smonth, sdate";

    sqlite3_stmt *st = NULL;
    rc = sqlite3_prepare_v2(db, sql, -1, &st, NULL);
    if (rc != SQLITE_OK) {
        ETLog(@"SQL 失败: %s", sqlite3_errmsg(db));
        sqlite3_close(db);
        return nil;
    }

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    while (sqlite3_step(st) == SQLITE_ROW) {
        const unsigned char *t = sqlite3_column_text(st, 0);
        NSString *title = t ? [NSString stringWithUTF8String:(const char *)t] : @"";
        if (title.length == 0) continue;

        int isNormal = sqlite3_column_int(st, 1);
        int sm = sqlite3_column_int(st, 2);
        int sd = sqlite3_column_int(st, 3);
        int nm = sqlite3_column_int(st, 4);
        int nd = sqlite3_column_int(st, 5);

        int month, day;
        BOOL lunar;
        if (isNormal) {
            lunar = NO;
            month = sm; day = sd;
        } else {
            lunar = YES;
            month = nm > 0 ? nm : sm;
            day = nd > 0 ? nd : sd;
        }
        if (month < 1 || month > 12 || day < 1 || day > 31) continue;

        NSString *tag = lunar ? @"农历" : @"阳历";
        NSString *line = [NSString stringWithFormat:@"%@ %02d-%02d %@", tag, month, day, title];
        if ([seen containsObject:line]) continue;
        [seen addObject:line];
        [lines addObject:line];
    }

    sqlite3_finalize(st);
    sqlite3_close(db);
    return lines;
}

#pragma mark - 节假日（跟着 App 自己的数据源走）

// 数据源就是中华万年历自己用的年度放假安排 JSON：
//   {"holidays":{"cn":[{"date":20270131,"status":1}, ...]}}   0=休  1=班
// 每年国务院通知一出，厂商更新这份 JSON，我们这边跟着自动更新，不用再改代码。

static NSArray<NSString *> *ETHolidayURLs(void) {
    return @[@"https://v2-static.etouch.cn/apis/holiday-in-law.json",
             @"https://file.bjzhaxikj.net/common/file/holiday-in-law-20260415.json"];
}

static NSData *ETSyncGET(NSString *urlStr, NSTimeInterval timeout) {
    NSURL *u = [NSURL URLWithString:urlStr];
    if (!u) return nil;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u
                                                      cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                  timeoutInterval:timeout];
    [req setValue:@"ECalendar/10.0.10 (iPhone; iOS)" forHTTPHeaderField:@"User-Agent"];

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.timeoutIntervalForRequest = timeout;
    cfg.timeoutIntervalForResource = timeout;
    cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;

    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];
    __block NSData *result = nil;
    __block NSString *errText = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);

    NSURLSessionDataTask *task =
        [session dataTaskWithRequest:req
                   completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            result = d;
            if (e) errText = e.localizedDescription;
            dispatch_semaphore_signal(sem);
        }];
    [task resume];

    long wait = (long)((timeout + 2.0) * NSEC_PER_SEC);
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, wait)) != 0) {
        [task cancel];
        errText = @"超时";
    }
    [session finishTasksAndInvalidate];

    if (errText) NSLog(@"[ETBirthExport] 抓取失败 %@: %@", urlStr, errText);
    return result;
}

/// 把官方 JSON 解析成 {"yyyy-MM-dd": "休"/"班"}
static NSDictionary<NSString *, NSString *> *ETParseHolidayJSON(NSData *data) {
    if (data.length == 0) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;

    id holidays = [(NSDictionary *)obj objectForKey:@"holidays"];
    if (![holidays isKindOfClass:[NSDictionary class]]) return nil;
    id cn = [(NSDictionary *)holidays objectForKey:@"cn"];
    if (![cn isKindOfClass:[NSArray class]]) return nil;

    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    for (id item in (NSArray *)cn) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSInteger date = [[(NSDictionary *)item objectForKey:@"date"] integerValue];
        NSInteger status = [[(NSDictionary *)item objectForKey:@"status"] integerValue];
        if (date < 19900101 || date > 29991231) continue;
        NSString *key = [NSString stringWithFormat:@"%04ld-%02ld-%02ld",
                         (long)(date / 10000), (long)((date / 100) % 100), (long)(date % 100)];
        out[key] = (status == 1) ? @"班" : @"休";
    }
    return out.count ? out : nil;
}

/// 解析手写的 手动节假日.txt（与组件同口径：按空白/逗号切开，第 1 列日期、第 2 列休或班）
static NSDictionary<NSString *, NSString *> *ETParseManualHolidays(NSString *path) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (d.length == 0) return nil;

    NSString *text = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (!text) {
        // 国标 GB18030，兜住 Windows 记事本存的默认编码
        NSStringEncoding gb = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
        text = [[NSString alloc] initWithData:d encoding:gb];
    }
    if (!text.length) return nil;

    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@" ,\t，、|"];
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (line.length == 0 || [line hasPrefix:@"#"]) continue;

        NSArray *parts = [[line componentsSeparatedByCharactersInSet:seps]
                          filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
        if (parts.count < 2) continue;

        NSString *key = [parts[0] stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        if (key.length < 8) continue;
        out[key] = [parts[1] containsString:@"班"] ? @"班" : @"休";
    }
    return out.count ? out : nil;
}

static BOOL ETHolidayCacheFresh(NSString *cachePath, NSDictionary *cached) {
    if (!cached.count) return NO;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:cachePath error:nil];
    NSDate *mtime = attr[NSFileModificationDate];
    if (!mtime) return NO;
    if ([[NSDate date] timeIntervalSinceDate:mtime] > 3 * 24 * 3600) return NO;

    // 缓存里必须有今年和明年的数据，否则强制拉一次（新年度通知发布后就靠这条自动补上）
    NSDateComponents *c = [[NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian]
                           components:NSCalendarUnitYear fromDate:[NSDate date]];
    for (NSInteger y = c.year; y <= c.year + 1; y++) {
        NSString *prefix = [NSString stringWithFormat:@"%04ld-", (long)y];
        BOOL hit = NO;
        for (NSString *k in cached.allKeys) {
            if ([k hasPrefix:prefix]) { hit = YES; break; }
        }
        if (!hit) return NO;
    }
    return YES;
}

static void ETExportHolidays(BOOL verbose) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = ETDocumentsPath();
    NSURL *group = ETGroupContainer();
    NSString *cachePath = [docs stringByAppendingPathComponent:kHolidayCache];

    // ---- 1. 拿数据：先看缓存，不够新就拉接口 ----
    NSDictionary *official = nil;
    NSData *cacheData = [NSData dataWithContentsOfFile:cachePath];
    NSDictionary *cached = ETParseHolidayJSON(cacheData);
    if (ETHolidayCacheFresh(cachePath, cached)) {
        official = cached;
        if (verbose) ETLog(@"节假日用缓存: %lu 天", (unsigned long)cached.count);
    } else {
        for (NSString *url in ETHolidayURLs()) {
            NSData *d = ETSyncGET(url, 8.0);
            NSDictionary *parsed = ETParseHolidayJSON(d);
            if (parsed.count) {
                [d writeToFile:cachePath atomically:YES];
                official = parsed;
                ETLog(@"节假日已更新: %lu 天（来源 %@）", (unsigned long)parsed.count, url);
                break;
            }
        }
        if (!official.count && cached.count) {
            official = cached;
            ETLog(@"节假日抓取失败，退回旧缓存 %lu 天", (unsigned long)cached.count);
        }
    }
    if (!official.count) {
        ETLog(@"节假日拿不到数据，交给组件内置表兜底");
        return;
    }

    // ---- 2. 合并：手写的覆盖官方的 ----
    NSMutableDictionary *merged = [official mutableCopy];
    NSInteger manualCount = 0;
    NSDictionary *manual = ETParseManualHolidays([docs stringByAppendingPathComponent:kHolidayManual]);
    for (NSString *k in manual) {
        if (![merged[k] isEqualToString:manual[k]]) manualCount++;
        merged[k] = manual[k];
    }
    if (manual.count) ETLog(@"手动节假日覆盖 %ld 条", (long)manualCount);

    // ---- 3. 写文件 ----
    NSArray *sorted = [[merged allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd HH:mm";
    NSMutableString *text = [NSMutableString string];
    [text appendFormat:@"# 由 ETBirthExport 自动生成  %@\n", [df stringFromDate:[NSDate date]]];
    [text appendString:@"# 来源：中华万年历官方放假安排接口 holidays.cn（0=休 1=班）\n"];
    [text appendString:@"# 想覆盖某一天，在 Documents 里放「手动节假日.txt」，这里每次启动会重新合并\n"];
    [text appendFormat:@"# 共 %lu 天\n\n", (unsigned long)sorted.count];
    for (NSString *k in sorted) {
        [text appendFormat:@"%@ %@\n", k, merged[k]];
    }
    NSData *out = [text dataUsingEncoding:NSUTF8StringEncoding];

    if (group) {
        NSURL *dst = [group URLByAppendingPathComponent:kHolidayOut];
        NSError *err = nil;
        if ([out writeToURL:dst options:NSDataWritingAtomic error:&err]) {
            ETLog(@"节假日导出 OK: %lu 天 -> %@", (unsigned long)sorted.count, dst.path);
        } else {
            ETLog(@"节假日写 App Group 失败: %@", err.localizedDescription);
        }
        // 清掉旧版手工文件在群组里的副本，避免和自动生成的这份打两份数据
        for (NSString *fn in @[kHolidayManual, @"手动节假日.txt"]) {
            NSURL *old = [group URLByAppendingPathComponent:fn];
            if ([fm fileExistsAtPath:old.path]) {
                [fm removeItemAtURL:old error:nil];
                ETLog(@"已移除群组里的旧副本 %@", fn);
            }
        }
    } else {
        ETLog(@"没有 App Group，节假日写不进去");
    }
}

#pragma mark - 导出

static void ETExport(BOOL verbose) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = ETDocumentsPath();
    NSURL *group = ETGroupContainer();

    if (verbose) {
        ETLog(@"---- 开始导出 ----");
        ETLog(@"Documents: %@", docs);
        ETLog(@"App Group: %@", group ? group.path : @"(无，权限没给到)");
    }

    // ---- 1. 自动导出 ----
    NSArray<NSString *> *lines = ETReadBirthdays();
    if (lines) {
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"yyyy-MM-dd HH:mm";
        NSMutableString *text = [NSMutableString string];
        [text appendFormat:@"# 由 ETBirthExport 自动生成  %@\n", [df stringFromDate:[NSDate date]]];
        [text appendString:@"# 格式： 阳历 MM-dd 名字 / 农历 MM-dd 名字\n"];
        [text appendString:@"# 手动的请放 manual_birthdays.txt，别改这个文件\n\n"];
        for (NSString *l in lines) {
            [text appendString:l];
            [text appendString:@"\n"];
        }
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];

        if (group) {
            NSURL *dst = [group URLByAppendingPathComponent:kAutoName];
            NSError *err = nil;
            if ([data writeToURL:dst options:NSDataWritingAtomic error:&err]) {
                ETLog(@"自动导出 OK: %lu 条 -> %@", (unsigned long)lines.count, dst.path);
            } else {
                ETLog(@"自动导出写 App Group 失败: %@", err.localizedDescription);
            }
        }
        // 备份到 Documents
        [data writeToFile:[docs stringByAppendingPathComponent:kAutoName] atomically:YES];

        // 清掉旧版英文名残留，避免组件读到两份不一致的数据
        if (group) {
            NSURL *legacy = [group URLByAppendingPathComponent:@"zwnl_birthdays.txt"];
            if ([fm fileExistsAtPath:legacy.path]) {
                [fm removeItemAtURL:legacy error:nil];
                ETLog(@"已清除旧版 zwnl_birthdays.txt");
            }
        }
        NSString *legacyDoc = [docs stringByAppendingPathComponent:@"zwnl_birthdays.txt"];
        if ([fm fileExistsAtPath:legacyDoc]) {
            [fm removeItemAtPath:legacyDoc error:nil];
        }
    }

    // ---- 2. 节假日：拉官方安排，合并手写，写进 App Group ----
    ETExportHolidays(verbose);

    // ---- 3. 把手动维护的生日文件从 Documents 搬到 App Group ----
    // 你在「文件」App 里新建/编辑这些文件，切回 App 就自动搬过去
    for (NSString *fn in ETManualFiles()) {
        NSString *src = [docs stringByAppendingPathComponent:fn];

        if (![fm fileExistsAtPath:src]) {
            // Documents 里没有：把 App Group 里旧的副本删掉，免得你删了文件组件还在用
            if (group) {
                NSURL *old = [group URLByAppendingPathComponent:fn];
                if ([fm fileExistsAtPath:old.path]) {
                    [fm removeItemAtURL:old error:nil];
                    ETLog(@"Documents 已无 %@，同步清除 App Group 里的旧副本", fn);
                }
            }
            if (verbose) ETLog(@"Documents 里没有 %@（正常，你有需要时再放）", fn);
            continue;
        }

        if (!group) {
            ETLog(@"%@ 存在但没有 App Group，搬不过去", fn);
            continue;
        }

        NSData *md = [NSData dataWithContentsOfFile:src];
        if (md.length == 0) {
            ETLog(@"%@ 是空文件，跳过", fn);
            continue;
        }

        NSURL *dst = [group URLByAppendingPathComponent:fn];
        NSError *err = nil;
        if ([md writeToURL:dst options:NSDataWritingAtomic error:&err]) {
            NSString *s = [[NSString alloc] initWithData:md encoding:NSUTF8StringEncoding];
            NSInteger n = 0;
            for (NSString *l in [s componentsSeparatedByString:@"\n"]) {
                NSString *t = [l stringByTrimmingCharactersInSet:
                               [NSCharacterSet whitespaceCharacterSet]];
                if (t.length > 0 && ![t hasPrefix:@"#"]) n++;
            }
            ETLog(@"%@ 已搬运: %ld 行 -> %@", fn, (long)n, dst.path);
        } else {
            ETLog(@"%@ 搬运失败: %@", fn, err.localizedDescription);
        }
    }

    // ---- 3. 通知组件立刻刷新 ----
    if (group) {
        ETTriggerReload();
        if (verbose) ETLog(@"已触发组件刷新");
    } else if (verbose) {
        ETLog(@"没有 App Group，不触发刷新");
    }

    if (verbose) ETLog(@"---- 导出结束 ----");
}

static void ETExportAsync(BOOL verbose) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            ETExport(verbose);
        }
    });
}

#pragma mark - 触发

__attribute__((constructor))
static void ETBirthExportInit(void) {
    ETLog(@"loaded，3 秒后首次导出");

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ETExportAsync(YES);
    });

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidBecomeActiveNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ETExportAsync(NO);
        });
    }];
}
