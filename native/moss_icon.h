#ifndef MOSS_ICON_H
#define MOSS_ICON_H

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Sets the macOS Dock / application icon from an image file (e.g. .icns or .png).
 * Safe no-op if `path` is NULL/empty, file is missing/unreadable, or `NSApp` is nil.
 */
void moss_set_dock_icon(const char *path);

/*
 * Decodes an image file (PNG, ICNS, etc.) into straight-alpha sRGB RGBA8 pixels
 * at `size x size` inside `out_rgba` (must hold `size * size * 4` bytes).
 * Crops to the macOS squircle bounds (`824/1024`) so the mark aligns cleanly
 * inside UI layouts without excess transparent padding.
 * Falls back to the bundle's `moss.icns` or `NSApp.applicationIconImage` if
 * `path` is NULL/empty or unreadable. Returns 1 on success, 0 on failure.
 */
int moss_load_icon_rgba(const char *path, int size, unsigned char *out_rgba);

#ifdef __cplusplus
}
#endif

#endif /* MOSS_ICON_H */
