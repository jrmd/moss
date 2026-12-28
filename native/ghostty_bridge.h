#ifndef BLED_GHOSTTY_BRIDGE_H
#define BLED_GHOSTTY_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Flat ABI-safe cell struct for Blood C FFI.
 *
 * `fg` and `bg` are already resolved to 0xRRGGBBAA (palette lookups, default
 * colors, and BLED_TERM_CELL_INVERSE swapping are already applied).
 * Callers should render `fg`/`bg` directly without double-swapping.
 */
typedef struct {
    uint32_t cp;    /* Primary Unicode codepoint (0 if empty) */
    uint32_t fg;    /* Resolved foreground color, 0xRRGGBBAA */
    uint32_t bg;    /* Resolved background color, 0xRRGGBBAA */
    uint32_t flags; /* BLED_TERM_CELL_* bitmask */
} BledTermCell;

#define BLED_TERM_CELL_BOLD          (1u << 0)
#define BLED_TERM_CELL_ITALIC        (1u << 1)
#define BLED_TERM_CELL_UNDERLINE     (1u << 2)
#define BLED_TERM_CELL_STRIKETHROUGH (1u << 3)
#define BLED_TERM_CELL_DIM           (1u << 4)
#define BLED_TERM_CELL_INVERSE       (1u << 5)
#define BLED_TERM_CELL_BLINK         (1u << 6)
#define BLED_TERM_CELL_WIDE          (1u << 7)
#define BLED_TERM_CELL_WIDE_TAIL     (1u << 8)
#define BLED_TERM_CELL_SELECTED      (1u << 9)
#define BLED_TERM_CELL_INVISIBLE     (1u << 10)
#define BLED_TERM_CELL_OVERLINE      (1u << 11)

/* Cursor style values matching GhosttyCursorStyle. */
#define BLED_TERM_CURSOR_BAR          0
#define BLED_TERM_CURSOR_BLOCK        1
#define BLED_TERM_CURSOR_UNDERLINE    2
#define BLED_TERM_CURSOR_BLOCK_HOLLOW 3

/* Dirty states returned by bled_term_is_dirty(). */
#define BLED_TERM_DIRTY_NONE    0
#define BLED_TERM_DIRTY_PARTIAL 1
#define BLED_TERM_DIRTY_FULL    2

/*
 * Spawn a new terminal backed by libghostty-vt and a real macOS PTY.
 * Returns an opaque non-zero handle on success, or 0 on failure.
 *
 * `shell`: executable path (NULL/empty -> $SHELL or /bin/zsh), launched with "-l".
 * `cwd`: initial working directory (NULL/empty -> inherit).
 * `env_kv`: optional array of "KEY=VALUE" C strings (may be NULL).
 * `env_count`: number of entries in `env_kv`.
 */
uint64_t bled_term_new(
    uint16_t cols,
    uint16_t rows,
    size_t scrollback_lines,
    const char *shell,
    const char *cwd,
    const char *const *env_kv,
    size_t env_count);

/*
 * Variant of bled_term_new() launching an explicit argv (e.g. {"/bin/sh", "-c", "..."}).
 * `argv` must have at least `argc >= 1` non-NULL entries (NULL terminator added internally).
 */
uint64_t bled_term_new_cmd(
    uint16_t cols,
    uint16_t rows,
    size_t scrollback_lines,
    const char *const *argv,
    size_t argc,
    const char *cwd,
    const char *const *env_kv,
    size_t env_count);

/*
 * Convenience variant of bled_term_new_cmd() accepting `argc` NUL-terminated
 * strings concatenated back-to-back in `packed_argv[0..packed_len]`.
 * Easy to call from Blood without constructing a C pointer array.
 */
uint64_t bled_term_new_cmd_packed(
    uint16_t cols,
    uint16_t rows,
    size_t scrollback_lines,
    const uint8_t *packed_argv,
    size_t packed_len,
    size_t argc,
    const char *cwd);

/* Free terminal resources, close PTY master fd, and send SIGHUP if child is alive. */
void bled_term_free(uint64_t handle);

/* Master PTY fd (non-blocking) for polling / blood_ui_watch_fd(), or -1 if closed. */
int bled_term_fd(uint64_t handle);

/* Child process PID, or -1 if invalid/exited. */
int bled_term_pid(uint64_t handle);

/* Returns 1 if child is still running, 0 if exited/invalid (uses waitpid WNOHANG). */
int bled_term_is_alive(uint64_t handle);

/* Cached exit status after child exits, or -1 if still running/invalid. */
int bled_term_exit_status(uint64_t handle);

/* Resize terminal grid and PTY winsize. Returns 0 on success, -1 on error. */
int bled_term_resize(uint64_t handle, uint16_t cols, uint16_t rows);

