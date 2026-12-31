#include "moss_icon.h"
#include "moss_loading_sprite.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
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

static NSString *s_cached_backdrop_path = nil;
static CGImageSourceRef s_cached_backdrop_src = NULL;

static CGImageSourceRef moss_get_cached_image_source(NSString *nsPath) {
    if (!nsPath) return NULL;
    if (s_cached_backdrop_src != NULL && s_cached_backdrop_path != nil && [s_cached_backdrop_path isEqualToString:nsPath]) {
        return s_cached_backdrop_src;
    }
    if (s_cached_backdrop_src != NULL) {
        CFRelease(s_cached_backdrop_src);
        s_cached_backdrop_src = NULL;
    }
    s_cached_backdrop_path = nil;
    if (![[NSFileManager defaultManager] fileExistsAtPath:nsPath]) return NULL;
    NSURL *url = [NSURL fileURLWithPath:nsPath];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (src) {
        s_cached_backdrop_src = src;
        s_cached_backdrop_path = [nsPath copy];
    }
    return src;
}

void moss_release_backdrop_cache(void) {
    @autoreleasepool {
        if (s_cached_backdrop_src != NULL) {
            CFRelease(s_cached_backdrop_src);
            s_cached_backdrop_src = NULL;
        }
        s_cached_backdrop_path = nil;
    }
}

int moss_probe_backdrop_frames(const char *path) {
    if (path == NULL || path[0] == '\0') return 0;
    @autoreleasepool {
        NSString *nsPath = [NSString stringWithUTF8String:path];
        CGImageSourceRef src = moss_get_cached_image_source(nsPath);
        if (!src) return 0;
        size_t count = CGImageSourceGetCount(src);
        if (count == 0) return 0;
        if (count > 32) count = 32;
        return (int)count;
    }
}

static int moss_extract_frame_delay_ms(CGImageSourceRef src, size_t idx) {
    int delay_ms = 80;
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, idx, NULL);
    if (!props) return delay_ms;
    double secs = 0.0;
    CFDictionaryRef webp = (CFDictionaryRef)CFDictionaryGetValue(props, kCGImagePropertyWebPDictionary);
    if (webp) {
        CFNumberRef n = (CFNumberRef)CFDictionaryGetValue(webp, kCGImagePropertyWebPUnclampedDelayTime);
        if (!n) n = (CFNumberRef)CFDictionaryGetValue(webp, kCGImagePropertyWebPDelayTime);
        if (n) CFNumberGetValue(n, kCFNumberDoubleType, &secs);
    }
    if (secs <= 0.0) {
        CFDictionaryRef gif = (CFDictionaryRef)CFDictionaryGetValue(props, kCGImagePropertyGIFDictionary);
        if (gif) {
            CFNumberRef n = (CFNumberRef)CFDictionaryGetValue(gif, kCGImagePropertyGIFUnclampedDelayTime);
            if (!n) n = (CFNumberRef)CFDictionaryGetValue(gif, kCGImagePropertyGIFDelayTime);
            if (n) CFNumberGetValue(n, kCFNumberDoubleType, &secs);
        }
    }
    if (secs <= 0.0) {
        CFDictionaryRef png = (CFDictionaryRef)CFDictionaryGetValue(props, kCGImagePropertyPNGDictionary);
        if (png) {
            CFNumberRef n = (CFNumberRef)CFDictionaryGetValue(png, kCGImagePropertyAPNGUnclampedDelayTime);
            if (!n) n = (CFNumberRef)CFDictionaryGetValue(png, kCGImagePropertyAPNGDelayTime);
            if (n) CFNumberGetValue(n, kCFNumberDoubleType, &secs);
        }
    }
    CFRelease(props);
    if (secs > 0.001) {
        int ms = (int)(secs * 1000.0 + 0.5);
        if (ms < 33) ms = 33;
        if (ms > 500) ms = 500;
        delay_ms = ms;
    }
    return delay_ms;
}

