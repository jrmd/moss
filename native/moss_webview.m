#define _DARWIN_C_SOURCE

#include "moss_webview.h"

#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>
#include <limits.h>
#include <math.h>
#include <string.h>

static char kMossWebViewKey;
static char kMossWebViewThemeCssKey;
static char kMossWebViewIsLightKey;

static const NSUInteger kMossConsoleBufferCap = 100;
static const NSUInteger kMossBridgeBufferCap = 32;
static const NSUInteger kMossInspectBufferCap = 16;

static const NSUInteger kMossConsoleMaxItemChars = 4608;
static const NSUInteger kMossBridgeMaxItemChars = 32768;
static const NSUInteger kMossInspectMaxItemChars = 16384;

static NSString * const kMossHandlerConsole = @"mossConsole";
static NSString * const kMossHandlerBridge = @"mossBridge";
static NSString * const kMossHandlerInspect = @"mossInspect";

@class MossWebViewHost;

@interface MossWebViewScriptHandler : NSObject <WKScriptMessageHandler>
@property (nonatomic, weak) MossWebViewHost *host;
- (instancetype)initWithHost:(MossWebViewHost *)host;
@end

@interface MossWebViewHost : NSObject <WKNavigationDelegate, WKUIDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, copy) NSString *themeCss;
@property (nonatomic, assign) BOOL isLight;
@property (nonatomic, assign) BOOL lastVisible;
@property (nonatomic, assign) NSRect lastFrame;
@property (nonatomic, assign) BOOL inspectActive;
@property (nonatomic, copy) NSString *inspectToken;
@property (nonatomic, strong) NSURL *allowedFileURL;
@property (nonatomic, strong) NSMutableArray<NSString *> *consoleBuffer;
@property (nonatomic, strong) NSMutableArray<NSString *> *bridgeBuffer;
@property (nonatomic, strong) NSMutableArray<NSString *> *inspectBuffer;
- (void)applyThemeCssNow;
- (void)handleScriptMessage:(WKScriptMessage *)message;
- (void)cleanup;
@end

@implementation MossWebViewScriptHandler

- (instancetype)initWithHost:(MossWebViewHost *)host {
    self = [super init];
    if (self != nil) {
        _host = host;
    }
    return self;
}

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    (void)userContentController;
    [self.host handleScriptMessage:message];
}

@end

static NSString *moss_wv_cap_string(NSString *s, NSUInteger maxChars) {
    if (s == nil) return @"";
    if (maxChars > 0 && s.length > maxChars) {
        return [s substringToIndex:maxChars];
    }
    return s;
}

static NSString *moss_wv_stringify_body_capped(id body, NSUInteger maxChars) {
    if (body == nil || [body isKindOfClass:[NSNull class]]) {
        return @"";
    }
    if ([body isKindOfClass:[NSString class]]) {
        return moss_wv_cap_string((NSString *)body, maxChars);
    }
    if ([NSJSONSerialization isValidJSONObject:body]) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        if (data != nil) {
            NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (json != nil) return moss_wv_cap_string(json, maxChars);
        }
    }
    return moss_wv_cap_string([body description] ?: @"", maxChars);
}

static void moss_wv_push_capped(NSMutableArray<NSString *> *buf, NSString *item, NSUInteger cap) {
    if (buf == nil || item == nil || cap == 0) return;
    while (buf.count >= cap) {
        [buf removeObjectAtIndex:0];
    }
    [buf addObject:item];
}

static int moss_wv_copy_utf8(NSString *str, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) {
        out_buf[0] = '\0';
    }
    if (out_buf == NULL || out_cap <= 1 || str == nil) {
        return 0;
    }
    const char *utf8 = [str UTF8String];
    if (utf8 == NULL) {
        return 0;
    }
    size_t len = strlen(utf8);
    if (len == 0) {
        return 0;
    }
    size_t maxLen = (size_t)(out_cap - 1);
    size_t n = len;
    if (n > maxLen) {
        n = maxLen;
        while (n > 0 && (((unsigned char)utf8[n]) & 0xC0) == 0x80) {
            n--;
        }
    }
    memcpy(out_buf, utf8, n);
    out_buf[n] = '\0';
    return (int)n;
}

static int moss_wv_write_error(NSString *msg, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) {
        out_buf[0] = '\0';
    }
    if (out_buf == NULL || out_cap <= 1) {
        return -1;
    }
    NSString *errStr = [NSString stringWithFormat:@"ERROR: %@", (msg != nil && msg.length > 0) ? msg : @"Unknown error"];
    int len = moss_wv_copy_utf8(errStr, out_buf, out_cap);
    return (len > 0) ? -len : -1;
}

