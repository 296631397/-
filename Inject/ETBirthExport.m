// ETBirthExport.m
// 注入中华万年历主程序：把 App 数据库里的生日导出到 App Group 共享容器，
// 供月历小组件读取。装一次，以后在 App 里增删改生日，组件自动跟着变。
//
// 数据来源： Documents/mydb  →  ecalendarBaseTable
//   筛选： lineType = 2 （生日/纪念日）  且  cycle = 1 （每年重复）
//   字段： title 名字 / isNormal 0=农历 1=阳历 / smonth+sdate 公历 / nmonth+ndate 农历
//
// 输出：   group.tang0508qq/zwnl_birthdays.txt
//   格式： 阳历 01-16 结婚纪念日
//          农历 10-27 妈妈

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <sqlite3.h>

static NSString *const kTxtName = @"zwnl_birthdays.txt";
static NSString *const kDBName = @"mydb";
static NSArray<NSString *> *kGroupIDs = nil;

#pragma mark - 路径

static NSString *ETDocumentsPath(void) {
    NSArray *d = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    return d.count ? d[0] : NSTemporaryDirectory();
}

/// 返回可写的 App Group 容器；都没有就返回 nil
static NSURL *ETGroupContainer(void) {
    if (!kGroupIDs) {
        kGroupIDs = @[@"group.tang0508qq", @"group.tang0508qqzz", @"group.tang0508qq0"];
    }
    for (NSString *g in kGroupIDs) {
        NSURL *u = [[NSFileManager defaultManager]
                    containerURLForSecurityApplicationGroupIdentifier:g];
        if (u) return u;
    }
    return nil;
}

#pragma mark - 数据库

/// 从 mydb 读生日，返回 ["农历 10-27 妈妈", ...]
static NSArray<NSString *> *ETReadBirthdays(void) {
    NSString *dbPath = [ETDocumentsPath() stringByAppendingPathComponent:kDBName];
    if (![[NSFileManager defaultManager] fileExistsAtPath:dbPath]) {
        NSLog(@"[ETBirthExport] 找不到数据库: %@", dbPath);
        return nil;
    }

    sqlite3 *db = NULL;
    int rc = sqlite3_open_v2([dbPath fileSystemRepresentation], &db,
                             SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL);
    if (rc != SQLITE_OK || !db) {
        NSLog(@"[ETBirthExport] 打开失败 rc=%d", rc);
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
        NSLog(@"[ETBirthExport] 查询失败: %s", sqlite3_errmsg(db));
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
            // 农历优先用 nmonth/ndate；万一为空退回 s 字段
            month = nm > 0 ? nm : sm;
            day = nd > 0 ? nd : sd;
        }
        if (month < 1 || month > 12 || day < 1 || day > 31) continue;

        NSString *tag = lunar ? @"农历" : @"阳历";
        NSString *line = [NSString stringWithFormat:@"%@ %02d-%02d %@",
                          tag, month, day, title];

        if ([seen containsObject:line]) continue;
        [seen addObject:line];
        [lines addObject:line];
    }

    sqlite3_finalize(st);
    sqlite3_close(db);
    return lines;
}

#pragma mark - 写文件

static void ETExport(BOOL force) {
    NSArray<NSString *> *lines = ETReadBirthdays();
    if (lines == nil) return;
    if (lines.count == 0 && !force) return;

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd HH:mm";
    df.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Shanghai"] ?: [NSTimeZone localTimeZone];

    NSMutableString *text = [NSMutableString string];
    [text appendFormat:@"# 由 ETBirthExport 自动生成  %@\n", [df stringFromDate:[NSDate date]]];
    [text appendString:@"# 格式： 阳历 MM-dd 名字 / 农历 MM-dd 名字\n"];
    [text appendString:@"# 想手动补充，另建 manual_birthdays.txt\n\n"];
    for (NSString *l in lines) {
        [text appendString:l];
        [text appendString:@"\n"];
    }

    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSFileManager *fm = [NSFileManager defaultManager];

    // 1) 主目标：App Group 容器
    NSURL *group = ETGroupContainer();
    if (group) {
        NSURL *dst = [group URLByAppendingPathComponent:kTxtName];
        NSError *err = nil;
        if ([data writeToURL:dst options:NSDataWritingAtomic error:&err]) {
            NSLog(@"[ETBirthExport] 已写入 App Group: %@ (%lu 条)",
                  dst.path, (unsigned long)lines.count);
        } else {
            NSLog(@"[ETBirthExport] App Group 写入失败: %@", err);
        }
    } else {
        NSLog(@"[ETBirthExport] 没有可用的 App Group 容器");
    }

    // 2) 备份：App 自己的 Documents（方便排查，也便于组件之外查看）
    NSString *bak = [ETDocumentsPath() stringByAppendingPathComponent:@"zwnl_birthdays.txt"];
    [data writeToFile:bak atomically:YES];
}

#pragma mark - 触发时机

static void ETExportAsync(BOOL force) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            ETExport(force);
        }
    });
}

__attribute__((constructor))
static void ETBirthExportInit(void) {
    // 启动后 3 秒导出一次
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ETExportAsync(YES);
    });

    // 每次回到前台再导一次（App 里改了生日后切回来就会更新）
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

    NSLog(@"[ETBirthExport] loaded");
}
