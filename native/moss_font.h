#ifndef MOSS_FONT_H
#define MOSS_FONT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Looks up a resource file inside the main macOS app bundle (`Contents/Resources/`).
 * Writes a NUL-terminated UTF-8 path into `out_buf` (capacity `out_cap`).
 * Returns the byte length written (excluding NUL) on success, or 0 if not found.
 */
int moss_bundle_resource_path(const char *name, const char *ext, char *out_buf, int out_cap);

/*
 * Registers a font file (.ttf/.otf/.ttc) for the current process with CoreText.
 * Idempotent: treats already-registered fonts as success.
 * Returns 1 on success, 0 on failure.
 */
int moss_register_font_file(const char *path);

/*
 * Returns 1 if the font identified by `spec` (file path containing '/', or family /
 * PostScript name) contains a glyph for Unicode scalar value `codepoint`, else 0.
 * Caches resolved CTFontRef handles for fast repeated checks.
 */
int moss_font_has_glyph(const char *spec, uint32_t codepoint);

#ifdef __cplusplus
}
#endif

#endif /* MOSS_FONT_H */