static NSString *moss_wv_bootstrap_script_source(void) {
    return
        @"(function(){"
         "if(window.__mossBridgeInit)return;"
         "window.__mossBridgeInit=true;"
         "function fmt(v){"
           "if(typeof v==='string')return v;"
           "if(v instanceof Error)return v.stack||v.message||String(v);"
           "if(v===null)return 'null';"
           "if(v===undefined)return 'undefined';"
           "if(typeof v==='object'){try{return JSON.stringify(v);}catch(e){return String(v);}}"
           "return String(v);"
         "}"
         "function postConsole(level,msg){"
           "try{"
             "var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mossConsole;"
             "if(h){"
               "var text=String(msg==null?'':msg);"
               "if(text.length>4096)text=text.slice(0,4096)+'...';"
               "h.postMessage(JSON.stringify({level:level,message:text}));"
             "}"
           "}catch(e){}"
         "}"
         "['log','warn','error'].forEach(function(level){"
           "var orig=console[level];"
           "console[level]=function(){"
             "try{"
               "var parts=[];"
               "for(var i=0;i<arguments.length;i++)parts.push(fmt(arguments[i]));"
               "postConsole(level,parts.join(' '));"
             "}catch(e){}"
             "if(typeof orig==='function'){return orig.apply(console,arguments);}"
           "};"
         "});"
         "window.addEventListener('error',function(ev){"
           "try{"
             "var msg=(ev&&ev.message)?ev.message:'Script error';"
             "if(ev&&ev.filename){msg+=' ('+ev.filename+':'+(ev.lineno||0)+':'+(ev.colno||0)+')';}"
             "postConsole('error',msg);"
           "}catch(e){}"
         "});"
         "window.addEventListener('unhandledrejection',function(ev){"
           "try{"
             "var reason=ev?ev.reason:'';"
             "postConsole('error','Unhandled rejection: '+fmt(reason));"
           "}catch(e){}"
         "});"
         "window.moss={"
           "sendPrompt:function(text){"
             "try{"
               "var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mossBridge;"
               "if(h)h.postMessage(JSON.stringify({type:'prompt',text:String(text==null?'':text)}));"
             "}catch(e){}"
           "},"
           "setContext:function(data){"
             "try{"
               "var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mossBridge;"
               "if(h)h.postMessage(JSON.stringify({type:'context',data:data===undefined?null:data}));"
             "}catch(e){}"
           "}"
         "};"
         "})();";
}

