#include "moss_icon.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stdlib.h>
#include <string.h>

void moss_set_dock_icon(const char *path) {
    if (path == NULL || path[0] == '\0') return;
    @autoreleasepool {
        NSString *nsPath = [NSString stringWithUTF8String:path];
        if (!nsPath || ![[NSFileManager defaultManager] fileExistsAtPath:nsPath]) {
            return;
        }
        NSImage *img = [[NSImage alloc] initWithContentsOfFile:nsPath];
        if (!img) return;
        if ([NSThread isMainThread]) {
            if (NSApp != nil) {
                [NSApp setApplicationIconImage:img];
            }
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (NSApp != nil) {
                    [NSApp setApplicationIconImage:img];
                }
            });
        }
    }
}

int moss_load_icon_rgba(const char *path, int size, unsigned char *out_rgba) {
    if (size <= 0 || size > 1024 || out_rgba == NULL) return 0;
    @autoreleasepool {
        NSImage *img = nil;
        if (path != NULL && path[0] != '\0') {
            NSString *nsPath = [NSString stringWithUTF8String:path];
            if (nsPath && [[NSFileManager defaultManager] fileExistsAtPath:nsPath]) {
                img = [[NSImage alloc] initWithContentsOfFile:nsPath];
            }
        }
        if (!img) {
            NSString *resPath = [[NSBundle mainBundle] pathForResource:@"moss" ofType:@"icns"];
            if (resPath && [[NSFileManager defaultManager] fileExistsAtPath:resPath]) {
                img = [[NSImage alloc] initWithContentsOfFile:resPath];
            }
        }
        if (!img && NSApp != nil) {
            img = [NSApp applicationIconImage];
        }
        if (!img) return 0;

        CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil];
        if (!cg) return 0;

        size_t stride = (size_t)size * 4;
        memset(out_rgba, 0, stride * (size_t)size);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) return 0;

        CGContextRef ctx = CGBitmapContextCreate(
            out_rgba,
            (size_t)size,
            (size_t)size,
            8,
            stride,
            cs,
            (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big
        );
        CGColorSpaceRelease(cs);
        if (!ctx) return 0;

        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        // Zoom slightly past macOS icon grid margin (100px/1024px) while keeping AA edge room.
        CGFloat zoom = 1024.0 / 844.0;
        CGFloat draw_sz = (CGFloat)size * zoom;
        CGFloat offset = ((CGFloat)size - draw_sz) * 0.5;
        CGContextDrawImage(ctx, CGRectMake(offset, offset, draw_sz, draw_sz), cg);
        CGContextRelease(ctx);

        // Convert premultiplied RGBA8 -> straight-alpha sRGB RGBA8 for `ui.Window.upload_image`.
        size_t total = (size_t)size * (size_t)size;
        for (size_t i = 0; i < total; i++) {
            unsigned char *px = out_rgba + i * 4;
            unsigned int a = px[3];
            if (a > 0 && a < 255) {
                unsigned int r = ((unsigned int)px[0] * 255u + (a / 2u)) / a;
                unsigned int g = ((unsigned int)px[1] * 255u + (a / 2u)) / a;
                unsigned int b = ((unsigned int)px[2] * 255u + (a / 2u)) / a;
                px[0] = (unsigned char)(r > 255u ? 255u : r);
                px[1] = (unsigned char)(g > 255u ? 255u : g);
                px[2] = (unsigned char)(b > 255u ? 255u : b);
            }
        }
        return 1;
    }
}

static const char *const kMossAtlasIcons[] = {
    /*  0 */ "search",
    /*  1 */ "settings",
    /*  2 */ "sidebar",
    /*  3 */ "chat",
    /*  4 */ "close",
    /*  5 */ "plus",
    /*  6 */ "minus",
    /*  7 */ "check",
    /*  8 */ "chevron-right",
    /*  9 */ "chevron-down",
    /* 10 */ "chevron-selector",
    /* 11 */ "arrow-up",
    /* 12 */ "arrow-down",
    /* 13 */ "undo",
    /* 14 */ "git-branch",
    /* 15 */ "maximize",
    /* 16 */ "folder",
    /* 17 */ "folder-open",
    /* 18 */ "file-blood",
    /* 19 */ "file-doc",
    /* 20 */ "code",
    /* 21 */ "terminal",
    /* 22 */ "palette",
    /* 23 */ "sliders",
    /* 24 */ "keyboard",
    /* 25 */ "agent",
    /* 26 */ "plug",
    /* 27 */ "history",
    /* 28 */ "warning",
    /* 29 */ "paperclip",
    /* 30 */ "trash",
    /* 31 */ "play",
    /* 32 */ "stop",
    /* 33 */ "copy",
    /* 34 */ "brand-claude",
    /* 35 */ "brand-openai",
    /* 36 */ "brand-gemini",
    /* 37 */ "brand-mistral",
};

