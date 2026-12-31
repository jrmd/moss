#define _DARWIN_C_SOURCE

#include "moss_updater.h"

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <pthread.h>
#include <string.h>
#include <time.h>

/* Sparkle 2 error codes verified from vendor/sparkle/Sparkle.framework/Headers/SUErrors.h */
static const NSInteger kSUNoUpdateError = 1001;
static const NSInteger kSUInstallationCanceledError = 4007;
static const NSInteger kSUInstallationAuthorizeLaterError = 4008;

/* Synchronizes all snapshot and configuration globals below. */
static pthread_mutex_t g_state_lock = PTHREAD_MUTEX_INITIALIZER;

static int g_available = 0;
static int g_status = MOSS_UPDATER_UNAVAILABLE;
static char g_channel[32] = "stable";
static char g_feed_url_override[1024] = "";
static char g_available_version[128] = "";
static char g_available_build[64] = "";
static char g_last_error[512] = "";
static long long g_last_checked_unix = 0;

/* Runtime Sparkle handles (main-thread owned after init). */
static void *g_sparkle_handle = NULL;
static NSString *g_sparkle_error_domain = nil;
static id g_controller = nil;
static id g_updater = nil;
static id g_delegate = nil;

static void copy_utf8_trunc_locked(char *dst, size_t dst_cap, const char *src) {
    if (dst == NULL || dst_cap == 0) return;
    if (src == NULL || src[0] == '\0') {
        dst[0] = '\0';
        return;
    }
    size_t max_bytes = dst_cap - 1;
    size_t len = strlen(src);
    if (len > max_bytes) {
        len = max_bytes;
        /* Avoid splitting a multibyte UTF-8 sequence. */
        while (len > 0 && (((unsigned char)src[len]) & 0xC0) == 0x80) {
            len--;
        }
    }
    if (len > 0) {
        memcpy(dst, src, len);
    }
    dst[len] = '\0';
}

static int copy_buf_out(const char *src, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) {
        out_buf[0] = '\0';
    }
    if (src == NULL || out_buf == NULL || out_cap <= 1) return 0;

    size_t max_bytes = (size_t)(out_cap - 1);
    size_t len = strlen(src);
    if (len == 0) return 0;
    if (len > max_bytes) {
        len = max_bytes;
        while (len > 0 && (((unsigned char)src[len]) & 0xC0) == 0x80) {
            len--;
        }
    }
    if (len > 0) {
        memcpy(out_buf, src, len);
    }
    out_buf[len] = '\0';
    return (int)len;
}

static const char *normalize_channel(const char *channel) {
    if (channel == NULL || channel[0] == '\0') return "stable";
    if (strcmp(channel, "beta") == 0) return "beta";
    if (strcmp(channel, "nightly") == 0) return "nightly";
    return "stable";
}

static void record_error_locked(const char *msg) {
    copy_utf8_trunc_locked(g_last_error, sizeof(g_last_error), msg);
}

static void run_on_main_async(void (^block)(void)) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

static void run_on_main_sync(void (^block)(void)) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