static NSString *moss_wv_inspector_enable_script(NSString *token) {
    NSString *tmpl =
        @"(function(){"
         "if(window.__mossInspector&&typeof window.__mossInspector.disable==='function'){window.__mossInspector.disable();}"
         "var root=document.documentElement||document.body;"
         "if(!root)return;"
         "var box=document.createElement('div');"
         "box.id='__moss_inspector_box';"
         "box.style.cssText='pointer-events:none;position:fixed;z-index:2147483647;border:2px solid #7aa2f7;background:rgba(122,162,247,0.14);border-radius:4px;box-sizing:border-box;display:none;left:0;top:0;width:0;height:0;';"
         "var tip=document.createElement('div');"
         "tip.id='__moss_inspector_tip';"
         "tip.style.cssText='pointer-events:none;position:fixed;z-index:2147483647;background:rgba(18,20,26,0.94);color:#e6ece7;font:600 11px/1.3 -apple-system,BlinkMacSystemFont,ui-monospace,SFMono-Regular,Menlo,monospace;padding:3px 7px;border-radius:4px;border:1px solid rgba(122,162,247,0.45);white-space:nowrap;box-shadow:0 4px 12px rgba(0,0,0,0.35);display:none;left:0;top:0;';"
         "root.appendChild(box);"
         "root.appendChild(tip);"
         "var prevCursor=root.style.cursor;"
         "root.style.cursor='crosshair';"
         "var lastEl=null;"
         "function cssEsc(s){"
           "if(window.CSS&&typeof window.CSS.escape==='function')return window.CSS.escape(s);"
           "return String(s).replace(/([^a-zA-Z0-9_-])/g,'\\\\$1');"
         "}"
         "function partFor(el){"
           "var tag=(el.tagName||'div').toLowerCase();"
           "if(el.id)return '#'+cssEsc(el.id);"
           "var cls=[];"
           "if(el.classList&&el.classList.length){"
             "for(var i=0;i<el.classList.length&&cls.length<2;i++){"
               "if(el.classList[i])cls.push('.'+cssEsc(el.classList[i]));"
             "}"
           "}"
           "return tag+cls.join('');"
         "}"
         "function computeSelector(el){"
           "if(!el||el.nodeType!==1)return '';"
           "if(el.id)return '#'+cssEsc(el.id);"
           "var parts=[];"
           "var cur=el;"
           "for(var depth=0;cur&&cur.nodeType===1&&depth<4;depth++){"
             "parts.unshift(partFor(cur));"
             "if(cur.id)break;"
             "var sel=parts.join(' > ');"
             "try{if(document.querySelectorAll(sel).length===1)return sel;}catch(e){}"
             "if(cur===document.body||cur===document.documentElement)break;"
             "cur=cur.parentElement;"
           "}"
           "return parts.join(' > ');"
         "}"
         "function labelFor(el,r){"
           "var out=(el.tagName||'div').toLowerCase();"
           "if(el.id)out+='#'+el.id;"
           "if(el.classList&&el.classList.length){"
             "for(var i=0;i<el.classList.length&&i<2;i++)out+='.'+el.classList[i];"
           "}"
           "return out+' '+Math.round(r.width)+'\\u00d7'+Math.round(r.height);"
         "}"
         "function isOverlay(el){return el===box||el===tip;}"
         "function pickTarget(ev){"
           "var t=ev.target;"
           "if(!t||t.nodeType!==1||isOverlay(t))t=document.elementFromPoint(ev.clientX,ev.clientY);"
           "if(!t||t.nodeType!==1||isOverlay(t))return null;"
           "return t;"
         "}"
         "function onMove(ev){"
           "var el=pickTarget(ev);"
           "if(!el)return;"
           "lastEl=el;"
           "var r=el.getBoundingClientRect();"
           "box.style.display='block';"
           "box.style.left=r.left+'px';"
           "box.style.top=r.top+'px';"
           "box.style.width=r.width+'px';"
           "box.style.height=r.height+'px';"
           "tip.textContent=labelFor(el,r);"
           "tip.style.display='block';"
           "var tw=tip.offsetWidth||120;"
           "var th=tip.offsetHeight||22;"
           "var tx=Math.max(6,Math.min(window.innerWidth-tw-6,r.left));"
           "var ty=r.top-th-6;"
           "if(ty<6)ty=Math.min(window.innerHeight-th-6,r.bottom+6);"
           "tip.style.left=tx+'px';"
           "tip.style.top=ty+'px';"
         "}"
         "function cleanup(){"
           "window.removeEventListener('mousemove',onMove,true);"
           "window.removeEventListener('click',onClick,true);"
           "window.removeEventListener('keydown',onKeyDown,true);"
           "if(box.parentNode)box.parentNode.removeChild(box);"
           "if(tip.parentNode)tip.parentNode.removeChild(tip);"
           "root.style.cursor=prevCursor;"
           "window.__mossInspector=null;"
         "}"
         "function onClick(ev){"
           "ev.preventDefault();"
           "ev.stopPropagation();"
           "ev.stopImmediatePropagation();"
           "var el=pickTarget(ev)||lastEl;"
           "cleanup();"
           "if(!el)return;"
           "try{"
             "var r=el.getBoundingClientRect();"
             "var cs=window.getComputedStyle(el);"
             "var rawText=(el.innerText||el.textContent||'').replace(/\\s+/g,' ').trim();"
             "if(rawText.length>240)rawText=rawText.slice(0,240);"
             "var rawHtml=String(el.outerHTML||'');"
             "if(rawHtml.length>800)rawHtml=rawHtml.slice(0,800);"
             "var payload={"
               "selector:computeSelector(el),"
               "tag:(el.tagName||'').toLowerCase(),"
               "rect:{x:Math.round(r.left),y:Math.round(r.top),width:Math.round(r.width),height:Math.round(r.height)},"
               "text:rawText,"
               "styles:{"
                 "color:cs?cs.color:'',"
                 "backgroundColor:cs?cs.backgroundColor:'',"
                 "fontSize:cs?cs.fontSize:'',"
                 "fontFamily:cs?cs.fontFamily:'',"
                 "display:cs?cs.display:'',"
                 "padding:cs?cs.padding:'',"
                 "margin:cs?cs.margin:''"
               "},"
               "html:rawHtml"
             "};"
             "var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mossInspect;"
             "if(h)h.postMessage(JSON.stringify({__mossInspectToken:'__MOSS_INSPECT_TOKEN__',payload:payload}));"
           "}catch(e){}"
         "}"
         "function onKeyDown(ev){"
           "if(ev&&ev.key==='Escape'){"
             "ev.preventDefault();"
             "ev.stopPropagation();"
             "ev.stopImmediatePropagation();"
             "cleanup();"
             "try{var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mossInspect;if(h)h.postMessage(JSON.stringify({__mossInspectToken:'__MOSS_INSPECT_TOKEN__',payload:{cancelled:true}}));}catch(e){}"
           "}"
         "}"
         "window.addEventListener('mousemove',onMove,true);"
         "window.addEventListener('click',onClick,true);"
         "window.addEventListener('keydown',onKeyDown,true);"
         "window.__mossInspector={disable:cleanup};"
         "})();";
    return [tmpl stringByReplacingOccurrencesOfString:@"__MOSS_INSPECT_TOKEN__" withString:(token ?: @"")];
}

