#define _DARWIN_C_SOURCE

#include "moss_webview.h"

#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include <math.h>
#include <string.h>

static char kMossWebViewKey;
static char kMossWebViewThemeCssKey;
static char kMossWebViewIsLightKey;

@interface MossWebViewHost : NSObject <WKNavigationDelegate, WKUIDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, copy) NSString *themeCss;
@property (nonatomic, assign) BOOL isLight;
@property (nonatomic, assign) BOOL lastVisible;
@property (nonatomic, assign) NSRect lastFrame;
- (void)applyThemeCssNow;
@end

@implementation MossWebViewHost

- (void)applyThemeCssNow {
    if (self.webView == nil) return;
    NSString *css = self.themeCss ?: @"";
    NSData *cssJsonData = [NSJSONSerialization dataWithJSONObject:@[css] options:0 error:nil];
    if (cssJsonData == nil) return;
    NSString *cssArr = [[NSString alloc] initWithData:cssJsonData encoding:NSUTF8StringEncoding];
    if (cssArr == nil || cssArr.length < 2) return;
    NSString *cssLit = [cssArr substringWithRange:NSMakeRange(1, cssArr.length - 2)];
    NSString *modeStr = self.isLight ? @"light" : @"dark";
    NSString *js = [NSString stringWithFormat:
        @"(function(){"
         "var css=%@;"
         "var id='__moss_theme_vars';"
         "var el=document.getElementById(id);"
         "if(!el){el=document.createElement('style');el.id=id;(document.head||document.documentElement).appendChild(el);}"
         "el.textContent=css;"
         "var root=document.documentElement;"
         "if(root){root.classList.toggle('light', %@);root.classList.toggle('dark', %@);root.style.colorScheme='%@';}"
         "try{window.dispatchEvent(new CustomEvent('themechange',{detail:{mode:'%@'}}));}catch(e){}"
         "})();",
        cssLit,
        self.isLight ? @"true" : @"false",
        self.isLight ? @"false" : @"true",
        modeStr,
        modeStr];
    [self.webView evaluateJavaScript:js completionHandler:nil];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    (void)webView;
    (void)navigation;
    [self applyThemeCssNow];
}

- (WKWebView *)webView:(WKWebView *)webView
    createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
               forNavigationAction:(WKNavigationAction *)navigationAction
                    windowFeatures:(WKWindowFeatures *)windowFeatures {
    (void)configuration;
    (void)windowFeatures;
    // Open target="_blank" links in the same preview pane so prototyping flows stay inside Moss.
    if (navigationAction.targetFrame == nil && navigationAction.request.URL != nil) {
        [webView loadRequest:navigationAction.request];
    }
    return nil;
}

@end

static NSWindow *moss_wv_target_window(void) {
    if (NSApp == nil) return nil;
    NSWindow *target = NSApp.keyWindow ?: NSApp.mainWindow;
    if (target == nil) {
        for (NSWindow *win in [NSApp windows]) {
            if (win.isVisible && win.contentView != nil) {
                target = win;
                break;
            }
        }
    }
    if (target == nil) {
        for (NSWindow *win in [NSApp windows]) {
            if (win.contentView != nil) {
                target = win;
                break;
            }
        }
    }
    return target;
}

static MossWebViewHost *moss_wv_ensure_host(BOOL createIfMissing) {
    NSWindow *win = moss_wv_target_window();
    if (win == nil || win.contentView == nil) return nil;
    MossWebViewHost *host = objc_getAssociatedObject(win, &kMossWebViewKey);
    if (host != nil || !createIfMissing) return host;

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = NO;
    @try {
        [cfg.preferences setValue:@YES forKey:@"developerExtrasEnabled"];
    } @catch (NSException *ex) {
        (void)ex;
    }

    WKWebView *wv = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:cfg];
    wv.hidden = YES;
    wv.allowsBackForwardNavigationGestures = YES;
    @try {
        [wv setValue:@NO forKey:@"drawsBackground"];
    } @catch (NSException *ex) {
        (void)ex;
    }

    host = [[MossWebViewHost alloc] init];
    host.webView = wv;
    host.themeCss = objc_getAssociatedObject(win, &kMossWebViewThemeCssKey) ?: @"";
    NSNumber *lightNum = objc_getAssociatedObject(win, &kMossWebViewIsLightKey);
    host.isLight = lightNum != nil ? lightNum.boolValue : NO;
    host.lastVisible = NO;
    host.lastFrame = NSZeroRect;
    wv.navigationDelegate = host;
    wv.UIDelegate = host;

    [win.contentView addSubview:wv];
    objc_setAssociatedObject(win, &kMossWebViewKey, host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return host;
}

