#define _DARWIN_C_SOURCE

#include "moss_window.h"

#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <limits.h>
#include <math.h>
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
        // pkg/ui pumps AppKit with nextEventMatchingMask: instead of [NSApp run],
        // so [NSApp isRunning] is NO even while the app UI is live.
        if (NSApp == nil) return 0;

        __block int written = 0;
        void (^showPanel)(void) = ^{
            if (NSApp == nil) return;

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

static const char kMossTitlebarAlignerKey = 0;

@interface MossTitlebarAligner : NSObject
@property (nonatomic, weak) NSWindow *window;
@property (nonatomic, weak) NSView *observedContainer;
@property (nonatomic, weak) NSView *observedTitlebar;
@property (nonatomic, weak) NSView *observedCloseBtn;
@property (nonatomic, assign) CGFloat targetHeight;
@property (nonatomic, assign) BOOL hasOffsets;
@property (nonatomic, assign) CGFloat minOffsetX;
@property (nonatomic, assign) CGFloat zoomOffsetX;
@property (nonatomic, assign) BOOL applying;
- (instancetype)initWithWindow:(NSWindow *)window targetHeight:(CGFloat)targetHeight;
- (void)apply;
@end

@implementation MossTitlebarAligner

- (instancetype)initWithWindow:(NSWindow *)window targetHeight:(CGFloat)targetHeight {
    self = [super init];
    if (self) {
        _window = window;
        _targetHeight = targetHeight;
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        NSArray<NSNotificationName> *names = @[
            NSWindowDidResizeNotification,
            NSWindowDidEndLiveResizeNotification,
            NSWindowDidMoveNotification,
            NSWindowDidBecomeKeyNotification,
            NSWindowDidResignKeyNotification,
            NSWindowDidExitFullScreenNotification,
            NSWindowDidChangeScreenNotification,
            NSWindowDidChangeBackingPropertiesNotification,
        ];
        for (NSNotificationName name in names) {
            [nc addObserver:self selector:@selector(handleWindowNotification:) name:name object:window];
        }
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)watchView:(NSView *)view slot:(__weak NSView **)slot {
    NSView *prev = *slot;
    if (prev == view) return;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (prev != nil) {
        [nc removeObserver:self name:NSViewFrameDidChangeNotification object:prev];
    }
    *slot = view;
    if (view != nil) {
        view.postsFrameChangedNotifications = YES;
        [nc addObserver:self selector:@selector(handleFrameChanged:) name:NSViewFrameDidChangeNotification object:view];
    }
}

- (void)handleWindowNotification:(NSNotification *)note {
    [self apply];
    if ([note.name isEqualToString:NSWindowDidExitFullScreenNotification]) {
        __weak MossTitlebarAligner *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf apply];
        });
    }
}

- (void)handleFrameChanged:(NSNotification *)note {
    (void)note;
    [self apply];
}

- (void)apply {
    if (self.applying) return;
    NSWindow *win = self.window;
    if (win == nil) return;
    if ((win.styleMask & NSWindowStyleMaskFullScreen) != 0) return;

    NSButton *closeBtn = [win standardWindowButton:NSWindowCloseButton];
    NSButton *minBtn = [win standardWindowButton:NSWindowMiniaturizeButton];
    NSButton *zoomBtn = [win standardWindowButton:NSWindowZoomButton];
    if (closeBtn == nil || minBtn == nil || zoomBtn == nil) return;

    NSView *tb = closeBtn.superview;
    NSView *tbc = tb.superview;
    NSView *theme = tbc.superview;
    if (tb == nil || tbc == nil || theme == nil) return;

    [self watchView:tbc slot:&_observedContainer];
    [self watchView:tb slot:&_observedTitlebar];
    [self watchView:closeBtn slot:&_observedCloseBtn];

    CGFloat barH = self.targetHeight;
    if (barH <= 0.0) return;
    CGFloat maxH = theme.bounds.size.height;
    if (maxH > 0.0 && barH > maxH) {
        barH = maxH;
    }

    self.applying = YES;
    @try {
        CGFloat desiredTbcY = theme.isFlipped ? 0.0 : (theme.bounds.size.height - barH);
        NSRect tbcF = tbc.frame;
        if (fabs(tbcF.size.height - barH) > 0.25 || fabs(tbcF.origin.y - desiredTbcY) > 0.25) {
            tbcF.origin.y = desiredTbcY;
            tbcF.size.height = barH;
            tbc.frame = tbcF;
        }

        CGFloat desiredTbY = 0.0;
        NSRect tbF = tb.frame;
        if (fabs(tbF.size.height - barH) > 0.25 || fabs(tbF.origin.y - desiredTbY) > 0.25) {
            tbF.origin.y = desiredTbY;
            tbF.size.height = barH;
            tb.frame = tbF;
        }

        if (!self.hasOffsets) {
            CGFloat mOff = minBtn.frame.origin.x - closeBtn.frame.origin.x;
            CGFloat zOff = zoomBtn.frame.origin.x - closeBtn.frame.origin.x;
            if (mOff > 0.0 && zOff > mOff) {
                self.minOffsetX = mOff;
                self.zoomOffsetX = zOff;
                self.hasOffsets = YES;
            }
        }

        CGFloat desiredCloseX = (barH - closeBtn.frame.size.height) * 0.5;
        if (desiredCloseX < 9.0) desiredCloseX = 9.0;
        if (desiredCloseX > 16.0) desiredCloseX = 16.0;

        NSButton *btns[3] = { closeBtn, minBtn, zoomBtn };
        for (int i = 0; i < 3; i++) {
            NSRect f = btns[i].frame;
            CGFloat newY = (barH - f.size.height) * 0.5;
            CGFloat newX = f.origin.x;
            if (self.hasOffsets) {
                if (i == 0) newX = desiredCloseX;
                else if (i == 1) newX = desiredCloseX + self.minOffsetX;
                else newX = desiredCloseX + self.zoomOffsetX;
            }
            if (fabs(f.origin.y - newY) > 0.25 || fabs(f.origin.x - newX) > 0.25) {
                f.origin.x = newX;
                f.origin.y = newY;
                btns[i].frame = f;
            }
        }
    } @finally {
        self.applying = NO;
    }
}