@implementation MossWebViewHost

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _consoleBuffer = [[NSMutableArray alloc] init];
        _bridgeBuffer = [[NSMutableArray alloc] init];
        _inspectBuffer = [[NSMutableArray alloc] init];
    }
    return self;
}

- (void)dealloc {
    if (_webView != nil) {
        WKUserContentController *ucc = _webView.configuration.userContentController;
        [ucc removeScriptMessageHandlerForName:kMossHandlerConsole];
        [ucc removeScriptMessageHandlerForName:kMossHandlerBridge];
        [ucc removeScriptMessageHandlerForName:kMossHandlerInspect contentWorld:[WKContentWorld defaultClientWorld]];
        _webView.navigationDelegate = nil;
        _webView.UIDelegate = nil;
    }
}

- (void)cleanup {
    if (self.webView != nil) {
        WKUserContentController *ucc = self.webView.configuration.userContentController;
        [ucc removeScriptMessageHandlerForName:kMossHandlerConsole];
        [ucc removeScriptMessageHandlerForName:kMossHandlerBridge];
        [ucc removeScriptMessageHandlerForName:kMossHandlerInspect contentWorld:[WKContentWorld defaultClientWorld]];
        [self.webView stopLoading];
        self.webView.navigationDelegate = nil;
        self.webView.UIDelegate = nil;
        NSView *cv = self.webView.superview;
        NSWindow *win = cv.window;
        if (win != nil && [win.firstResponder isKindOfClass:[NSView class]]) {
            NSView *fr = (NSView *)win.firstResponder;
            if (fr == self.webView || [fr isDescendantOf:self.webView]) {
                [win makeFirstResponder:cv];
            }
        }
        [self.webView removeFromSuperview];
        self.webView = nil;
    }
    [self.consoleBuffer removeAllObjects];
    [self.bridgeBuffer removeAllObjects];
    [self.inspectBuffer removeAllObjects];
    self.inspectActive = NO;
    self.inspectToken = nil;
    self.allowedFileURL = nil;
    self.lastVisible = NO;
    self.lastFrame = NSZeroRect;
}

static BOOL moss_wv_is_about_blank(NSURL *url) {
    if (url == nil) return NO;
    NSString *abs = url.absoluteString.lowercaseString;
    return [abs isEqualToString:@"about:blank"] || [abs isEqualToString:@"about:srcdoc"];
}

static BOOL moss_wv_is_local_origin(NSURL *url) {
    if (url == nil) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        NSString *host = url.host.lowercaseString;
        if ([host isEqualToString:@"localhost"]
            || [host isEqualToString:@"127.0.0.1"]
            || [host isEqualToString:@"::1"]
            || [host isEqualToString:@"[::1]"]) {
            return YES;
        }
    }
    return NO;
}

static BOOL moss_wv_is_local_file_url(NSURL *url) {
    if (url == nil || !url.isFileURL) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"file"]) return NO;
    // Reject any host component (e.g. file://attacker.example/...) and authority credentials/port
    // so remote NetFS/SMB resolution cannot be triggered on macOS.
    NSString *host = url.host;
    if (host != nil && host.length > 0) return NO;
    if (url.port != nil || url.user != nil || url.password != nil) return NO;
    return YES;
}

static BOOL moss_wv_is_inspect_origin(NSURL *url) {
    if (url == nil) return NO;
    if (moss_wv_is_local_origin(url) || moss_wv_is_about_blank(url)) return YES;
    return moss_wv_is_local_file_url(url);
}

static BOOL moss_wv_is_navigation_allowed(MossWebViewHost *host, NSURL *url) {
    if (url == nil) return NO;
    if (moss_wv_is_about_blank(url)) return YES;
    if (moss_wv_is_local_origin(url)) return YES;
    if (moss_wv_is_local_file_url(url) && host != nil && moss_wv_is_local_file_url(host.allowedFileURL)) {
        NSString *want = host.allowedFileURL.URLByStandardizingPath.path;
        NSString *got = url.URLByStandardizingPath.path;
        if (want != nil && got != nil && [want isEqualToString:got]) {
            return YES;
        }
    }
    return NO;
}

