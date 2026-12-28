#include "moss_font.h"

#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#include <string.h>

#define MOSS_FONT_CACHE_CAP 8
#define MOSS_FONT_SPEC_MAX 1024

typedef struct {
    char spec[MOSS_FONT_SPEC_MAX];
    CTFontRef font;
    uint64_t last_use;
} MossFontCacheEntry;

static MossFontCacheEntry g_font_cache[MOSS_FONT_CACHE_CAP];
static uint64_t g_font_cache_clock = 0;

static CTFontDescriptorRef moss_family_desc(CFStringRef name) {
    CTFontDescriptorRef found = NULL;
    CFStringRef keys[2] = { kCTFontFamilyNameAttribute, kCTFontNameAttribute };
    for (int k = 0; k < 2 && !found; k++) {
        CFMutableDictionaryRef attrs = CFDictionaryCreateMutable(
            NULL,
            1,
            &kCFTypeDictionaryKeyCallBacks,
            &kCFTypeDictionaryValueCallBacks
        );
        if (!attrs) continue;
        CFDictionarySetValue(attrs, keys[k], name);
        CTFontDescriptorRef want = CTFontDescriptorCreateWithAttributes(attrs);
        CFRelease(attrs);
        if (want) {
            CFSetRef mandatory = CFSetCreate(NULL, (const void **)&keys[k], 1, &kCFTypeSetCallBacks);
            found = CTFontDescriptorCreateMatchingFontDescriptor(want, mandatory);
            if (mandatory) CFRelease(mandatory);
            CFRelease(want);
        }
    }
    return found;
}

static CTFontDescriptorRef moss_file_desc(const char *path, size_t len) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)len, false);
    if (!url) return NULL;
    CFArrayRef all = CTFontManagerCreateFontDescriptorsFromURL(url);
    CFRelease(url);
    if (!all) return NULL;
    CTFontDescriptorRef first = NULL;
    if (CFArrayGetCount(all) > 0) {
        first = (CTFontDescriptorRef)CFArrayGetValueAtIndex(all, 0);
        if (first) CFRetain(first);
    }
    CFRelease(all);
    return first;
}

static CTFontRef moss_resolve_cached_font(const char *spec) {
    if (spec == NULL || spec[0] == '\0') return NULL;
    size_t len = strnlen(spec, MOSS_FONT_SPEC_MAX);
    if (len == 0 || len >= MOSS_FONT_SPEC_MAX) return NULL;

    int empty_idx = -1;
    int lru_idx = 0;
    uint64_t lru_use = UINT64_MAX;
    for (int i = 0; i < MOSS_FONT_CACHE_CAP; i++) {
        if (g_font_cache[i].spec[0] == '\0') {
            if (empty_idx < 0) empty_idx = i;
            continue;
        }
        if (strcmp(g_font_cache[i].spec, spec) == 0) {
            g_font_cache[i].last_use = ++g_font_cache_clock;
            return g_font_cache[i].font;
        }
        if (g_font_cache[i].last_use < lru_use) {
            lru_use = g_font_cache[i].last_use;
            lru_idx = i;
        }
    }

    CTFontDescriptorRef desc = NULL;
    if (memchr(spec, '/', len) != NULL) {
        desc = moss_file_desc(spec, len);
    } else {
        CFStringRef name = CFStringCreateWithBytes(
            NULL,
            (const UInt8 *)spec,
            (CFIndex)len,
            kCFStringEncodingUTF8,
            false
        );
        if (name) {
            desc = moss_family_desc(name);
            CFRelease(name);
        }
    }

    CTFontRef font = desc ? CTFontCreateWithFontDescriptor(desc, 14.0, NULL) : NULL;
    if (desc) CFRelease(desc);

    int slot = (empty_idx >= 0) ? empty_idx : lru_idx;
    if (g_font_cache[slot].font) {
        CFRelease(g_font_cache[slot].font);
        g_font_cache[slot].font = NULL;
    }
    memcpy(g_font_cache[slot].spec, spec, len);
    g_font_cache[slot].spec[len] = '\0';
    g_font_cache[slot].font = font;
    g_font_cache[slot].last_use = ++g_font_cache_clock;
    return font;
}

int moss_bundle_resource_path(const char *name, const char *ext, char *out_buf, int out_cap) {
    if (name == NULL || name[0] == '\0' || out_buf == NULL || out_cap <= 1) return 0;
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        if (!bundle) return 0;
        NSString *nsName = [NSString stringWithUTF8String:name];
        NSString *nsExt = (ext != NULL && ext[0] != '\0') ? [NSString stringWithUTF8String:ext] : nil;
        if (!nsName) return 0;
        NSString *resPath = [bundle pathForResource:nsName ofType:nsExt];
        if (!resPath || ![[NSFileManager defaultManager] fileExistsAtPath:resPath]) return 0;
        const char *utf8 = [resPath UTF8String];
        if (!utf8) return 0;
        size_t len = strlen(utf8);
        if (len == 0 || len >= (size_t)out_cap) return 0;
        memcpy(out_buf, utf8, len + 1);
        return (int)len;
    }
}

int moss_register_font_file(const char *path) {
    if (path == NULL || path[0] == '\0') return 0;
    size_t len = strlen(path);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)len, false);
    if (!url) return 0;
    CFErrorRef err = NULL;
    bool ok = CTFontManagerRegisterFontsForURL(url, kCTFontManagerScopeProcess, &err);
    CFRelease(url);
    if (!ok && err != NULL) {
        CFIndex code = CFErrorGetCode(err);
        if (code == kCTFontManagerErrorAlreadyRegistered || code == kCTFontManagerErrorDuplicatedName) {
            ok = true;
        }
        CFRelease(err);
    }
    return ok ? 1 : 0;
}

int moss_font_has_glyph(const char *spec, uint32_t codepoint) {
    if (codepoint == 0 || codepoint > 0x10FFFFu || (codepoint >= 0xD800u && codepoint <= 0xDFFFu)) {
        return 0;
    }
    CTFontRef font = moss_resolve_cached_font(spec);
    if (!font) return 0;

    UniChar chars[2];
    CGGlyph glyphs[2] = { 0, 0 };
    CFIndex count = 0;
    if (codepoint <= 0xFFFFu) {
        chars[0] = (UniChar)codepoint;
        count = 1;
    } else {
        uint32_t v = codepoint - 0x10000u;
        chars[0] = (UniChar)(0xD800u + (v >> 10u));
        chars[1] = (UniChar)(0xDC00u + (v & 0x3FFu));
        count = 2;
    }
    bool found = CTFontGetGlyphsForCharacters(font, chars, glyphs, count);
    return (found && glyphs[0] != 0) ? 1 : 0;
}