@end

static NSWindow *moss_titlebar_target_window(void) {
    if (NSApp == nil) return nil;
    NSWindow *target = NSApp.keyWindow ?: NSApp.mainWindow;
    if (target == nil) {
        for (NSWindow *win in [NSApp windows]) {
            if (win.isVisible && [win standardWindowButton:NSWindowCloseButton] != nil) {
                target = win;
                break;
            }
        }
    }
    if (target == nil) {
        for (NSWindow *win in [NSApp windows]) {
            if ([win standardWindowButton:NSWindowCloseButton] != nil) {
                target = win;
                break;
            }
        }
    }
    return target;
}

void moss_set_titlebar_height(double height_pt) {
    @autoreleasepool {
        if (NSApp == nil || height_pt <= 0.0 || !isfinite(height_pt)) return;
        CGFloat clamped = (CGFloat)height_pt;
        if (clamped < 24.0) clamped = 24.0;
        if (clamped > 120.0) clamped = 120.0;

        void (^applyBlock)(void) = ^{
            NSWindow *target = moss_titlebar_target_window();
            if (target == nil) return;

            MossTitlebarAligner *aligner = objc_getAssociatedObject(target, &kMossTitlebarAlignerKey);
            if (aligner == nil) {
                aligner = [[MossTitlebarAligner alloc] initWithWindow:target targetHeight:clamped];
                objc_setAssociatedObject(target, &kMossTitlebarAlignerKey, aligner, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            } else {
                aligner.targetHeight = clamped;
            }
            [aligner apply];
        };

        if ([NSThread isMainThread]) {
            applyBlock();
        } else {
            dispatch_async(dispatch_get_main_queue(), applyBlock);
        }
    }
}

int moss_pasteboard_image_to_file(const char *out_path) {
    @autoreleasepool {
        if (out_path == NULL || out_path[0] == '\0') return 0;
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        if (pb == nil) return 0;

        NSData *pngData = [pb dataForType:NSPasteboardTypePNG];
        if (pngData == nil || pngData.length == 0) {
            NSData *tiffData = [pb dataForType:NSPasteboardTypeTIFF];
            if (tiffData != nil && tiffData.length > 0) {
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiffData];
                if (rep != nil) {
                    pngData = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                }
            }
        }
        if (pngData == nil || pngData.length == 0) {
            NSArray *urls = [pb readObjectsForClasses:@[[NSURL class]] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
            for (NSURL *url in urls) {
                if (!url.isFileURL) continue;
                NSString *ext = url.pathExtension.lowercaseString;
                if ([ext isEqualToString:@"png"] || [ext isEqualToString:@"jpg"] ||
                    [ext isEqualToString:@"jpeg"] || [ext isEqualToString:@"webp"] ||
                    [ext isEqualToString:@"gif"] || [ext isEqualToString:@"tiff"] ||
                    [ext isEqualToString:@"tif"] || [ext isEqualToString:@"bmp"]) {
                    NSImage *img = [[NSImage alloc] initWithContentsOfURL:url];
                    if (img != nil) {
                        NSData *tiff = [img TIFFRepresentation];
                        if (tiff != nil) {
                            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                            if (rep != nil) {
                                pngData = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                            }
                        }
                    }
                    if (pngData != nil && pngData.length > 0) break;
                }
            }
        }
        if (pngData == nil || pngData.length == 0) return 0;

        NSString *dest = [NSString stringWithUTF8String:out_path];
        if (dest == nil) return 0;
        if (![pngData writeToFile:dest atomically:YES]) return 0;
        return (int)pngData.length;
    }
}

int moss_pasteboard_read_html(char *out_buf, int out_cap) {
    @autoreleasepool {
        if (out_buf == NULL || out_cap <= 1) return 0;
        out_buf[0] = '\0';
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        if (pb == nil) return 0;
        NSString *html = [pb stringForType:NSPasteboardTypeHTML];
        if (html == nil || html.length == 0) return 0;
        NSData *utf8 = [html dataUsingEncoding:NSUTF8StringEncoding];
        if (utf8 == nil || utf8.length == 0) return 0;
        NSUInteger maxCopy = (NSUInteger)(out_cap - 1);
        NSUInteger len = utf8.length < maxCopy ? utf8.length : maxCopy;
        const unsigned char *bytes = (const unsigned char *)utf8.bytes;
        if (utf8.length > maxCopy) {
            while (len > 0 && (bytes[len] & 0xC0u) == 0x80u) {
                len--;
            }
        }
        memcpy(out_buf, bytes, len);
        out_buf[len] = '\0';
        return (int)len;
    }
}