- (void)handleScriptMessage:(WKScriptMessage *)message {
    if (message == nil || message.name == nil) return;
    if ([message.name isEqualToString:kMossHandlerConsole]) {
        // Restrict console capture to main-frame trusted local loopback/about origins only,
        // and bound each retained entry to prevent memory exhaustion and iframe/untrusted spoofing.
        if (message.frameInfo == nil || !message.frameInfo.isMainFrame || !moss_wv_is_local_origin(message.frameInfo.request.URL)) {
            return;
        }
        if ([message.body isKindOfClass:[NSString class]] && ((NSString *)message.body).length > kMossConsoleMaxItemChars) {
            return;
        }
        NSString *payload = moss_wv_stringify_body_capped(message.body, kMossConsoleMaxItemChars);
        NSData *rawData = [payload dataUsingEncoding:NSUTF8StringEncoding];
        if (rawData == nil || rawData.length == 0) return;
        id parsed = [NSJSONSerialization JSONObjectWithData:rawData options:0 error:nil];
        if (![parsed isKindOfClass:[NSDictionary class]]) return;
        NSDictionary *dict = (NSDictionary *)parsed;
        id levelObj = dict[@"level"];
        id msgObj = dict[@"message"];
        if (![levelObj isKindOfClass:[NSString class]] || ![msgObj isKindOfClass:[NSString class]]) return;
        NSString *level = (NSString *)levelObj;
        if (![level isEqualToString:@"log"] && ![level isEqualToString:@"warn"] && ![level isEqualToString:@"error"]) {
            return;
        }
        NSString *msgText = moss_wv_cap_string((NSString *)msgObj, 4096);
        NSData *cleanData = [NSJSONSerialization dataWithJSONObject:@{@"level": level, @"message": msgText} options:0 error:nil];
        if (cleanData == nil) return;
        NSString *cleanJson = [[NSString alloc] initWithData:cleanData encoding:NSUTF8StringEncoding];
        if (cleanJson == nil) return;
        moss_wv_push_capped(self.consoleBuffer, moss_wv_cap_string(cleanJson, kMossConsoleMaxItemChars), kMossConsoleBufferCap);
    } else if ([message.name isEqualToString:kMossHandlerBridge]) {
        // Restrict two-way `window.moss` bridge to trusted local loopback/about main-frame origins only.
        // Untrusted `file://` pages in opened repositories are excluded.
        if (message.frameInfo == nil || !message.frameInfo.isMainFrame || !moss_wv_is_local_origin(message.frameInfo.request.URL)) {
            return;
        }
        NSString *payload = moss_wv_stringify_body_capped(message.body, kMossBridgeMaxItemChars);
        moss_wv_push_capped(self.bridgeBuffer, payload, kMossBridgeBufferCap);
    } else if ([message.name isEqualToString:kMossHandlerInspect]) {
        // Require isolated client content world (unreachable by page JS), active inspector mode,
        // main-frame inspect origin, and valid per-activation nonce.
        if (message.world != [WKContentWorld defaultClientWorld]) {
            return;
        }
        if (!self.inspectActive || self.inspectToken == nil || self.inspectToken.length == 0) {
            return;
        }
        if (message.frameInfo == nil || !message.frameInfo.isMainFrame || !moss_wv_is_inspect_origin(message.frameInfo.request.URL)) {
            return;
        }
        NSString *payload = moss_wv_stringify_body_capped(message.body, kMossInspectMaxItemChars);
        NSData *rawData = [payload dataUsingEncoding:NSUTF8StringEncoding];
        if (rawData == nil) return;
        id parsed = [NSJSONSerialization JSONObjectWithData:rawData options:0 error:nil];
        if (![parsed isKindOfClass:[NSDictionary class]]) return;
        NSDictionary *dict = (NSDictionary *)parsed;
        id tok = dict[@"__mossInspectToken"];
        id inner = dict[@"payload"];
        if (![tok isKindOfClass:[NSString class]] || ![(NSString *)tok isEqualToString:self.inspectToken]) {
            return;
        }
        if (inner == nil || ![NSJSONSerialization isValidJSONObject:inner]) {
            return;
        }
        NSData *innerData = [NSJSONSerialization dataWithJSONObject:inner options:0 error:nil];
        if (innerData == nil) return;
        NSString *innerJson = [[NSString alloc] initWithData:innerData encoding:NSUTF8StringEncoding];
        if (innerJson == nil) return;
        // Consume single-shot inspect activation so pages cannot push further forged captures.
        self.inspectActive = NO;
        self.inspectToken = nil;
        moss_wv_push_capped(self.inspectBuffer, moss_wv_cap_string(innerJson, kMossInspectMaxItemChars), kMossInspectBufferCap);
    }
}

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

- (void)webView:(WKWebView *)webView didStartProvisionalNavigation:(WKNavigation *)navigation {
    (void)webView;
    (void)navigation;
    self.inspectActive = NO;
    self.inspectToken = nil;
    [self.consoleBuffer removeAllObjects];
    [self.inspectBuffer removeAllObjects];
    [self.bridgeBuffer removeAllObjects];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    (void)webView;
    (void)navigation;
    self.inspectActive = NO;
    self.inspectToken = nil;
    [self.inspectBuffer removeAllObjects];
    [self applyThemeCssNow];
}

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    (void)webView;
    NSURL *url = navigationAction.request.URL;
    if (moss_wv_is_navigation_allowed(self, url)) {
        decisionHandler(WKNavigationActionPolicyAllow);
    } else {
        decisionHandler(WKNavigationActionPolicyCancel);
    }
}

