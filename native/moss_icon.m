#include "moss_icon.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#include <math.h>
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
    /* 38 */ "brand-cursor",
    /* 39 */ "brand-opencode",
    /* 40 */ "inbox",
    /* 41 */ "star",
    /* 42 */ "bolt",
    /* 43 */ "split",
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

int moss_load_backdrop_rgba(
    const char *path,
    int dst_w,
    int dst_h,
    int dither,
    unsigned int accent_rgb,
    unsigned int bg_rgb,
    unsigned char *out_rgba
) {
    if (dst_w <= 0 || dst_h <= 0 || dst_w > 2048 || dst_h > 2048 || out_rgba == NULL) {
        return 0;
    }
    @autoreleasepool {
        unsigned char bg_r = (unsigned char)((bg_rgb >> 16) & 0xFFu);
        unsigned char bg_g = (unsigned char)((bg_rgb >> 8) & 0xFFu);
        unsigned char bg_b = (unsigned char)(bg_rgb & 0xFFu);
        unsigned char ac_r = (unsigned char)((accent_rgb >> 16) & 0xFFu);
        unsigned char ac_g = (unsigned char)((accent_rgb >> 8) & 0xFFu);
        unsigned char ac_b = (unsigned char)(accent_rgb & 0xFFu);

        int loaded_img = 0;
        if (path != NULL && path[0] != '\0') {
            NSString *nsPath = [NSString stringWithUTF8String:path];
            if (nsPath && [[NSFileManager defaultManager] fileExistsAtPath:nsPath]) {
                NSImage *img = [[NSImage alloc] initWithContentsOfFile:nsPath];
                CGImageRef cg = img ? [img CGImageForProposedRect:NULL context:nil hints:nil] : NULL;
                if (cg) {
                    size_t stride = (size_t)dst_w * 4u;
                    memset(out_rgba, 0, stride * (size_t)dst_h);
                    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                    if (cs) {
                        CGContextRef ctx = CGBitmapContextCreate(
                            out_rgba,
                            (size_t)dst_w,
                            (size_t)dst_h,
                            8,
                            stride,
                            cs,
                            (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big
                        );
                        CGColorSpaceRelease(cs);
                        if (ctx) {
                            CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
                            CGFloat sw = (CGFloat)CGImageGetWidth(cg);
                            CGFloat sh = (CGFloat)CGImageGetHeight(cg);
                            CGFloat dw = (CGFloat)dst_w;
                            CGFloat dh = (CGFloat)dst_h;
                            CGFloat scale = (sw > 0 && sh > 0) ? fmax(dw / sw, dh / sh) : 1.0;
                            CGFloat rw = sw * scale;
                            CGFloat rh = sh * scale;
                            CGFloat rx = (dw - rw) * 0.5;
                            CGFloat ry = (dh - rh) * 0.5;
                            CGContextDrawImage(ctx, CGRectMake(rx, ry, rw, rh), cg);
                            CGContextRelease(ctx);
                            loaded_img = 1;
                        }
                    }
                }
            }
        }

        static const unsigned char kBayer4[4][4] = {
            { 0,  8,  2, 10},
            {12,  4, 14,  6},
            { 3, 11,  1,  9},
            {15,  7, 13,  5}
        };

        if (!loaded_img) {
            if (dither != 1) return 0;
            // Synthesize a subtle organic Bayer halftone canopy wave in the theme's accent.
            for (int y = 0; y < dst_h; y++) {
                float ny = (float)y / (float)dst_h;
                int by = (y / 2) & 3;
                float top_fade = ny < 0.22f ? (ny / 0.22f) : 1.0f;
                float bot_fade = ny > 0.85f ? ((1.0f - ny) / 0.15f) : 1.0f;
                for (int x = 0; x < dst_w; x++) {
                    float nx = (float)x / (float)dst_w;
                    float dx = (nx - 0.5f) * 1.6f;
                    float dy = (ny - 0.44f) * 1.4f;
                    float radial = expf(-(dx * dx + dy * dy) * 1.35f);
                    float w1 = sinf(nx * 9.0f + ny * 4.5f) * 0.5f + 0.5f;
                    float w2 = cosf(nx * 5.2f - ny * 8.1f + 1.1f) * 0.5f + 0.5f;
                    float lum = radial * (0.45f + 0.35f * w1 + 0.20f * w2) * top_fade * bot_fade * 0.55f;
                    float thr = ((float)kBayer4[by][(x / 2) & 3] + 0.5f) / 16.0f;
                    unsigned char *px = out_rgba + ((size_t)y * (size_t)dst_w + (size_t)x) * 4u;
                    if (lum > thr + 0.20f) {
                        px[0] = (unsigned char)((bg_r * 3 + ac_r * 2) / 5);
                        px[1] = (unsigned char)((bg_g * 3 + ac_g * 2) / 5);
                        px[2] = (unsigned char)((bg_b * 3 + ac_b * 2) / 5);
                    } else if (lum > thr) {
                        px[0] = (unsigned char)((bg_r * 4 + ac_r) / 5);
                        px[1] = (unsigned char)((bg_g * 4 + ac_g) / 5);
                        px[2] = (unsigned char)((bg_b * 4 + ac_b) / 5);
                    } else {
                        px[0] = bg_r;
                        px[1] = bg_g;
                        px[2] = bg_b;
                    }
                    px[3] = 255u;
                }
            }
            return 1;
        }

        // Post-process decoded wallpaper: unpremultiply + optional halftone or soft edge vignette.
        for (int y = 0; y < dst_h; y++) {
            float ny = ((float)y / (float)dst_h) - 0.5f;
            int by = (y / 2) & 3;
            for (int x = 0; x < dst_w; x++) {
                unsigned char *px = out_rgba + ((size_t)y * (size_t)dst_w + (size_t)x) * 4u;
                unsigned int a = px[3];
                if (a > 0 && a < 255) {
                    unsigned int r = ((unsigned int)px[0] * 255u + (a / 2u)) / a;
                    unsigned int g = ((unsigned int)px[1] * 255u + (a / 2u)) / a;
                    unsigned int b = ((unsigned int)px[2] * 255u + (a / 2u)) / a;
                    px[0] = (unsigned char)(r > 255u ? 255u : r);
                    px[1] = (unsigned char)(g > 255u ? 255u : g);
                    px[2] = (unsigned char)(b > 255u ? 255u : b);
                }
                if (dither == 1) {
                    float lum = (0.299f * px[0] + 0.587f * px[1] + 0.114f * px[2]) / 255.0f;
                    float thr = ((float)kBayer4[by][(x / 2) & 3] + 0.5f) / 16.0f;
                    if (lum > thr + 0.28f) {
                        px[0] = (unsigned char)((bg_r * 2 + ac_r * 3) / 5);
                        px[1] = (unsigned char)((bg_g * 2 + ac_g * 3) / 5);
                        px[2] = (unsigned char)((bg_b * 2 + ac_b * 3) / 5);
                    } else if (lum > thr) {
                        px[0] = (unsigned char)((bg_r * 3 + ac_r) / 4);
                        px[1] = (unsigned char)((bg_g * 3 + ac_g) / 4);
                        px[2] = (unsigned char)((bg_b * 3 + ac_b) / 4);
                    } else {
                        px[0] = bg_r;
                        px[1] = bg_g;
                        px[2] = bg_b;
                    }
                } else if (dither == 2) {
                    // Subtle radial edge vignette toward theme bg_rgb.
                    float nx = ((float)x / (float)dst_w) - 0.5f;
                    float dist = sqrtf(nx * nx * 2.2f + ny * ny * 2.0f);
                    float v = dist < 0.45f ? 0.0f : fminf((dist - 0.45f) * 1.15f, 0.72f);
                    float inv = 1.0f - v;
                    px[0] = (unsigned char)(px[0] * inv + bg_r * v);
                    px[1] = (unsigned char)(px[1] * inv + bg_g * v);
                    px[2] = (unsigned char)(px[2] * inv + bg_b * v);
                }
                px[3] = 255u;
            }
        }
        return 1;
    }
}
