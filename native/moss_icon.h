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

/*
 * Rasterizes the bundled monochrome SVG icon set (`icons_dir/<name>.svg`)
 * into a single straight-alpha pure-white (255,255,255,A) RGBA8 sprite atlas
 * sized `(cols * cell_size) x (rows * cell_size)` inside `out_rgba`.
 * Each loaded slot `i` sets bit `i` in `*out_mask` (if non-NULL).
 * Falls back to `Resources/icons`, `<exe_dir>/design/icons`, and `./design/icons`
 * when `icons_dir` is NULL/empty or missing. Returns the count of loaded icons.
 */
int moss_load_svg_atlas_rgba(
    const char *icons_dir,
    int cell_size,
    int cols,
    int rows,
    unsigned char *out_rgba,
    unsigned long long *out_mask
);

/*
 * Probes the frame count of a static or animated backdrop (PNG/JPG/WEBP/GIF/APNG) at `path`.
 * Returns `0` if missing/unreadable, `1` for static images, or `2..=32` for animated backdrops.
 */
int moss_probe_backdrop_frames(const char *path);

/*
 * Decodes frame `frame_idx` of a static or animated backdrop (`path` = PNG/JPG/WEBP/GIF/APNG)
 * into straight-alpha sRGB RGBA8 pixels at `dst_w x dst_h` (center-cover aspect fill).
 * Writes the frame's native delay in milliseconds into `*out_delay_ms` (when non-NULL).
 * When `dither == 2`, bakes a subtle radial edge vignette toward `bg_rgb`.
 * Returns 1 on success, 0 on failure.
 */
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
);

/* Convenience wrapper decoding frame 0 via `moss_load_backdrop_frame_rgba`. */
int moss_load_backdrop_rgba(
    const char *path,
    int dst_w,
    int dst_h,
    int dither,
    unsigned int accent_rgb,
    unsigned int bg_rgb,
    unsigned char *out_rgba
);

/* Releases any cached ImageIO backdrop source to reclaim memory once frames are uploaded. */
void moss_release_backdrop_cache(void);

/* Probes the embedded animated growing-moss loading sprite frame count (`1..=16`). */
int moss_probe_loading_sprite_frames(void);

/*
 * Decodes frame `frame_idx` of the embedded animated growing-moss loading sprite into
 * straight-alpha sRGB RGBA8 pixels at `dst_size x dst_size`. Writes native delay in ms.
 */
int moss_load_loading_sprite_frame_rgba(
    int frame_idx,
    int dst_size,
    unsigned char *out_rgba,
    int *out_delay_ms
);

#ifdef __cplusplus
}
#endif

#endif /* MOSS_ICON_H */