- (WKWebView *)webView:(WKWebView *)webView
    createWebViewWithConfiguration:(WKWebViewConfiguration *)configuration
               forNavigationAction:(WKNavigationAction *)navigationAction
                    windowFeatures:(WKWindowFeatures *)windowFeatures {
    (void)configuration;
    (void)windowFeatures;
    // Only allow target="_blank" / window.open navigations that satisfy the same local confinement policy.
    if (navigationAction.targetFrame == nil && moss_wv_is_navigation_allowed(self, navigationAction.request.URL)) {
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

    host = [[MossWebViewHost alloc] init];

    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = NO;
#ifdef MOSS_WEBVIEW_DEV_EXTRAS
    @try {
        [cfg.preferences setValue:@YES forKey:@"developerExtrasEnabled"];
    } @catch (NSException *ex) {
        (void)ex;
    }
#endif

    WKUserContentController *ucc = cfg.userContentController ?: [[WKUserContentController alloc] init];
    cfg.userContentController = ucc;

    MossWebViewScriptHandler *handler = [[MossWebViewScriptHandler alloc] initWithHost:host];
    [ucc addScriptMessageHandler:handler name:kMossHandlerConsole];
    [ucc addScriptMessageHandler:handler name:kMossHandlerBridge];
    [ucc addScriptMessageHandler:handler contentWorld:[WKContentWorld defaultClientWorld] name:kMossHandlerInspect];

    WKUserScript *bootstrapScript = [[WKUserScript alloc] initWithSource:moss_wv_bootstrap_script_source()
                                                           injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                                        forMainFrameOnly:YES];
    [ucc addUserScript:bootstrapScript];

    WKWebView *wv = [[WKWebView alloc] initWithFrame:NSZeroRect configuration:cfg];
    wv.hidden = YES;
    wv.allowsBackForwardNavigationGestures = YES;
    @try {
        [wv setValue:@NO forKey:@"drawsBackground"];
    } @catch (NSException *ex) {
        (void)ex;
    }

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
                NSURL *fileUrl = [NSURL fileURLWithPath:norm].URLByStandardizingPath;
                if (fileUrl != nil && fileUrl.isFileURL) {
                    host.allowedFileURL = fileUrl;
                    // Grant read access ONLY to the validated file itself — never its parent directory,
                    // preventing previewed workspace HTML scripts from reading sibling secret files (.env, .git, keys).
                    [host.webView loadFileURL:fileUrl allowingReadAccessToURL:fileUrl];
                    ok = 1;
                }
                return;
            }
            if ([norm.lowercaseString hasPrefix:@"file://"]) {
                NSURL *fileUrl = [NSURL URLWithString:norm];
                if (fileUrl == nil && [norm.lowercaseString hasPrefix:@"file:///"]) {
                    NSString *stripped = [norm substringFromIndex:7];
                    fileUrl = [NSURL fileURLWithPath:stripped];
                }
                if (moss_wv_is_local_file_url(fileUrl)) {
                    fileUrl = fileUrl.URLByStandardizingPath;
                    if (moss_wv_is_local_file_url(fileUrl)) {
                        host.allowedFileURL = fileUrl;
                        [host.webView loadFileURL:fileUrl allowingReadAccessToURL:fileUrl];
                        ok = 1;
                    }
                }
                return;
            }
            if (![norm.lowercaseString hasPrefix:@"http://"] && ![norm.lowercaseString hasPrefix:@"https://"]) {
                norm = [@"http://" stringByAppendingString:norm];
            }
            NSURL *nsUrl = [NSURL URLWithString:norm];
            if (nsUrl == nil || !moss_wv_is_local_origin(nsUrl)) return;
            host.allowedFileURL = nil;
            NSURLRequest *req = [NSURLRequest requestWithURL:nsUrl];
            [host.webView loadRequest:req];
            ok = 1;
        });
        return ok;
    }
}

