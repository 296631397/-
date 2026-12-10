// ETBirthExport.m
// 注入中华万年历主程序，做三件事：
//   1) 从 App 数据库读出所有生日，写进 App Group（组件自动读到）
//   2) 把用户在「文件」App 里放进 Documents 的 manual_birthdays.txt 搬到 App Group
//   3) 把执行日志写进 Documents，方便排查
//
// 数据来源： Documents/mydb  →  ecalendarBaseTable
//   筛选： lineType = 2 （生日/纪念日） 且 cycle = 1 （每年重复）
//   字段： title 名字 / isNormal 0=农历 1=阳历 / smonth+sdate 公历 / nmonth+ndate 农历
//
// 输出：
//   group.tang0508qq/zwnl_birthdays.txt     自动导出
//   group.tang0508qq/manual_birthdays.txt   从 Documents 搬过来的（你不放就没有这个文件）
//   Documents/ETBirthExport_log.txt         执行日志

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <sqlite3.h>
#import <dlfcn.h>

static NSString *const kAutoName = @"自动生日.txt";
static NSString *const kLogName = @"注入模块日志.txt";
static NSString *const kDBName = @"mydb";

/// 需要在 Documents ↔ App Group 之间同步的手动文件（中文名优先，英文名兼容旧版）
static NSArray<NSString *> *ETManualFiles(void) {
    return @[@"手动生日.txt", @"手动节假日.txt",
             @"manual_birthdays.txt", @"zwnl_holidays.txt"];
}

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

    // ---- 2. 把手动维护的文件从 Documents 搬到 App Group ----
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