/* Resize terminal grid with explicit cell pixel dimensions (for XTWINOPS / mode 2048). */
int bled_term_resize_px(
    uint64_t handle,
    uint16_t cols,
    uint16_t rows,
    uint32_t cell_width_px,
    uint32_t cell_height_px);

/*
 * Drain non-blocking PTY output into libghostty-vt and update render state.
 * Also flushes any pending DSR/DA/input writes to the PTY.
 * Returns total bytes read (>= 0), or -1 on EOF / fatal PTY error.
 */
int bled_term_pump(uint64_t handle);

/*
 * Write raw bytes to the PTY master fd (buffers remainder on EAGAIN).
 * Returns `len` on acceptance (queued or written), or -1 on error.
 */
int64_t bled_term_write(uint64_t handle, const uint8_t *ptr, size_t len);

/*
 * Paste text using libghostty-vt paste handling (bracketed paste mode 2004).
 * Returns 0 on success, 1 if rejected as unsafe (when allow_unsafe == 0), -1 on error.
 */
int bled_term_paste(uint64_t handle, const uint8_t *ptr, size_t len, int allow_unsafe);

/* Scroll viewport by delta_rows (< 0 scrolls up into history, > 0 scrolls down). */
int bled_term_scroll(uint64_t handle, int32_t delta_rows);

/* Snap viewport back to bottom (active screen). */
int bled_term_scroll_bottom(uint64_t handle);

/* Query scrollbar state (total rows, viewport offset, viewport height). */
int bled_term_get_scrollbar(
    uint64_t handle,
    uint64_t *out_total,
    uint64_t *out_offset,
    uint64_t *out_len);

/*
 * Configure default fg/bg/cursor colors (0xRRGGBBAA) and optional 16-color ANSI palette.
 * Generates the full 256-color palette harmoniously using libghostty-vt.
 */
void bled_term_set_theme(
    uint64_t handle,
    uint32_t fg_rgba,
    uint32_t bg_rgba,
    uint32_t cursor_rgba,
    const uint32_t *palette16_rgba);

/* Read effective default fg/bg/cursor colors (0xRRGGBBAA). */
int bled_term_get_colors(
    uint64_t handle,
    uint32_t *out_fg_rgba,
    uint32_t *out_bg_rgba,
    uint32_t *out_cursor_rgba);

/* Read viewport cursor state. Returns 0 on success, -1 on error. */
int bled_term_get_cursor(
    uint64_t handle,
    uint16_t *out_col,
    uint16_t *out_row,
    int *out_visible,
    int *out_style);

/* Read current viewport grid dimensions. */
int bled_term_get_size(uint64_t handle, uint16_t *out_cols, uint16_t *out_rows);

/* Read common terminal modes (any out pointer may be NULL). */
int bled_term_get_modes(
    uint64_t handle,
    int *out_alt_screen,
    int *out_bracketed_paste,
    int *out_app_cursor,
    int *out_mouse_tracking);

/* Copy current terminal title (OSC 0/2) as NUL-terminated UTF-8. Returns full byte length. */
size_t bled_term_get_title(uint64_t handle, char *buf, size_t cap);

/* Copy current working directory (OSC 7/9/1337) as NUL-terminated UTF-8. Returns full byte length. */
size_t bled_term_get_pwd(uint64_t handle, char *buf, size_t cap);

/* Returns 1 if bell rang since last call (and clears the flag), else 0. */
int bled_term_take_bell(uint64_t handle);

/* Current render-state dirty level (BLED_TERM_DIRTY_*). */
int bled_term_is_dirty(uint64_t handle);

/* Mark render state clean after drawing a frame. */
void bled_term_mark_clean(uint64_t handle);

/*
 * Copy `row_count` viewport rows starting at `row_start` into `out_cells`
 * (capacity must hold at least row_count * cols entries).
 * Sets `*out_cols` (if non-NULL) to viewport column width.
 * Returns number of rows written (>= 0), or -1 on invalid handle/args.
 */
int bled_term_read_rows(
    uint64_t handle,
    uint16_t row_start,
    uint16_t row_count,
    BledTermCell *out_cells,
    uint32_t *out_cols);

/*
 * Read a single viewport row's full text (including combining/grapheme clusters)
 * encoded as NUL-terminated UTF-8 into `buf`.
 * Trailing empty cells are trimmed. Returns required byte length (excluding NUL).
 */
size_t bled_term_read_row_utf8(uint64_t handle, uint16_t row, char *buf, size_t cap);

/* Copy the linked libghostty-vt version string (e.g. "1.1.0") into `buf`. */
size_t bled_term_version(char *buf, size_t cap);

#ifdef __cplusplus
}
#endif

#endif /* BLED_GHOSTTY_BRIDGE_H */