int moss_webview_load_html(const char *html, const char *base_dir, const char *theme_css) {
    (void)base_dir;
    if (html == NULL) return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        NSString *rawHtml = [NSString stringWithUTF8String:html];
        if (rawHtml == nil) return 0;
        NSString *cssStr = (theme_css != NULL) ? [NSString stringWithUTF8String:theme_css] : nil;

        __block int ok = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(YES);
            if (host == nil || host.webView == nil) return;
            host.allowedFileURL = nil;
            if (cssStr != nil && cssStr.length > 0) {
                host.themeCss = cssStr;
            }
            NSString *effectiveCss = host.themeCss ?: @"";
            NSString *cspTag =
                @"<meta http-equiv=\"Content-Security-Policy\" content=\""
                 "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; "
                 "img-src data:; font-src data:; connect-src 'none'; form-action 'none'; "
                 "frame-src 'none'; object-src 'none'; base-uri 'none';\">";
            NSString *styleTag = [NSString stringWithFormat:
                @"<style id=\"__moss_theme_vars\">%@\n"
                 "html,body{margin:0;padding:0;background:var(--background,#0f1210);color:var(--foreground,#e6ece7);"
                 "font-family:-apple-system,BlinkMacSystemFont,'SF Pro Text',system-ui,sans-serif;-webkit-font-smoothing:antialiased;}\n"
                 "</style>",
                effectiveCss];

            // Strip any leading whitespace / UTF-8 BOM and an optional leading `<!doctype ...>` token
            // strictly at offset 0, then ALWAYS prepend `<!DOCTYPE html>` + CSP meta BEFORE any caller
            // HTML bytes so comments (e.g. `<!-- <head> -->`) or leading `<script>` tags can never bypass CSP.
            NSString *trimmed = [rawHtml stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([trimmed hasPrefix:@"\uFEFF"]) {
                trimmed = [[trimmed substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            }
            NSString *bodySource = trimmed;
            if ([trimmed.lowercaseString hasPrefix:@"<!doctype"]) {
                NSRange gt = [trimmed rangeOfString:@">"];
                if (gt.location != NSNotFound) {
                    bodySource = [trimmed substringFromIndex:(gt.location + 1)];
                }
            }
            NSString *doc = nil;
            NSRange htmlTag = [bodySource rangeOfString:@"<html" options:NSCaseInsensitiveSearch];
            if (htmlTag.location != NSNotFound) {
                doc = [NSString stringWithFormat:@"<!DOCTYPE html>%@%@%@", cspTag, styleTag, bodySource];
            } else {
                doc = [NSString stringWithFormat:
                    @"<!DOCTYPE html><html class=\"%@\"><head><meta charset=\"utf-8\">%@"
                     "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">%@</head>"
                     "<body style=\"padding:16px;\">%@</body></html>",
                    host.isLight ? @"light" : @"dark",
                    cspTag,
                    styleTag,
                    bodySource];
            }
            // Never pass a filesystem baseURL for inline HTML so scripts cannot reference workspace files.
            [host.webView loadHTMLString:doc baseURL:nil];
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

int moss_webview_take_snapshot(const char *out_png_path) {
    if (out_png_path == NULL || out_png_path[0] == '\0') return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        NSString *pathStr = [NSString stringWithUTF8String:out_png_path];
        if (pathStr == nil || pathStr.length == 0) return 0;

        __block int written = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.webView == nil) return;

            WKSnapshotConfiguration *snapCfg = [[WKSnapshotConfiguration alloc] init];
            __block BOOL done = NO;
            __block NSImage *capturedImage = nil;
            __block NSError *capturedError = nil;

            [host.webView takeSnapshotWithConfiguration:snapCfg
                                      completionHandler:^(NSImage * _Nullable snapshotImage, NSError * _Nullable error) {
                capturedImage = snapshotImage;
                capturedError = error;
                done = YES;
            }];

            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.5];
            while (!done && [deadline timeIntervalSinceNow] > 0.0) {
                @autoreleasepool {
                    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
                }
            }

            if (!done || capturedError != nil || capturedImage == nil) return;

            NSRect proposed = NSMakeRect(0, 0, capturedImage.size.width, capturedImage.size.height);
            CGImageRef cgImg = [capturedImage CGImageForProposedRect:&proposed context:nil hints:nil];
            if (cgImg == NULL) return;

            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:cgImg];
            if (rep == nil) return;

            NSData *pngData = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            if (pngData == nil || pngData.length == 0) return;

            if ([pngData writeToFile:pathStr atomically:YES]) {
                written = (pngData.length > (NSUInteger)INT_MAX) ? INT_MAX : (int)pngData.length;
            }
        });
        return written;
    }
}