int moss_load_backdrop_frame_rgba(
    const char *path,
    int frame_idx,
    int dst_w,
    int dst_h,
    int dither,
    unsigned int accent_rgb,
    unsigned int bg_rgb,
    unsigned char *out_rgba,
    int *out_delay_ms
) {
    if (out_delay_ms != NULL) *out_delay_ms = 80;
    if (dst_w <= 0 || dst_h <= 0 || dst_w > 2048 || dst_h > 2048 || out_rgba == NULL) {
        return 0;
    }
    if (path == NULL || path[0] == '\0') {
        return 0;
    }
    @autoreleasepool {
        unsigned char bg_r = (unsigned char)((bg_rgb >> 16) & 0xFFu);
        unsigned char bg_g = (unsigned char)((bg_rgb >> 8) & 0xFFu);
        unsigned char bg_b = (unsigned char)(bg_rgb & 0xFFu);
        (void)accent_rgb;

        NSString *nsPath = [NSString stringWithUTF8String:path];
        CGImageSourceRef src = moss_get_cached_image_source(nsPath);
        if (!src) return 0;
        size_t count = CGImageSourceGetCount(src);
        if (count == 0) return 0;
        size_t idx = (frame_idx < 0) ? 0u : (size_t)frame_idx;
        if (idx >= count) idx = idx % count;
        if (out_delay_ms != NULL) {
            *out_delay_ms = moss_extract_frame_delay_ms(src, idx);
        }
        NSDictionary *decodeOpts = @{
            (id)kCGImageSourceShouldCache: @NO,
            (id)kCGImageSourceShouldCacheImmediately: @NO,
        };
        CGImageRef cg = CGImageSourceCreateImageAtIndex(src, idx, (__bridge CFDictionaryRef)decodeOpts);
        if (!cg) return 0;

        size_t stride = (size_t)dst_w * 4u;
        memset(out_rgba, 0, stride * (size_t)dst_h);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        int loaded_img = 0;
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
        CGImageRelease(cg);
        if (!loaded_img) return 0;

        for (int y = 0; y < dst_h; y++) {
            float ny = ((float)y / (float)dst_h) - 0.5f;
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
                if (dither == 2) {
                    float nx = ((float)x / (float)dst_w) - 0.5f;
                    float dist = sqrtf(nx * nx * 2.0f + ny * ny * 1.8f);
                    float v = dist < 0.48f ? 0.0f : fminf((dist - 0.48f) * 1.05f, 0.65f);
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

int moss_load_backdrop_rgba(
    const char *path,
    int dst_w,
    int dst_h,
    int dither,
    unsigned int accent_rgb,
    unsigned int bg_rgb,
    unsigned char *out_rgba
) {
    return moss_load_backdrop_frame_rgba(path, 0, dst_w, dst_h, dither, accent_rgb, bg_rgb, out_rgba, NULL);
}

static CGImageSourceRef moss_get_loading_sprite_source(void) {
    static CGImageSourceRef s_src = NULL;
    if (s_src == NULL) {
        CFDataRef data = CFDataCreateWithBytesNoCopy(
            kCFAllocatorDefault,
            assets_moss_loading_png,
            (CFIndex)assets_moss_loading_png_len,
            kCFAllocatorNull
        );
        if (data != NULL) {
            s_src = CGImageSourceCreateWithData(data, NULL);
            CFRelease(data);
        }
    }
    return s_src;
}

int moss_probe_loading_sprite_frames(void) {
    @autoreleasepool {
        CGImageSourceRef src = moss_get_loading_sprite_source();
        if (!src) return 0;
        size_t count = CGImageSourceGetCount(src);
        if (count > 16u) count = 16u;
        return (int)count;
    }
}

int moss_load_loading_sprite_frame_rgba(
    int frame_idx,
    int dst_size,
    unsigned char *out_rgba,
    int *out_delay_ms
) {
    if (out_delay_ms != NULL) *out_delay_ms = 260;
    if (dst_size <= 0 || dst_size > 256 || out_rgba == NULL) return 0;
    @autoreleasepool {
        CGImageSourceRef src = moss_get_loading_sprite_source();
        if (!src) return 0;
        size_t count = CGImageSourceGetCount(src);
        if (count == 0u) return 0;
        size_t idx = (frame_idx < 0) ? 0u : ((size_t)frame_idx % count);

        if (out_delay_ms != NULL) {
            CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(src, idx, NULL);
            if (props != NULL) {
                CFDictionaryRef pngDict = (CFDictionaryRef)CFDictionaryGetValue(props, kCGImagePropertyPNGDictionary);
                double secs = 0.26;
                if (pngDict != NULL) {
                    CFNumberRef unclamped = (CFNumberRef)CFDictionaryGetValue(pngDict, kCGImagePropertyAPNGUnclampedDelayTime);
                    CFNumberRef clamped = (CFNumberRef)CFDictionaryGetValue(pngDict, kCGImagePropertyAPNGDelayTime);
                    if (unclamped != NULL) CFNumberGetValue(unclamped, kCFNumberDoubleType, &secs);
                    else if (clamped != NULL) CFNumberGetValue(clamped, kCFNumberDoubleType, &secs);
                }
                CFRelease(props);
                int ms = (int)(secs * 1000.0 + 0.5);
                if (ms < 60) ms = 260;
                if (ms > 2000) ms = 2000;
                *out_delay_ms = ms;
            }
        }

        NSDictionary *decodeOpts = @{
            (id)kCGImageSourceShouldCache: @NO,
            (id)kCGImageSourceShouldCacheImmediately: @NO,
        };
        CGImageRef cg = CGImageSourceCreateImageAtIndex(src, idx, (__bridge CFDictionaryRef)decodeOpts);
        if (!cg) return 0;

        size_t stride = (size_t)dst_size * 4u;
        memset(out_rgba, 0, stride * (size_t)dst_size);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (!cs) {
            CGImageRelease(cg);
            return 0;
        }
        CGContextRef ctx = CGBitmapContextCreate(
            out_rgba,
            (size_t)dst_size,
            (size_t)dst_size,
            8,
            stride,
            cs,
            (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (CGBitmapInfo)kCGBitmapByteOrder32Big
        );
        CGColorSpaceRelease(cs);
        if (!ctx) {
            CGImageRelease(cg);
            return 0;
        }
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, (CGFloat)dst_size, (CGFloat)dst_size), cg);
        CGContextRelease(ctx);
        CGImageRelease(cg);

        // Unpremultiply to straight alpha for ui.WindowHost.upload_image
        for (int i = 0; i < dst_size * dst_size; i++) {
            unsigned char *px = out_rgba + (size_t)i * 4u;
            unsigned int a = px[3];
            if (a > 0u && a < 255u) {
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