static void moss_wv_run_main(dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

void moss_webview_sync(int visible, double x, double y, double w, double h) {
    @autoreleasepool {
        if (NSApp == nil) return;
        moss_wv_run_main(^{
            BOOL wantVis = (visible != 0) && isfinite(x) && isfinite(y) && isfinite(w) && isfinite(h) && w >= 20.0 && h >= 20.0;
            MossWebViewHost *host = moss_wv_ensure_host(wantVis);
            if (host == nil || host.webView == nil) return;
            NSView *cv = host.webView.superview;
            if (cv == nil) return;

            if (!wantVis) {
                if (host.lastVisible || !host.webView.hidden) {
                    host.webView.hidden = YES;
                    host.lastVisible = NO;
                    NSWindow *win = cv.window;
                    if (win != nil && [win.firstResponder isKindOfClass:[NSView class]]) {
                        NSView *fr = (NSView *)win.firstResponder;
                        if (fr == host.webView || [fr isDescendantOf:host.webView]) {
                            [win makeFirstResponder:cv];
                        }
                    }
                }
                return;
            }

            CGFloat appkitY = cv.isFlipped ? (CGFloat)y : (cv.bounds.size.height - (CGFloat)(y + h));
            NSRect targetFrame = NSMakeRect(floor((CGFloat)x), floor(appkitY), floor((CGFloat)w), floor((CGFloat)h));
            if (!NSEqualRects(host.lastFrame, targetFrame)) {
                host.webView.frame = targetFrame;
                host.lastFrame = targetFrame;
            }
            if (!host.lastVisible || host.webView.hidden) {
                host.webView.hidden = NO;
                host.lastVisible = YES;
            }
        });
    }
}

int moss_webview_load_url(const char *url) {
    if (url == NULL || url[0] == '\0') return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        NSString *raw = [[NSString stringWithUTF8String:url] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (raw == nil || raw.length == 0) return 0;

        __block int ok = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(YES);
            if (host == nil || host.webView == nil) return;

            NSString *norm = raw;
            if ([norm hasPrefix:@"/"]) {
                NSURL *fileUrl = [NSURL fileURLWithPath:norm];
                NSURL *readDir = [fileUrl URLByDeletingLastPathComponent];
                if (fileUrl != nil) {
                    [host.webView loadFileURL:fileUrl allowingReadAccessToURL:(readDir ?: fileUrl)];
                    ok = 1;
                }
                return;
            }
            if ([norm hasPrefix:@"file://"]) {
                NSURL *fileUrl = [NSURL URLWithString:norm];
                if (fileUrl == nil) {
                    NSString *stripped = [norm substringFromIndex:7];
                    fileUrl = [NSURL fileURLWithPath:stripped];
                }
                if (fileUrl != nil && fileUrl.isFileURL) {
                    NSURL *readDir = [fileUrl URLByDeletingLastPathComponent];
                    [host.webView loadFileURL:fileUrl allowingReadAccessToURL:(readDir ?: fileUrl)];
                    ok = 1;
                }
                return;
            }
            if (![norm hasPrefix:@"http://"] && ![norm hasPrefix:@"https://"]) {
                norm = [@"http://" stringByAppendingString:norm];
            }
            NSURL *nsUrl = [NSURL URLWithString:norm];
            if (nsUrl == nil) return;
            NSString *scheme = nsUrl.scheme.lowercaseString;
            if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return;
            NSURLRequest *req = [NSURLRequest requestWithURL:nsUrl];
            [host.webView loadRequest:req];
            ok = 1;
        });
        return ok;
    }
}

