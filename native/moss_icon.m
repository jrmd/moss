#include "moss_icon.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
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
