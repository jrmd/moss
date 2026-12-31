#ifndef MOSS_WEBVIEW_H
#define MOSS_WEBVIEW_H

#include <stdint.h>

/// Synchronizes the native macOS `WKWebView` visibility and Metal-space rect `(x, y, w, h)`
/// (top-left origin in points) inside Moss's active NSWindow contentView.
void moss_webview_sync(int visible, double x, double y, double w, double h);

/// Navigates the native `WKWebView` to an `http://`, `https://`, or `file://` URL.
/// Returns 1 on accepted navigation, 0 on rejected/invalid URL.
int moss_webview_load_url(const char *url);

/// Loads an inline HTML document (or snippet) with optional `base_dir` for relative assets
/// and optional `theme_css` injected as `:root` CSS variables.
int moss_webview_load_html(const char *html, const char *base_dir, const char *theme_css);

/// Live-injects Moss theme CSS custom properties (`--background`, `--foreground`, `--accent`, etc.)
/// into the active `WKWebView` and dispatches a `themechange` event without reloading.
void moss_webview_set_theme_css(const char *theme_css, int is_light);

/// Navigation controls for the active `WKWebView`.
void moss_webview_reload(void);
void moss_webview_go_back(void);
void moss_webview_go_forward(void);

/// Copies the current URL of the active `WKWebView` into `out_buf` (UTF-8, NUL-terminated).
/// Returns byte length written (0 if none).
int moss_webview_current_url(char *out_buf, int out_cap);

/// Returns navigation/loading flags bitmask: bit 0 = canGoBack, bit 1 = canGoForward, bit 2 = isLoading.
int moss_webview_nav_state(void);

/// Returns focus back to Moss's main Metal view (useful when clicking outside the WebView).
void moss_webview_resign_focus(void);

/// Captures a PNG screenshot of the active `WKWebView` and writes it atomically to `out_png_path`.
/// Returns byte count written (> 0) on success, or 0 on error/timeout/uninitialized webview.
int moss_webview_take_snapshot(const char *out_png_path);

/// Evaluates `js` in the active `WKWebView` and writes the formatted result into `out_buf`
/// (UTF-8, NUL-terminated, clamped to `out_cap - 1`).
/// Returns byte length (>= 0) on success, or negative byte length of `"ERROR: ..."` (or -1) on error.
int moss_webview_eval_js(const char *js, char *out_buf, int out_cap);

/// Joins buffered `console.log`/`warn`/`error` and uncaught error messages with `\n`,
/// clears the buffer, and writes into `out_buf` (UTF-8, NUL-terminated).
/// Returns byte length written (0 if empty).
int moss_webview_drain_console(char *out_buf, int out_cap);

/// Enables (`enabled != 0`) or disables (`enabled == 0`) the point-and-click DOM inspector overlay.
void moss_webview_set_inspector(int enabled);

/// Pops the oldest inspected-element JSON payload into `out_buf` (UTF-8, NUL-terminated).
/// Returns byte length written (0 if queue is empty).
int moss_webview_poll_inspect(char *out_buf, int out_cap);

/// Pops the oldest `window.moss` bridge JSON message into `out_buf` (UTF-8, NUL-terminated).
/// Returns byte length written (0 if queue is empty).
int moss_webview_poll_message(char *out_buf, int out_cap);

/// Destroys the active `WKWebView`, removes all `WKScriptMessageHandler`s, and clears buffers.
void moss_webview_destroy(void);

#endif