int moss_webview_load_html(const char *html, const char *base_dir, const char *theme_css) {
    if (html == NULL) return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        NSString *rawHtml = [NSString stringWithUTF8String:html];
        if (rawHtml == nil) return 0;
        NSString *cssStr = (theme_css != NULL) ? [NSString stringWithUTF8String:theme_css] : nil;
        NSString *baseDirStr = (base_dir != NULL && base_dir[0] != '\0') ? [NSString stringWithUTF8String:base_dir] : nil;

        __block int ok = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(YES);
            if (host == nil || host.webView == nil) return;
            if (cssStr != nil && cssStr.length > 0) {
                host.themeCss = cssStr;
            }
            NSString *effectiveCss = host.themeCss ?: @"";
            NSString *styleTag = [NSString stringWithFormat:
                @"<style id=\"__moss_theme_vars\">%@\n"
                 "html,body{margin:0;padding:0;background:var(--background,#0f1210);color:var(--foreground,#e6ece7);"
                 "font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text',system-ui,sans-serif;-webkit-font-smoothing:antialiased;}\n"
                 "</style>",
                effectiveCss];

            NSString *doc = rawHtml;
            NSString *lo = rawHtml.lowercaseString;
            if ([lo containsString:@"<html"] || [lo containsString:@"<!doctype"]) {
                NSRange headRange = [lo rangeOfString:@"<head>"];
                if (headRange.location != NSNotFound) {
                    NSUInteger ins = headRange.location + headRange.length;
                    doc = [NSString stringWithFormat:@"%@%@%@",
                        [rawHtml substringToIndex:ins],
                        styleTag,
                        [rawHtml substringFromIndex:ins]];
                } else {
                    doc = [styleTag stringByAppendingString:rawHtml];
                }
            } else {
                doc = [NSString stringWithFormat:
                    @"<!DOCTYPE html><html class=\"%@\"><head><meta charset=\"utf-8\">"
                     "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">%@</head>"
                     "<body style=\"padding:16px;\">%@</body></html>",
                    host.isLight ? @"light" : @"dark",
                    styleTag,
                    rawHtml];
            }
            NSURL *baseUrl = (baseDirStr != nil) ? [NSURL fileURLWithPath:baseDirStr isDirectory:YES] : nil;
            [host.webView loadHTMLString:doc baseURL:baseUrl];
            ok = 1;
        });
        return ok;
    }
}

void moss_webview_set_theme_css(const char *theme_css, int is_light) {
    @autoreleasepool {
        if (NSApp == nil) return;
        NSString *cssStr = (theme_css != NULL) ? [NSString stringWithUTF8String:theme_css] : @"";
        moss_wv_run_main(^{
            NSWindow *win = moss_wv_target_window();
            if (win != nil) {
                objc_setAssociatedObject(win, &kMossWebViewThemeCssKey, cssStr ?: @"", OBJC_ASSOCIATION_COPY_NONATOMIC);
                objc_setAssociatedObject(win, &kMossWebViewIsLightKey, @(is_light != 0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil) return;
            host.themeCss = cssStr ?: @"";
            host.isLight = (is_light != 0);
            [host applyThemeCssNow];
        });
    }
}

void moss_webview_reload(void) {
    @autoreleasepool {
        if (NSApp == nil) return;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host != nil && host.webView != nil) {
                [host.webView reload];
            }
        });
    }
}

void moss_webview_go_back(void) {
    @autoreleasepool {
        if (NSApp == nil) return;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host != nil && host.webView != nil && host.webView.canGoBack) {
                [host.webView goBack];
            }
        });
    }
}

void moss_webview_go_forward(void) {
    @autoreleasepool {
        if (NSApp == nil) return;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host != nil && host.webView != nil && host.webView.canGoForward) {
                [host.webView goForward];
            }
        });
    }
}

int moss_webview_current_url(char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) out_buf[0] = '\0';
    if (out_buf == NULL || out_cap <= 1) return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        __block int written = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.webView == nil || host.webView.URL == nil) return;
            NSString *u = host.webView.URL.absoluteString;
            if (u == nil || [u isEqualToString:@"about:blank"]) return;
            const char *utf8 = [u UTF8String];
            if (utf8 == NULL) return;
            size_t len = strlen(utf8);
            if (len == 0 || len >= (size_t)out_cap) return;
            memcpy(out_buf, utf8, len + 1);
            written = (int)len;
        });
        return written;
    }
}

int moss_webview_nav_state(void) {
    @autoreleasepool {
        if (NSApp == nil) return 0;
        __block int mask = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.webView == nil) return;
            if (host.webView.canGoBack) mask |= 1;
            if (host.webView.canGoForward) mask |= 2;
            if (host.webView.isLoading) mask |= 4;
        });
        return mask;
    }
}

void moss_webview_resign_focus(void) {
    @autoreleasepool {
        if (NSApp == nil) return;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.webView == nil) return;
            NSView *cv = host.webView.superview;
            NSWindow *win = cv.window;
            if (win != nil && [win.firstResponder isKindOfClass:[NSView class]]) {
                NSView *fr = (NSView *)win.firstResponder;
                if (fr == host.webView || [fr isDescendantOf:host.webView]) {
                    [win makeFirstResponder:cv];
                }
            }
        });
    }
}
