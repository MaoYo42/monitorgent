//
//  MGFanHelper.m
//  MonitorGent — 可选极简 root 风扇调速看门狗助手（纯 ObjC + IOKit，零第三方依赖）
//

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <unistd.h>
#include <signal.h>
#include <math.h>

static const char *kSocketPath = "/var/run/io.github.maoyo42.fangauge.helper.sock";
static const double kWatchdogTimeout = 35.0;
static const double kEmergencyTemp   = 96.0;

// 80 字节 AppleSMC ABI 结构体
typedef struct {
    uint8_t major, minor, build, reserved;
    uint16_t release;
} SMCVer;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimit;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} SMCKeyInfoData;

typedef struct {
    uint32_t key;
    SMCVer vers;
    SMCPLimit pLimitData;
    SMCKeyInfoData keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCParam;

_Static_assert(sizeof(SMCParam) == 80, "SMCParam 必须是 80 字节");

static io_connect_t gConn = 0;

static uint32_t fourCC(const char *k) {
    return ((uint32_t)(uint8_t)k[0] << 24) | ((uint32_t)(uint8_t)k[1] << 16)
         | ((uint32_t)(uint8_t)k[2] << 8)  | (uint32_t)(uint8_t)k[3];
}

static BOOL smcOpen(void) {
    if (sizeof(SMCParam) != 80) return NO;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return NO;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &gConn);
    IOObjectRelease(svc);
    return kr == kIOReturnSuccess;
}

static BOOL smcCall(const SMCParam *inP, SMCParam *outP) {
    size_t outSz = sizeof(SMCParam);
    memset(outP, 0, sizeof(SMCParam));
    kern_return_t kr = IOConnectCallStructMethod(gConn, 2, inP, sizeof(SMCParam), outP, &outSz);
    return kr == kIOReturnSuccess && outP->result == 0;
}

static BOOL smcKeyInfo(const char *key, SMCKeyInfoData *info) {
    SMCParam inP = {0}, outP = {0};
    inP.key = fourCC(key);
    inP.data8 = 9; // readKeyInfo
    if (!smcCall(&inP, &outP)) return NO;
    *info = outP.keyInfo;
    return YES;
}

static BOOL smcReadNumber(const char *key, double *outVal) {
    SMCKeyInfoData info = {0};
    if (!smcKeyInfo(key, &info)) return NO;
    SMCParam inP = {0}, outP = {0};
    inP.key = fourCC(key);
    inP.keyInfo.dataSize = info.dataSize;
    inP.data8 = 5; // readBytes
    if (!smcCall(&inP, &outP)) return NO;

    uint32_t t = info.dataType;
    if (t == fourCC("flt ") && info.dataSize >= 4) {
        float f = 0;
        memcpy(&f, outP.bytes, 4);
        *outVal = (double)f;
        return YES;
    } else if (t == fourCC("fpe2") && info.dataSize >= 2) {
        uint16_t raw = ((uint16_t)outP.bytes[0] << 8) | outP.bytes[1];
        *outVal = raw / 4.0;
        return YES;
    } else if (t == fourCC("sp78") && info.dataSize >= 2) {
        int16_t raw = (int16_t)(((uint16_t)outP.bytes[0] << 8) | outP.bytes[1]);
        *outVal = raw / 256.0;
        return YES;
    } else if ((t == fourCC("ui8 ") || t == fourCC("flag")) && info.dataSize >= 1) {
        *outVal = (double)outP.bytes[0];
        return YES;
    } else if (t == fourCC("ui16") && info.dataSize >= 2) {
        uint16_t raw = ((uint16_t)outP.bytes[0] << 8) | outP.bytes[1];
        *outVal = (double)raw;
        return YES;
    }
    return NO;
}

static BOOL smcWriteNumber(const char *key, double val) {
    SMCKeyInfoData info = {0};
    if (!smcKeyInfo(key, &info)) return NO;
    SMCParam inP = {0}, outP = {0};
    inP.key = fourCC(key);
    inP.keyInfo.dataSize = info.dataSize;
    inP.data8 = 6; // writeBytes

    uint32_t t = info.dataType;
    if (t == fourCC("flt ")) {
        float f = (float)val;
        memcpy(inP.bytes, &f, 4);
    } else if (t == fourCC("fpe2")) {
        uint16_t raw = (uint16_t)fmax(0, fmin(65535.0, round(val * 4.0)));
        inP.bytes[0] = (uint8_t)(raw >> 8);
        inP.bytes[1] = (uint8_t)(raw & 0xff);
    } else if (t == fourCC("ui8 ") || t == fourCC("flag")) {
        inP.bytes[0] = (uint8_t)fmax(0, fmin(255.0, round(val)));
    } else if (t == fourCC("ui16")) {
        uint16_t raw = (uint16_t)fmax(0, fmin(65535.0, round(val)));
        inP.bytes[0] = (uint8_t)(raw >> 8);
        inP.bytes[1] = (uint8_t)(raw & 0xff);
    } else {
        return NO;
    }
    return smcCall(&inP, &outP);
}