static BOOL msg_bool0(id obj, SEL sel) {
    if (obj == nil || ![obj respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
}

static void msg_void0(id obj, SEL sel) {
    if (obj == nil || ![obj respondsToSelector:sel]) return;
    ((void (*)(id, SEL))objc_msgSend)(obj, sel);
}

static void msg_void_id(id obj, SEL sel, id arg) {
    if (obj == nil || ![obj respondsToSelector:sel]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, arg);
}

static void msg_void_bool(id obj, SEL sel, BOOL arg) {
    if (obj == nil || ![obj respondsToSelector:sel]) return;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, sel, arg);
}

static id msg_id0(id obj, SEL sel) {
    if (obj == nil || ![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static NSString *sparkle_error_domain(void) {
    if (g_sparkle_error_domain != nil) return g_sparkle_error_domain;
    return @"SUSparkleErrorDomain";
}

static BOOL is_sparkle_error_code(NSError *error, NSInteger code) {
    if (error == nil || error.code != code) return NO;
    return [error.domain isEqualToString:sparkle_error_domain()];
}

static void update_did_not_find_snapshot(void) {
    long long now = (long long)time(NULL);
    pthread_mutex_lock(&g_state_lock);
    g_status = MOSS_UPDATER_UP_TO_DATE;
    g_available_version[0] = '\0';
    g_available_build[0] = '\0';
    g_last_error[0] = '\0';
    g_last_checked_unix = now;
    pthread_mutex_unlock(&g_state_lock);
}

/*
 * Objective-C delegate implementing optional SPUUpdaterDelegate selectors
 * without a compile-time dependency on Sparkle.framework headers.
 * All selectors match vendor/sparkle/Sparkle.framework/Headers/SPUUpdaterDelegate.h.
 */
@interface MossUpdaterDelegate : NSObject
- (NSSet<NSString *> *)allowedChannelsForUpdater:(id)updater;
- (nullable NSString *)feedURLStringForUpdater:(id)updater;
- (void)updater:(id)updater didFindValidUpdate:(id)item;
- (void)updaterDidNotFindUpdate:(id)updater;
- (void)updaterDidNotFindUpdate:(id)updater error:(NSError *)error;
- (void)updater:(id)updater didAbortWithError:(NSError *)error;
- (void)updater:(id)updater didFinishUpdateCycleForUpdateCheck:(NSInteger)updateCheck error:(nullable NSError *)error;
- (void)updaterWillRelaunchApplication:(id)updater;
@end

@implementation MossUpdaterDelegate

- (NSSet<NSString *> *)allowedChannelsForUpdater:(id)updater {
    (void)updater;
    char ch[32];
    pthread_mutex_lock(&g_state_lock);
    memcpy(ch, g_channel, sizeof(ch));
    pthread_mutex_unlock(&g_state_lock);

    if (strcmp(ch, "beta") == 0) {
        return [NSSet setWithObject:@"beta"];
    }
    if (strcmp(ch, "nightly") == 0) {
        return [NSSet setWithObject:@"nightly"];
    }
    /* Empty set means default (stable) channel only. */
    return [NSSet set];
}

static BOOL moss_updater_feed_url_allowed(const char *url) {
    if (url == NULL || url[0] == '\0') return YES;
    for (const unsigned char *p = (const unsigned char *)url; *p != '\0'; p++) {
        if (*p <= 0x20 || *p == 0x7f) return NO;
    }
    NSString *str = [NSString stringWithUTF8String:url];
    if (str == nil) return NO;
    NSURL *parsed = [NSURL URLWithString:str];
    if (parsed == nil || parsed.scheme == nil || parsed.host == nil || parsed.host.length == 0) {
        return NO;
    }
    if (parsed.user != nil || parsed.password != nil) {
        return NO;
    }
    return [parsed.scheme.lowercaseString isEqualToString:@"https"];
}

- (nullable NSString *)feedURLStringForUpdater:(id)updater {
    (void)updater;
    char buf[1024];
    pthread_mutex_lock(&g_state_lock);
    memcpy(buf, g_feed_url_override, sizeof(buf));
    pthread_mutex_unlock(&g_state_lock);

    if (buf[0] == '\0' || !moss_updater_feed_url_allowed(buf)) return nil;
    return [NSString stringWithUTF8String:buf];
}

- (void)updater:(id)updater didFindValidUpdate:(id)item {
    (void)updater;
    long long now = (long long)time(NULL);
    const char *disp_ver = NULL;
    const char *build_ver = NULL;

    id dispObj = msg_id0(item, @selector(displayVersionString));
    if ([dispObj isKindOfClass:[NSString class]]) {
        disp_ver = [(NSString *)dispObj UTF8String];
    }
    id buildObj = msg_id0(item, @selector(versionString));
    if ([buildObj isKindOfClass:[NSString class]]) {
        build_ver = [(NSString *)buildObj UTF8String];
    }
    if ((disp_ver == NULL || disp_ver[0] == '\0') && build_ver != NULL) {
        disp_ver = build_ver;
    }

    pthread_mutex_lock(&g_state_lock);
    g_status = MOSS_UPDATER_AVAILABLE;
    copy_utf8_trunc_locked(g_available_version, sizeof(g_available_version), disp_ver);
    copy_utf8_trunc_locked(g_available_build, sizeof(g_available_build), build_ver);
    g_last_error[0] = '\0';
    g_last_checked_unix = now;
    pthread_mutex_unlock(&g_state_lock);
}

- (void)updaterDidNotFindUpdate:(id)updater {
    (void)updater;
    update_did_not_find_snapshot();
}

- (void)updaterDidNotFindUpdate:(id)updater error:(NSError *)error {
    (void)updater;
    (void)error;
    update_did_not_find_snapshot();
}

- (void)updater:(id)updater didAbortWithError:(NSError *)error {
    (void)updater;
    if (error == nil) return;

    if (is_sparkle_error_code(error, kSUNoUpdateError)) {
        update_did_not_find_snapshot();
        return;
    }
    if (is_sparkle_error_code(error, kSUInstallationCanceledError) ||
        is_sparkle_error_code(error, kSUInstallationAuthorizeLaterError)) {
        return;
    }

    NSString *desc = error.localizedDescription;
    const char *utf8 = desc ? [desc UTF8String] : "Update check failed";
    pthread_mutex_lock(&g_state_lock);
    g_status = MOSS_UPDATER_ERROR;
    record_error_locked(utf8);
    pthread_mutex_unlock(&g_state_lock);
}

- (void)updater:(id)updater didFinishUpdateCycleForUpdateCheck:(NSInteger)updateCheck error:(nullable NSError *)error {
    (void)updater;
    (void)updateCheck;
    long long now = (long long)time(NULL);

    BOOL isRealError = (error != nil &&
                        !is_sparkle_error_code(error, kSUNoUpdateError) &&
                        !is_sparkle_error_code(error, kSUInstallationCanceledError) &&
                        !is_sparkle_error_code(error, kSUInstallationAuthorizeLaterError));

    const char *utf8 = NULL;
    if (isRealError) {
        NSString *desc = error.localizedDescription;
        utf8 = desc ? [desc UTF8String] : "Update cycle failed";
    }

    pthread_mutex_lock(&g_state_lock);
    g_last_checked_unix = now;
    if (isRealError) {
        g_status = MOSS_UPDATER_ERROR;
        record_error_locked(utf8);
    } else if (g_status == MOSS_UPDATER_CHECKING) {
        g_status = MOSS_UPDATER_IDLE;
    }
    pthread_mutex_unlock(&g_state_lock);
}

- (void)updaterWillRelaunchApplication:(id)updater {
    (void)updater;
    /* Sparkle triggers standard -[NSApplication terminate:], hitting Moss's dirty-buffer handler. */
    NSLog(@"[moss_updater] Sparkle will relaunch application to install update.");
}

@end

static void schedule_cycle_reset_on_main(void) {
    if (g_updater == nil) return;
    SEL resetDelayed = @selector(resetUpdateCycleAfterShortDelay);
    SEL resetNow = @selector(resetUpdateCycle);
    if ([g_updater respondsToSelector:resetDelayed]) {
        msg_void0(g_updater, resetDelayed);
    } else if ([g_updater respondsToSelector:resetNow]) {
        msg_void0(g_updater, resetNow);
    }
}

int moss_updater_init(const char *channel, int auto_check, const char *feed_url_override) {
    @autoreleasepool {
        const char *norm = normalize_channel(channel);
        const char *feed = (feed_url_override != NULL && moss_updater_feed_url_allowed(feed_url_override))
            ? feed_url_override
            : "";

        pthread_mutex_lock(&g_state_lock);
        copy_utf8_trunc_locked(g_channel, sizeof(g_channel), norm);
        copy_utf8_trunc_locked(g_feed_url_override, sizeof(g_feed_url_override), feed);
        int already = g_available;
        pthread_mutex_unlock(&g_state_lock);

        if (already) {
            run_on_main_async(^{
                if (g_updater != nil) {
                    msg_void_bool(g_updater, @selector(setAutomaticallyChecksForUpdates:), auto_check != 0);
                    schedule_cycle_reset_on_main();
                }
            });
            return 1;
        }

        __block int initialized = 0;
        run_on_main_sync(^{
            @autoreleasepool {
                if (NSApp == nil) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    record_error_locked("Updater initialized before NSApp was ready");
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                NSBundle *mainBundle = [NSBundle mainBundle];
                NSURL *bundleURL = mainBundle.bundleURL;
                if (bundleURL == nil || ![bundleURL.pathExtension isEqualToString:@"app"]) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                NSString *sparklePath = [mainBundle.bundlePath
                    stringByAppendingPathComponent:@"Contents/Frameworks/Sparkle.framework/Sparkle"];
                if (![[NSFileManager defaultManager] fileExistsAtPath:sparklePath]) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                NSString *plistFeed = [mainBundle objectForInfoDictionaryKey:@"SUFeedURL"];
                BOOL hasPlistFeed = ([plistFeed isKindOfClass:[NSString class]] && plistFeed.length > 0);
                BOOL hasOverrideFeed = (feed[0] != '\0');
                if (!hasPlistFeed && !hasOverrideFeed) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                const char *dlPath = [sparklePath fileSystemRepresentation];
                if (dlPath == NULL) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                void *handle = dlopen(dlPath, RTLD_LAZY | RTLD_LOCAL);
                if (handle == NULL) {
                    const char *dlerr = dlerror();
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    record_error_locked(dlerr ? dlerr : "Failed to load Sparkle.framework");
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }
                g_sparkle_handle = handle;

                void *domainSym = dlsym(handle, "SUSparkleErrorDomain");
                if (domainSym != NULL) {
                    NSString *__unsafe_unretained *domainPtr = (NSString *__unsafe_unretained *)domainSym;
                    if (*domainPtr != nil) {
                        g_sparkle_error_domain = [*domainPtr copy];
                    }
                }

                Class controllerClass = NSClassFromString(@"SPUStandardUpdaterController");
                if (controllerClass == nil) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    record_error_locked("SPUStandardUpdaterController class not found");
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                Protocol *delegateProto = objc_getProtocol("SPUUpdaterDelegate");
                if (delegateProto != NULL && ![MossUpdaterDelegate conformsToProtocol:delegateProto]) {
                    class_addProtocol([MossUpdaterDelegate class], delegateProto);
                }

                MossUpdaterDelegate *delegate = [[MossUpdaterDelegate alloc] init];
                SEL initSel = @selector(initWithStartingUpdater:updaterDelegate:userDriverDelegate:);
                if (![controllerClass instancesRespondToSelector:initSel]) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    record_error_locked("Sparkle initializer initWithStartingUpdater:updaterDelegate:userDriverDelegate: missing");
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                /* Pass raw +1 alloc/init ownership through void* so ARC balances cleanly. */
                void *rawAlloc = ((void *(*)(Class, SEL))objc_msgSend)(controllerClass, @selector(alloc));
                if (rawAlloc == NULL) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    record_error_locked("Failed to allocate SPUStandardUpdaterController");
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                void *rawController = ((void *(*)(void *, SEL, BOOL, id, id))objc_msgSend)(
                    rawAlloc, initSel, NO, delegate, nil);
                id controller = rawController ? (__bridge_transfer id)rawController : nil;
                if (controller == nil) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    record_error_locked("Failed to initialize SPUStandardUpdaterController");
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                id updater = msg_id0(controller, @selector(updater));
                if (updater == nil) {
                    pthread_mutex_lock(&g_state_lock);
                    g_status = MOSS_UPDATER_UNAVAILABLE;
                    record_error_locked("SPUStandardUpdaterController.updater returned nil");
                    pthread_mutex_unlock(&g_state_lock);
                    return;
                }

                msg_void_bool(updater, @selector(setAutomaticallyChecksForUpdates:), auto_check != 0);

                SEL startSel = @selector(startUpdater:);
                NSError *startError = nil;
                if ([updater respondsToSelector:startSel]) {
                    BOOL started = ((BOOL (*)(id, SEL, NSError * __autoreleasing *))objc_msgSend)(
                        updater, startSel, &startError);
                    if (!started) {
                        NSString *desc = startError ? startError.localizedDescription : nil;
                        pthread_mutex_lock(&g_state_lock);
                        g_status = MOSS_UPDATER_ERROR;
                        record_error_locked(desc ? [desc UTF8String] : "Sparkle startUpdater: failed");
                        pthread_mutex_unlock(&g_state_lock);
                        return;
                    }
                } else {
                    msg_void0(controller, @selector(startUpdater));
                }

                g_delegate = delegate;
                g_controller = controller;
                g_updater = updater;

                long long persistedLastCheck = 0;
                id lastDate = msg_id0(updater, @selector(lastUpdateCheckDate));
                if ([lastDate isKindOfClass:[NSDate class]]) {
                    NSTimeInterval ts = [(NSDate *)lastDate timeIntervalSince1970];
                    if (ts > 0) {
                        persistedLastCheck = (long long)ts;
                    }
                }

                pthread_mutex_lock(&g_state_lock);
                g_available = 1;
                g_status = MOSS_UPDATER_IDLE;
                g_last_error[0] = '\0';
                if (persistedLastCheck > 0 && g_last_checked_unix == 0) {
                    g_last_checked_unix = persistedLastCheck;
                }
                pthread_mutex_unlock(&g_state_lock);

                initialized = 1;
            }
        });

        return initialized;
    }
}

int moss_updater_is_available(void) {
    pthread_mutex_lock(&g_state_lock);
    int avail = g_available;
    pthread_mutex_unlock(&g_state_lock);
    return avail;
}

void moss_updater_check_now(void) {
    if (!moss_updater_is_available()) return;
    @autoreleasepool {
        run_on_main_async(^{
            if (g_controller == nil || g_updater == nil) return;
            BOOL inProgress = msg_bool0(g_updater, @selector(sessionInProgress));
            pthread_mutex_lock(&g_state_lock);
            g_last_error[0] = '\0';
            if (!inProgress && g_status != MOSS_UPDATER_AVAILABLE) {
                g_status = MOSS_UPDATER_CHECKING;
            }
            pthread_mutex_unlock(&g_state_lock);
            msg_void_id(g_controller, @selector(checkForUpdates:), nil);
        });
    }
}

void moss_updater_check_background(void) {
    if (!moss_updater_is_available()) return;
    @autoreleasepool {
        run_on_main_async(^{
            if (g_updater == nil) return;
            if (msg_bool0(g_updater, @selector(sessionInProgress))) {
                return;
            }
            pthread_mutex_lock(&g_state_lock);
            g_last_error[0] = '\0';
            g_status = MOSS_UPDATER_CHECKING;
            pthread_mutex_unlock(&g_state_lock);
            msg_void0(g_updater, @selector(checkForUpdatesInBackground));
        });
    }
}

void moss_updater_open_update_ui(void) {
    if (!moss_updater_is_available()) return;
    @autoreleasepool {
        run_on_main_async(^{
            if (g_controller == nil) return;
            msg_void_id(g_controller, @selector(checkForUpdates:), nil);
        });
    }
}

void moss_updater_set_channel(const char *channel) {
    const char *norm = normalize_channel(channel);
    BOOL changed = NO;
    pthread_mutex_lock(&g_state_lock);
    if (strcmp(g_channel, norm) != 0) {
        copy_utf8_trunc_locked(g_channel, sizeof(g_channel), norm);
        changed = YES;
    }
    int avail = g_available;
    pthread_mutex_unlock(&g_state_lock);

    if (changed && avail) {
        @autoreleasepool {
            run_on_main_async(^{
                schedule_cycle_reset_on_main();
            });
        }
    }
}

void moss_updater_set_auto_check(int enabled) {
    if (!moss_updater_is_available()) return;
    @autoreleasepool {
        run_on_main_async(^{
            if (g_updater == nil) return;
            msg_void_bool(g_updater, @selector(setAutomaticallyChecksForUpdates:), enabled != 0);
        });
    }
}

void moss_updater_set_feed_url(const char *feed_url_override) {
    @autoreleasepool {
        const char *feed = (feed_url_override != NULL && moss_updater_feed_url_allowed(feed_url_override))
            ? feed_url_override
            : "";
        BOOL changed = NO;
        pthread_mutex_lock(&g_state_lock);
        if (strcmp(g_feed_url_override, feed) != 0) {
            copy_utf8_trunc_locked(g_feed_url_override, sizeof(g_feed_url_override), feed);
            changed = YES;
        }
        int avail = g_available;
        pthread_mutex_unlock(&g_state_lock);

        if (changed && avail) {
            run_on_main_async(^{
                schedule_cycle_reset_on_main();
            });
        }
    }
}

int moss_updater_poll_status(void) {
    pthread_mutex_lock(&g_state_lock);
    int st = g_status;
    pthread_mutex_unlock(&g_state_lock);
    return st;
}

int moss_updater_available_version(char *out_buf, int out_cap) {
    char tmp[128];
    pthread_mutex_lock(&g_state_lock);
    memcpy(tmp, g_available_version, sizeof(tmp));
    pthread_mutex_unlock(&g_state_lock);
    return copy_buf_out(tmp, out_buf, out_cap);
}

int moss_updater_available_build(char *out_buf, int out_cap) {
    char tmp[64];
    pthread_mutex_lock(&g_state_lock);
    memcpy(tmp, g_available_build, sizeof(tmp));
    pthread_mutex_unlock(&g_state_lock);
    return copy_buf_out(tmp, out_buf, out_cap);
}

int moss_updater_last_error(char *out_buf, int out_cap) {
    char tmp[512];
    pthread_mutex_lock(&g_state_lock);
    memcpy(tmp, g_last_error, sizeof(tmp));
    pthread_mutex_unlock(&g_state_lock);
    return copy_buf_out(tmp, out_buf, out_cap);
}

long long moss_updater_last_checked_unix(void) {
    pthread_mutex_lock(&g_state_lock);
    long long ts = g_last_checked_unix;
    pthread_mutex_unlock(&g_state_lock);
    return ts;
}

void moss_updater_dismiss_available(void) {
    pthread_mutex_lock(&g_state_lock);
    if (g_status == MOSS_UPDATER_AVAILABLE) {
        g_status = MOSS_UPDATER_IDLE;
    }
    pthread_mutex_unlock(&g_state_lock);
}