static NSString *moss_resolve_icons_dir(const char *hint) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (hint != NULL && hint[0] != '\0') {
        NSString *nsHint = [NSString stringWithUTF8String:hint];
        if (nsHint && [fm fileExistsAtPath:nsHint isDirectory:&isDir] && isDir) {
            return nsHint;
        }
    }
    NSString *resPath = [[NSBundle mainBundle] resourcePath];
    if (resPath) {
        NSString *bundled = [resPath stringByAppendingPathComponent:@"icons"];
        if ([fm fileExistsAtPath:bundled isDirectory:&isDir] && isDir) {
            return bundled;
        }
    }
    NSString *exePath = [[NSBundle mainBundle] executablePath];
    if (exePath) {
        NSString *exeDir = [exePath stringByDeletingLastPathComponent];
        NSString *sibling = [exeDir stringByAppendingPathComponent:@"design/icons"];
        if ([fm fileExistsAtPath:sibling isDirectory:&isDir] && isDir) {
            return sibling;
        }
    }
    NSString *cwdIcons = [[fm currentDirectoryPath] stringByAppendingPathComponent:@"design/icons"];
    if ([fm fileExistsAtPath:cwdIcons isDirectory:&isDir] && isDir) {
        return cwdIcons;
    }
    return nil;
}

int moss_load_svg_atlas_rgba(
    const char *icons_dir,
    int cell_size,
    int cols,
    int rows,
    unsigned char *out_rgba,
    unsigned long long *out_mask
) {
    if (out_mask != NULL) *out_mask = 0ULL;
    if (cell_size <= 0 || cell_size > 256 || cols <= 0 || rows <= 0 || out_rgba == NULL) {
        return 0;
    }
    @autoreleasepool {
        NSString *dir = moss_resolve_icons_dir(icons_dir);
        if (!dir) return 0;

        int atlas_w = cols * cell_size;
        int atlas_h = rows * cell_size;
        size_t atlas_stride = (size_t)atlas_w * 4u;
        memset(out_rgba, 0, atlas_stride * (size_t)atlas_h);

        size_t cell_stride = (size_t)cell_size * 4u;
        unsigned char *cell = (unsigned char *)malloc(cell_stride * (size_t)cell_size);
        if (!cell) return 0;

        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) {
            free(cell);
            return 0;
        }

        int total_slots = cols * rows;
        int icon_count = (int)(sizeof(kMossAtlasIcons) / sizeof(kMossAtlasIcons[0]));
        if (icon_count > total_slots) icon_count = total_slots;
        if (icon_count > 64) icon_count = 64;

        int loaded = 0;
        unsigned long long mask = 0ULL;
        NSFileManager *fm = [NSFileManager defaultManager];

        for (int i = 0; i < icon_count; i++) {
            NSString *file = [NSString stringWithFormat:@"%s.svg", kMossAtlasIcons[i]];
            NSString *full = [dir stringByAppendingPathComponent:file];
            if (![fm fileExistsAtPath:full]) continue;

            NSImage *img = [[NSImage alloc] initWithContentsOfFile:full];
            if (!img) continue;

            memset(cell, 0, cell_stride * (size_t)cell_size);
            CGContextRef ctx = CGBitmapContextCreate(
                cell,
                (size_t)cell_size,
                (size_t)cell_size,
                8,
                cell_stride,
                cs,
                (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big
            );
            if (!ctx) continue;

            CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
            [NSGraphicsContext saveGraphicsState];
            [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO]];
            [img drawInRect:NSMakeRect(0, 0, (CGFloat)cell_size, (CGFloat)cell_size)
                   fromRect:NSZeroRect
                  operation:NSCompositingOperationSourceOver
                   fraction:1.0];
            [NSGraphicsContext restoreGraphicsState];
            CGContextRelease(ctx);

            int col = i % cols;
            int row = i / cols;
            int dst_x0 = col * cell_size;
            int dst_y0 = row * cell_size;
            int nonzero = 0;
            for (int y = 0; y < cell_size; y++) {
                const unsigned char *src_row = cell + (size_t)y * cell_stride;
                unsigned char *dst_row = out_rgba + (size_t)(dst_y0 + y) * atlas_stride + (size_t)dst_x0 * 4u;
                for (int x = 0; x < cell_size; x++) {
                    unsigned char a = src_row[x * 4 + 3];
                    if (a > 0) {
                        nonzero = 1;
                        dst_row[x * 4 + 0] = 255u;
                        dst_row[x * 4 + 1] = 255u;
                        dst_row[x * 4 + 2] = 255u;
                        dst_row[x * 4 + 3] = a;
                    }
                }
            }
            if (nonzero) {
                mask |= (1ULL << i);
                loaded++;
            }
        }

        CGColorSpaceRelease(cs);
        free(cell);
        if (out_mask != NULL) *out_mask = mask;
        return loaded;
    }
}