static int fanCount(void) {
    double n = 0;
    if (!smcReadNumber("FNum", &n) || !isfinite(n)) return 0;
    return (int)fmax(0, fmin(8, n));
}

static void restoreAllAuto(void) {
    int count = fanCount();
    for (int i = 0; i < count; i++) {
        char k[5];
        snprintf(k, sizeof(k), "F%dMd", i);
        smcWriteNumber(k, 0);
    }
    SMCKeyInfoData fi;
    if (smcKeyInfo("Ftst", &fi)) {
        smcWriteNumber("Ftst", 0);
    }
}

static BOOL setFanTargetRPM(int idx, double rpm) {
    char kMn[5], kMx[5], kMd[5], kTg[5];
    snprintf(kMn, sizeof(kMn), "F%dMn", idx);
    snprintf(kMx, sizeof(kMx), "F%dMx", idx);
    snprintf(kMd, sizeof(kMd), "F%dMd", idx);
    snprintf(kTg, sizeof(kTg), "F%dTg", idx);

    double mn = 1000, mx = 4900;
    smcReadNumber(kMn, &mn);
    smcReadNumber(kMx, &mx);
    double clamped = fmax(mn, fmin(mx, rpm));

    BOOL modeOK = smcWriteNumber(kMd, 1);
    if (!modeOK) {
        SMCKeyInfoData fi;
        if (smcKeyInfo("Ftst", &fi) && smcWriteNumber("Ftst", 1)) {
            for (int tries = 0; tries < 50; tries++) {
                usleep(100000);
                if (smcWriteNumber(kMd, 1)) { modeOK = YES; break; }
            }
        }
    }
    if (!modeOK) return NO;
    if (!smcWriteNumber(kTg, clamped)) {
        restoreAllAuto();
        return NO;
    }
    return YES;
}

static double quickSOCTemp(void) {
    static const char *keys[] = {"TPD0", "TPD5", "TPD7", "TRD5", "TTD5", "Tp01", "Tp05"};
    double sum = 0;
    int cnt = 0;
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        double v = 0;
        if (smcReadNumber(keys[i], &v) && isfinite(v) && v >= 20 && v <= 120) {
            sum += v; cnt++;
        }
    }
    return cnt > 0 ? (sum / cnt) : NAN;
}

static NSLock *gLock;
static BOOL gManualActive = NO;
static NSTimeInterval gLastHB = 0;

