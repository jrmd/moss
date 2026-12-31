#ifndef MOSS_WINDOW_H
#define MOSS_WINDOW_H

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Shows a native macOS folder picker (`NSOpenPanel`) configured for choosing a
 * single directory (with directory creation enabled).
 * Safe no-op returning 0 if `NSApp` is nil, not running (headless), cancelled,
 * or if `out_buf` is NULL / too small.
 * Writes the selected NUL-terminated UTF-8 path into `out_buf` and returns the
 * byte length written (excluding NUL).
 */
int moss_pick_folder(const char *prompt, const char *default_dir, char *out_buf, int out_cap);

/*
 * Brings the application to the foreground and orders its first visible window
 * key and front. Safe no-op if `NSApp` is nil.
 */
void moss_activate_app(void);

/*
 * Launches a detached new window process via `posix_spawn`:
 *   exe_path --new-window [arg_path]
 * Omits `arg_path` when NULL or empty. Does not call `waitpid`.
 * Returns 0 on success, -1 on failure.
 */
int moss_spawn_new_window(const char *exe_path, const char *arg_path);

/*
 * Resolves `path` with POSIX `realpath` into `out_buf` (capacity `out_cap`).
 * Writes a NUL-terminated UTF-8 path and returns the byte length written
 * (excluding NUL), or 0 on failure / if it does not fit.
 */
int moss_realpath(const char *path, char *out_buf, int out_cap);

/*
 * Moves a file or directory to the macOS Trash via `NSFileManager`.
 * Returns 0 on success, -1 on failure.
 */
int moss_trash_item(const char *path);

/*
 * Enables or disables dragging the first visible macOS window (used so dragging
 * tabs inside the unified top titlebar reorders/splits tabs instead of moving the window).
 * Safe no-op if `NSApp` is nil.
 */
void moss_set_window_movable(int movable);

/*
 * Aligns the native macOS titlebar container and traffic-light window buttons
 * vertically within a custom titlebar height in window points (e.g. `tab_bar_h * ui_scale`).
 * Stays synchronized across resize, key changes, and fullscreen exit.
 * Safe no-op if `NSApp` is nil or `height_pt <= 0`.
 */
void moss_set_titlebar_height(double height_pt);

/*
 * Reads an image from the macOS general pasteboard (`NSPasteboard`), converts it
 * to PNG if needed (handles screenshots, TIFF, JPEG, PNG, and copied image file URLs),
 * and writes it to `out_path`. Returns bytes written (> 0) on success, or 0 if no image.
 */
int moss_pasteboard_image_to_file(const char *out_path);

/*
 * Reads UTF-8 HTML (`NSPasteboardTypeHTML`) from the macOS general pasteboard if present.
 * Writes up to `out_cap - 1` bytes + NUL terminator into `out_buf` and returns bytes written (0 if none).
 */
int moss_pasteboard_read_html(char *out_buf, int out_cap);

#ifdef __cplusplus
}
#endif

#endif /* MOSS_WINDOW_H */