int moss_webview_eval_js(const char *js, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) out_buf[0] = '\0';
    @autoreleasepool {
        if (js == NULL) {
            return moss_wv_write_error(@"Null JavaScript source", out_buf, out_cap);
        }
        if (NSApp == nil) {
            return moss_wv_write_error(@"NSApplication not initialized", out_buf, out_cap);
        }
        NSString *script = [NSString stringWithUTF8String:js];
        if (script == nil) {
            return moss_wv_write_error(@"Invalid UTF-8 JavaScript source", out_buf, out_cap);
        }

        __block int ret = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.webView == nil) {
                ret = moss_wv_write_error(@"WebView not initialized", out_buf, out_cap);
                return;
            }

            __block BOOL done = NO;
            __block id evalResult = nil;
            __block NSError *evalError = nil;

            [host.webView evaluateJavaScript:script
                           completionHandler:^(id _Nullable result, NSError * _Nullable error) {
                evalResult = result;
                evalError = error;
                done = YES;
            }];

            NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2.5];
            while (!done && [deadline timeIntervalSinceNow] > 0.0) {
                @autoreleasepool {
                    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
                }
            }

            if (!done) {
                ret = moss_wv_write_error(@"JavaScript evaluation timed out", out_buf, out_cap);
                return;
            }
            if (evalError != nil) {
                NSString *desc = evalError.localizedDescription ?: @"JavaScript error";
                NSString *exMsg = evalError.userInfo[@"WKJavaScriptExceptionMessage"];
                if ([exMsg isKindOfClass:[NSString class]] && exMsg.length > 0 && ![desc containsString:exMsg]) {
                    desc = [NSString stringWithFormat:@"%@: %@", desc, exMsg];
                }
                ret = moss_wv_write_error(desc, out_buf, out_cap);
                return;
            }

            NSString *formatted = @"";
            if (evalResult == nil || [evalResult isKindOfClass:[NSNull class]]) {
                formatted = @"";
            } else if ([evalResult isKindOfClass:[NSString class]]) {
                formatted = (NSString *)evalResult;
            } else if ([evalResult isKindOfClass:[NSNumber class]]) {
                if (CFGetTypeID((__bridge CFTypeRef)evalResult) == CFBooleanGetTypeID()) {
                    formatted = [(NSNumber *)evalResult boolValue] ? @"true" : @"false";
                } else {
                    formatted = [(NSNumber *)evalResult stringValue];
                }
            } else if ([evalResult isKindOfClass:[NSArray class]] || [evalResult isKindOfClass:[NSDictionary class]]) {
                if ([NSJSONSerialization isValidJSONObject:evalResult]) {
                    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:evalResult options:0 error:nil];
                    if (jsonData != nil) {
                        formatted = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding] ?: @"";
                    } else {
                        formatted = [evalResult description] ?: @"";
                    }
                } else {
                    formatted = [evalResult description] ?: @"";
                }
            } else {
                formatted = [evalResult description] ?: @"";
            }

            ret = moss_wv_copy_utf8(formatted, out_buf, out_cap);
        });
        return ret;
    }
}

int moss_webview_drain_console(char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) out_buf[0] = '\0';
    if (out_buf == NULL || out_cap <= 1) return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        __block int written = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.consoleBuffer.count == 0) return;
            NSString *joined = [host.consoleBuffer componentsJoinedByString:@"\n"];
            [host.consoleBuffer removeAllObjects];
            written = moss_wv_copy_utf8(joined, out_buf, out_cap);
        });
        return written;
    }
}

void moss_webview_set_inspector(int enabled) {
    @autoreleasepool {
        if (NSApp == nil) return;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.webView == nil) return;
            [host.inspectBuffer removeAllObjects];
            if (enabled != 0) {
                NSString *tok = [[NSUUID UUID] UUIDString];
                host.inspectToken = tok;
                host.inspectActive = YES;
                NSString *js = moss_wv_inspector_enable_script(tok);
                [host.webView evaluateJavaScript:js inFrame:nil inContentWorld:[WKContentWorld defaultClientWorld] completionHandler:nil];
            } else {
                host.inspectActive = NO;
                host.inspectToken = nil;
                NSString *js = @"(function(){if(window.__mossInspector&&typeof window.__mossInspector.disable==='function'){window.__mossInspector.disable();}})();";
                [host.webView evaluateJavaScript:js inFrame:nil inContentWorld:[WKContentWorld defaultClientWorld] completionHandler:nil];
            }
        });
    }
}

int moss_webview_poll_inspect(char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) out_buf[0] = '\0';
    if (out_buf == NULL || out_cap <= 1) return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        __block int written = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.inspectBuffer.count == 0) return;
            NSString *msg = host.inspectBuffer[0];
            [host.inspectBuffer removeObjectAtIndex:0];
            written = moss_wv_copy_utf8(msg, out_buf, out_cap);
        });
        return written;
    }
}

int moss_webview_poll_message(char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) out_buf[0] = '\0';
    if (out_buf == NULL || out_cap <= 1) return 0;
    @autoreleasepool {
        if (NSApp == nil) return 0;
        __block int written = 0;
        moss_wv_run_main(^{
            MossWebViewHost *host = moss_wv_ensure_host(NO);
            if (host == nil || host.bridgeBuffer.count == 0) return;
            NSString *msg = host.bridgeBuffer[0];
            [host.bridgeBuffer removeObjectAtIndex:0];
            written = moss_wv_copy_utf8(msg, out_buf, out_cap);
        });
        return written;
    }
}

void moss_webview_destroy(void) {
    @autoreleasepool {
        if (NSApp == nil) return;
        moss_wv_run_main(^{
            NSWindow *win = moss_wv_target_window();
            if (win == nil) return;
            MossWebViewHost *host = objc_getAssociatedObject(win, &kMossWebViewKey);
            if (host != nil) {
                [host cleanup];
                objc_setAssociatedObject(win, &kMossWebViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        });
    }
}