static void writeJSONResp(int fd, BOOL ok, NSString *msg) {
    NSDictionary *d = @{@"ok": @(ok), @"message": msg ?: @"", @"version": @"1.0"};
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (!j) return;
    NSMutableData *m = [j mutableCopy];
    uint8_t nl = '\n';
    [m appendBytes:&nl length:1];
    write(fd, m.bytes, m.length);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        uid_t allowedUID = 501;
        for (int i = 1; i + 1 < argc; i++) {
            if (strcmp(argv[i], "--owner-uid") == 0) {
                allowedUID = (uid_t)strtoul(argv[i + 1], NULL, 10);
            }
        }

        if (!smcOpen()) {
            fprintf(stderr, "[MGFanHelper] AppleSMC 打开失败\n");
            return 1;
        }

        gLock = [[NSLock alloc] init];
        gLastHB = [NSDate timeIntervalSinceReferenceDate];

        signal(SIGPIPE, SIG_IGN);
        signal(SIGTERM, SIG_IGN);
        signal(SIGINT, SIG_IGN);

        dispatch_queue_t sigQ = dispatch_queue_create("io.github.maoyo42.monitorgent.fanhelper.sig", DISPATCH_QUEUE_SERIAL);
        void (^onExit)(void) = ^{
            [gLock lock];
            BOOL wasManual = gManualActive;
            gManualActive = NO;
            [gLock unlock];
            if (wasManual) restoreAllAuto();
            unlink(kSocketPath);
            exit(0);
        };
        dispatch_source_t sTerm = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, sigQ);
        dispatch_source_set_event_handler(sTerm, onExit);
        dispatch_resume(sTerm);
        dispatch_source_t sInt = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, sigQ);
        dispatch_source_set_event_handler(sInt, onExit);
        dispatch_resume(sInt);

        // 安全看门狗：每 5 秒检查心跳超时与高温
        dispatch_queue_t wdQ = dispatch_queue_create("io.github.maoyo42.monitorgent.fanhelper.wd", DISPATCH_QUEUE_SERIAL);
        dispatch_source_t wd = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, wdQ);
        dispatch_source_set_timer(wd, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(wd, ^{
            [gLock lock];
            BOOL isManual = gManualActive;
            NSTimeInterval elapsed = [NSDate timeIntervalSinceReferenceDate] - gLastHB;
            [gLock unlock];
            if (!isManual) return;

            double t = quickSOCTemp();
            if (elapsed > kWatchdogTimeout || (!isnan(t) && t >= kEmergencyTemp)) {
                [gLock lock];
                gManualActive = NO;
                [gLock unlock];
                restoreAllAuto();
            }
        });
        dispatch_resume(wd);

        unlink(kSocketPath);
        int srv = socket(AF_UNIX, SOCK_STREAM, 0);
        if (srv < 0) return 1;

        struct sockaddr_un addr = {0};
        addr.sun_family = AF_UNIX;
        strncpy(addr.sun_path, kSocketPath, sizeof(addr.sun_path) - 1);
        if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) != 0) return 1;

        chown(kSocketPath, allowedUID, 20);
        chmod(kSocketPath, 0660);
        if (listen(srv, 8) != 0) return 1;

        while (1) {
            int cfd = accept(srv, NULL, NULL);
            if (cfd < 0) continue;
            @autoreleasepool {
                uid_t euid = 0; gid_t egid = 0;
                if (getpeereid(cfd, &euid, &egid) != 0 || (euid != allowedUID && euid != 0)) {
                    writeJSONResp(cfd, NO, @"拒绝未授权用户");
                    close(cfd);
                    continue;
                }
                struct timeval tv = { .tv_sec = 3, .tv_usec = 0 };
                setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

                NSMutableData *data = [NSMutableData data];
                uint8_t buf[512];
                ssize_t n;
                while ((n = read(cfd, buf, sizeof(buf))) > 0) {
                    [data appendBytes:buf length:(NSUInteger)n];
                    if (memchr(buf, '\n', (size_t)n) || data.length > 4096) break;
                }

                NSDictionary *req = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                NSString *action = [req isKindOfClass:[NSDictionary class]] ? req[@"action"] : nil;
                [gLock lock];
                gLastHB = [NSDate timeIntervalSinceReferenceDate];
                [gLock unlock];

                if ([action isEqualToString:@"ping"] || [action isEqualToString:@"heartbeat"]) {
                    writeJSONResp(cfd, YES, @"ok");
                } else if ([action isEqualToString:@"setAuto"]) {
                    restoreAllAuto();
                    [gLock lock]; gManualActive = NO; [gLock unlock];
                    writeJSONResp(cfd, YES, @"已恢复系统自动");
                } else if ([action isEqualToString:@"setTargetRPM"]) {
                    NSNumber *rpmNum = req[@"targetRPM"];
                    int cnt = fanCount();
                    if (![rpmNum isKindOfClass:[NSNumber class]] || cnt <= 0) {
                        writeJSONResp(cfd, NO, @"无效转速或无可控风扇");
                    } else {
                        BOOL allOK = YES;
                        for (int i = 0; i < cnt; i++) {
                            if (!setFanTargetRPM(i, rpmNum.doubleValue)) { allOK = NO; break; }
                        }
                        if (allOK) {
                            [gLock lock]; gManualActive = YES; gLastHB = [NSDate timeIntervalSinceReferenceDate]; [gLock unlock];
                            writeJSONResp(cfd, YES, @"ok");
                        } else {
                            writeJSONResp(cfd, NO, @"SMC 写入风扇转速失败");
                        }
                    }
                } else {
                    writeJSONResp(cfd, NO, @"不支持的指令");
                }
                close(cfd);
            }
        }
    }
    return 0;
}
