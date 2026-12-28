#define _DARWIN_C_SOURCE

#include "moss_window.h"

#import <AppKit/AppKit.h>
#include <limits.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>

extern char **environ;

static int copy_path_out(const char *src, char *out_buf, int out_cap) {
    if (src == NULL || out_buf == NULL || out_cap <= 1) return 0;
    size_t len = strlen(src);
    if (len == 0 || len >= (size_t)out_cap) return 0;
    memcpy(out_buf, src, len + 1);
    return (int)len;
}

int moss_pick_folder(const char *prompt, const char *default_dir, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) {
        out_buf[0] = '\0';
    }
    if (out_buf == NULL || out_cap <= 1) return 0;

    @autoreleasepool {
        if (NSApp == nil || ![NSApp isRunning]) return 0;

        __block int written = 0;
        void (^showPanel)(void) = ^{
            if (NSApp == nil || ![NSApp isRunning]) return;

            NSOpenPanel *panel = [NSOpenPanel openPanel];
            if (!panel) return;
            panel.canChooseDirectories = YES;
            panel.canChooseFiles = NO;
            panel.allowsMultipleSelection = NO;
            panel.canCreateDirectories = YES;

            if (prompt != NULL && prompt[0] != '\0') {
                NSString *nsPrompt = [NSString stringWithUTF8String:prompt];
                if (nsPrompt) {
                    panel.prompt = nsPrompt;
                }
            }
            if (default_dir != NULL && default_dir[0] != '\0') {
                NSString *nsDir = [NSString stringWithUTF8String:default_dir];
                if (nsDir) {
                    BOOL isDir = NO;
                    if ([[NSFileManager defaultManager] fileExistsAtPath:nsDir isDirectory:&isDir] && isDir) {
                        panel.directoryURL = [NSURL fileURLWithPath:nsDir isDirectory:YES];
                    }
                }
            }

            if ([panel runModal] == NSModalResponseOK) {
                NSURL *url = panel.URL;
                NSString *path = url ? url.path : nil;
                const char *utf8 = path ? [path UTF8String] : NULL;
                if (utf8) {
                    written = copy_path_out(utf8, out_buf, out_cap);
                }
            }
        };

        if ([NSThread isMainThread]) {
            showPanel();
        } else {
            dispatch_sync(dispatch_get_main_queue(), showPanel);
        }
        return written;
    }
}

void moss_activate_app(void) {
    @autoreleasepool {
        if (NSApp == nil) return;

        void (^activateBlock)(void) = ^{
            if (NSApp == nil) return;
            if (@available(macOS 14.0, *)) {
                [NSApp activate];
            } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [NSApp activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
            }
            for (NSWindow *win in [NSApp windows]) {
                if (win.isVisible) {
                    [win makeKeyAndOrderFront:nil];
                    break;
                }
            }
        };

        if ([NSThread isMainThread]) {
            activateBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), activateBlock);
        }
    }
}

int moss_spawn_new_window(const char *exe_path, const char *arg_path) {
    if (exe_path == NULL || exe_path[0] == '\0') return -1;

    char *argv[4];
    argv[0] = (char *)exe_path;
    argv[1] = (char *)"--new-window";
    if (arg_path != NULL && arg_path[0] != '\0') {
        argv[2] = (char *)arg_path;
        argv[3] = NULL;
    } else {
        argv[2] = NULL;
    }

    pid_t pid = 0;
    int rc = posix_spawn(&pid, exe_path, NULL, NULL, argv, environ);
    return (rc == 0) ? 0 : -1;
}

int moss_realpath(const char *path, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) {
        out_buf[0] = '\0';
    }
    if (path == NULL || path[0] == '\0' || out_buf == NULL || out_cap <= 1) return 0;

    char resolved[PATH_MAX];
    if (realpath(path, resolved) == NULL) return 0;
    return copy_path_out(resolved, out_buf, out_cap);
}

int moss_trash_item(const char *path) {
    if (path == NULL || path[0] == '\0') return -1;

    @autoreleasepool {
        NSString *nsPath = [NSString stringWithUTF8String:path];
        if (!nsPath) return -1;
        NSURL *url = [NSURL fileURLWithPath:nsPath];
        if (!url) return -1;
        NSError *err = nil;
        BOOL ok = [[NSFileManager defaultManager] trashItemAtURL:url resultingItemURL:nil error:&err];
        return ok ? 0 : -1;
    }
}

void moss_set_window_movable(int movable) {
    @autoreleasepool {
        if (NSApp == nil) return;
        BOOL m = (movable != 0);

        void (^applyBlock)(void) = ^{
            if (NSApp == nil) return;
            NSWindow *target = NSApp.keyWindow ?: NSApp.mainWindow;
            if (target == nil) {
                for (NSWindow *win in [NSApp windows]) {
                    if (win.isVisible) {
                        target = win;
                        break;
                    }
                }
            }
            if (target != nil) {
                target.movable = m;
                target.movableByWindowBackground = NO;
            }
        };

        if ([NSThread isMainThread]) {
            applyBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), applyBlock);
        }
    }
}
