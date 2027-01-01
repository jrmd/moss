#define GHOSTTY_STATIC
#include "ghostty_bridge.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

#include <ghostty/vt.h>

#define BLED_MAX_PUMP_BYTES (1024u * 1024u)
#define BLED_READ_CHUNK     (65536u)
#define BLED_MAX_PENDING_TX (256u * 1024u)

typedef struct {
    GhosttyTerminal terminal;
    GhosttyRenderState render_state;
    GhosttyRenderStateRowIterator row_iter;
    GhosttyRenderStateRowCells row_cells;

    int master_fd;
    pid_t pid;
    int alive;
    int exit_status;

    uint16_t cols;
    uint16_t rows;
    uint32_t cell_width_px;
    uint32_t cell_height_px;

    GhosttyColorRgb default_fg;
    GhosttyColorRgb default_bg;
    GhosttyColorRgb default_cursor;
    bool has_explicit_cursor;
    bool is_light;

    bool state_needs_update;
    int bell_flag;

    char *title;
    size_t title_len;
    char *pwd;
    size_t pwd_len;

    uint8_t *pending_tx;
    size_t pending_len;
    size_t pending_off;
    size_t pending_cap;
} BledTerm;

static inline uint32_t pack_rgba(GhosttyColorRgb c, uint8_t a) {
    return ((uint32_t)c.r << 24) | ((uint32_t)c.g << 16) | ((uint32_t)c.b << 8) | (uint32_t)a;
}

static inline GhosttyColorRgb unpack_rgb(uint32_t rgba) {
    GhosttyColorRgb c;
    c.r = (uint8_t)((rgba >> 24) & 0xFFu);
    c.g = (uint8_t)((rgba >> 16) & 0xFFu);
    c.b = (uint8_t)((rgba >> 8) & 0xFFu);
    return c;
}

static BledTerm *term_from_handle(uint64_t handle) {
    if (handle == 0) return NULL;
    return (BledTerm *)(uintptr_t)handle;
}

static size_t copy_cstr(const char *src, size_t len, char *buf, size_t cap) {
    if (buf != NULL && cap > 0) {
        size_t n = len;
        if (n >= cap) n = cap - 1;
        if (n > 0 && src != NULL) memcpy(buf, src, n);
        buf[n] = '\0';
    }
    return len;
}

static void queue_tx(BledTerm *t, const uint8_t *data, size_t len) {
    if (t == NULL || data == NULL || len == 0) return;

    /* Compact buffer if everything consumed or offset is past half. */
    if (t->pending_off == t->pending_len) {
        t->pending_off = 0;
        t->pending_len = 0;
    } else if (t->pending_off > 0 && t->pending_off >= t->pending_cap / 2) {
        size_t rem = t->pending_len - t->pending_off;
        memmove(t->pending_tx, t->pending_tx + t->pending_off, rem);
        t->pending_off = 0;
        t->pending_len = rem;
    }

    size_t rem = t->pending_len - t->pending_off;
    if (rem + len > BLED_MAX_PENDING_TX) {
        /* Cap queued replies/writes to prevent unbounded growth. */
        return;
    }

    size_t needed = t->pending_len + len;
    if (needed > t->pending_cap) {
        size_t new_cap = t->pending_cap ? t->pending_cap : 4096u;
        while (new_cap < needed) {
            if (new_cap >= BLED_MAX_PENDING_TX) {
                new_cap = BLED_MAX_PENDING_TX;
                break;
            }
            new_cap *= 2u;
        }
        if (needed > new_cap) {
            /* Compact from front and retry capacity check. */
            if (t->pending_off > 0) {
                memmove(t->pending_tx, t->pending_tx + t->pending_off, rem);
                t->pending_off = 0;
                t->pending_len = rem;
                needed = rem + len;
            }
            if (needed > new_cap) return;
        }
        uint8_t *p = (uint8_t *)realloc(t->pending_tx, new_cap);
        if (p == NULL) return;
        t->pending_tx = p;
        t->pending_cap = new_cap;
    }

    memcpy(t->pending_tx + t->pending_len, data, len);
    t->pending_len += len;
}

static int flush_tx(BledTerm *t) {
    if (t == NULL || t->master_fd < 0) return 0;
    while (t->pending_off < t->pending_len) {
        ssize_t n = write(
            t->master_fd,
            t->pending_tx + t->pending_off,
            t->pending_len - t->pending_off);
        if (n > 0) {
            t->pending_off += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            return 0;
        } else {
            return -1;
        }
    }
    t->pending_off = 0;
    t->pending_len = 0;
    return 0;
}

static void on_write_pty(
    GhosttyTerminal terminal,
    void *userdata,
    const uint8_t *data,
    size_t len) {
    (void)terminal;
    BledTerm *t = (BledTerm *)userdata;
    if (t == NULL || data == NULL || len == 0 || t->master_fd < 0) return;

    /* Preserve ordering: if data is already queued, append behind it. */
    if (t->pending_off < t->pending_len) {
        queue_tx(t, data, len);
        return;
    }

    size_t written = 0;
    while (written < len) {
        ssize_t n = write(t->master_fd, data + written, len - written);
        if (n > 0) {
            written += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            queue_tx(t, data + written, len - written);
            return;
        } else {
            return;
        }
    }
}

static void on_bell(GhosttyTerminal terminal, void *userdata) {
    (void)terminal;
    BledTerm *t = (BledTerm *)userdata;
    if (t != NULL) t->bell_flag = 1;
}

static void on_title_changed(GhosttyTerminal terminal, void *userdata) {
    BledTerm *t = (BledTerm *)userdata;
    if (t == NULL) return;
    GhosttyString s = {0};
    if (ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &s) == GHOSTTY_SUCCESS) {
        char *copy = (char *)malloc(s.len + 1);
        if (copy != NULL) {
            if (s.len > 0 && s.ptr != NULL) memcpy(copy, s.ptr, s.len);
            copy[s.len] = '\0';
            free(t->title);
            t->title = copy;
            t->title_len = s.len;
        }
    }
}

static int bled_hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/*
 * Validates and canonicalizes an untrusted OSC 7/9/1337 working directory string:
 *  - Decodes `file://[host]/path` URIs only when host is empty, `localhost`, or local hostname.
 *  - Rejects relative paths, NUL/control bytes, invalid percent-escapes, and non-directories.
 *  - Canonicalizes via realpath() and confirms S_ISDIR().
 * Returns true and writes NUL-terminated path into `out` (size `out_cap`) on success.
 */
static bool bled_sanitize_cwd_path(const char *raw, size_t raw_len, char *out, size_t out_cap) {
    if (raw == NULL || raw_len == 0 || raw_len >= PATH_MAX || out == NULL || out_cap < PATH_MAX) {
        return false;
    }
    for (size_t i = 0; i < raw_len; i++) {
        unsigned char ch = (unsigned char)raw[i];
        if (ch < 0x20u || ch == 0x7Fu) return false;
    }

    char decoded[PATH_MAX];
    size_t dlen = 0;

    if (raw_len > 7 &&
        (raw[0] == 'f' || raw[0] == 'F') &&
        (raw[1] == 'i' || raw[1] == 'I') &&
        (raw[2] == 'l' || raw[2] == 'L') &&
        (raw[3] == 'e' || raw[3] == 'E') &&
        raw[4] == ':' && raw[5] == '/' && raw[6] == '/') {
        const char *rest = raw + 7;
        size_t rest_len = raw_len - 7;
        size_t slash = 0;
        while (slash < rest_len && rest[slash] != '/') slash++;
        if (slash >= rest_len) return false;

        if (slash > 0) {
            char host[256];
            if (slash >= sizeof(host)) return false;
            memcpy(host, rest, slash);
            host[slash] = '\0';
            bool host_ok = (strcasecmp(host, "localhost") == 0);
            if (!host_ok) {
                char local_host[256];
                if (gethostname(local_host, sizeof(local_host)) == 0) {
                    local_host[sizeof(local_host) - 1] = '\0';
                    if (strcasecmp(host, local_host) == 0) host_ok = true;
                }
            }
            if (!host_ok) return false;
        }

        const char *p = rest + slash;
        size_t plen = rest_len - slash;
        for (size_t i = 0; i < plen; i++) {
            unsigned char byte = (unsigned char)p[i];
            if (byte == '%') {
                if (i + 2 >= plen) return false;
                int hi = bled_hex_val(p[i + 1]);
                int lo = bled_hex_val(p[i + 2]);
                if (hi < 0 || lo < 0) return false;
                byte = (unsigned char)((hi << 4) | lo);
                if (byte < 0x20u || byte == 0x7Fu) return false;
                i += 2;
            }
            if (dlen + 1 >= sizeof(decoded)) return false;
            decoded[dlen++] = (char)byte;
        }
        decoded[dlen] = '\0';
    } else {
        if (raw[0] != '/') return false;
        memcpy(decoded, raw, raw_len);
        decoded[raw_len] = '\0';
        dlen = raw_len;
    }

    if (dlen == 0 || decoded[0] != '/') return false;
    char resolved[PATH_MAX];
    if (realpath(decoded, resolved) == NULL) return false;
    struct stat st;
    if (stat(resolved, &st) != 0 || !S_ISDIR(st.st_mode)) return false;
    size_t rlen = strlen(resolved);
    if (rlen == 0 || rlen >= out_cap) return false;
    memcpy(out, resolved, rlen + 1);
    return true;
}

static void on_pwd_changed(GhosttyTerminal terminal, void *userdata) {
    BledTerm *t = (BledTerm *)userdata;
    if (t == NULL) return;
    GhosttyString s = {0};
    if (ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_PWD, &s) == GHOSTTY_SUCCESS) {
        char safe_pwd[PATH_MAX];
        if (!bled_sanitize_cwd_path((const char *)s.ptr, s.len, safe_pwd, sizeof(safe_pwd))) {
            return;
        }
        size_t safe_len = strlen(safe_pwd);
        char *copy = (char *)malloc(safe_len + 1);
        if (copy != NULL) {
            memcpy(copy, safe_pwd, safe_len + 1);
            free(t->pwd);
            t->pwd = copy;
            t->pwd_len = safe_len;
        }
    }
}

static void on_reset(GhosttyTerminal terminal, void *userdata) {
    (void)terminal;
    BledTerm *t = (BledTerm *)userdata;
    if (t == NULL) return;
    free(t->title);
    t->title = NULL;
    t->title_len = 0;
    free(t->pwd);
    t->pwd = NULL;
    t->pwd_len = 0;
    t->state_needs_update = true;
}

static bool on_color_scheme(
    GhosttyTerminal terminal,
    void *userdata,
    GhosttyColorScheme *out_scheme) {
    (void)terminal;
    BledTerm *t = (BledTerm *)userdata;
    if (t == NULL || out_scheme == NULL) return false;
    *out_scheme = t->is_light ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK;
    return true;
}

static bool on_size_query(
    GhosttyTerminal terminal,
    void *userdata,
    GhosttySizeReportSize *out_size) {
    (void)terminal;
    BledTerm *t = (BledTerm *)userdata;
    if (t == NULL || out_size == NULL) return false;
    out_size->rows = t->rows;
    out_size->columns = t->cols;
    out_size->cell_width = t->cell_width_px;
    out_size->cell_height = t->cell_height_px;
    return true;
}

static GhosttyString on_xtversion(GhosttyTerminal terminal, void *userdata) {
    (void)terminal;
    (void)userdata;
    static const char kVersion[] = "moss-ghostty-vt " GHOSTTY_VT_VERSION;
    GhosttyString s;
    s.ptr = (const uint8_t *)kVersion;
    s.len = sizeof(kVersion) - 1;
    return s;
}

static void sync_render_state(BledTerm *t) {
    if (t == NULL || !t->state_needs_update) return;
    ghostty_render_state_update(t->render_state, t->terminal);
    t->state_needs_update = false;
}

static void set_env_kv(const char *kv) {
    if (kv == NULL) return;
    const char *eq = strchr(kv, '=');
    if (eq == NULL || eq == kv) return;
    size_t klen = (size_t)(eq - kv);
    char *key = (char *)malloc(klen + 1);
    if (key == NULL) return;
    memcpy(key, kv, klen);
    key[klen] = '\0';
    setenv(key, eq + 1, 1);
    free(key);
}

static void reap_child(BledTerm *t) {
    if (t == NULL || !t->alive || t->pid <= 0) return;
    int status = 0;
    pid_t r = waitpid(t->pid, &status, WNOHANG);
    if (r == t->pid) {
        t->alive = 0;
        if (WIFEXITED(status)) {
            t->exit_status = WEXITSTATUS(status);
        } else if (WIFSIGNALED(status)) {
            t->exit_status = 128 + WTERMSIG(status);
        } else {
            t->exit_status = 0;
        }
    } else if (r < 0 && errno == ECHILD) {
        t->alive = 0;
        if (t->exit_status < 0) t->exit_status = 0;
    }
}

uint64_t bled_term_new_cmd(
    uint16_t cols,
    uint16_t rows,
    size_t scrollback_lines,
    const char *const *argv,
    size_t argc,
    const char *cwd,
    const char *const *env_kv,
    size_t env_count) {
    if (cols == 0) cols = 80;
    if (rows == 0) rows = 24;
    if (argv == NULL || argc == 0 || argv[0] == NULL || argv[0][0] == '\0') {
        return 0;
    }

    BledTerm *t = (BledTerm *)calloc(1, sizeof(BledTerm));
    if (t == NULL) return 0;
    t->master_fd = -1;
    t->pid = -1;
    t->exit_status = -1;
    t->cols = cols;
    t->rows = rows;
    t->cell_width_px = 9;
    t->cell_height_px = 19;
    t->default_fg = unpack_rgb(0xC8D3F5FFu);
    t->default_bg = unpack_rgb(0x222436FFu);
    t->default_cursor = unpack_rgb(0xC8D3F5FFu);
    t->has_explicit_cursor = true;
    t->is_light = false;
    t->state_needs_update = true;

    if (ghostty_terminal_new(NULL, &t->terminal, cols, rows) != GHOSTTY_SUCCESS) {
        free(t);
        return 0;
    }
    if (ghostty_render_state_new(NULL, &t->render_state) != GHOSTTY_SUCCESS ||
        ghostty_render_state_row_iterator_new(NULL, &t->row_iter) != GHOSTTY_SUCCESS ||
        ghostty_render_state_row_cells_new(NULL, &t->row_cells) != GHOSTTY_SUCCESS) {
        bled_term_free((uint64_t)(uintptr_t)t);
        return 0;
    }

    /* Configure libghostty-vt callbacks & defaults. */
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_USERDATA, t);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, (const void *)on_write_pty);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_BELL, (const void *)on_bell);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, (const void *)on_title_changed);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_PWD_CHANGED, (const void *)on_pwd_changed);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_RESET, (const void *)on_reset);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_SCHEME, (const void *)on_color_scheme);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_SIZE, (const void *)on_size_query);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_XTVERSION, (const void *)on_xtversion);

    const char *tn = "xterm-256color";
    GhosttyString tn_str = { .ptr = (const uint8_t *)tn, .len = strlen(tn) };
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_TERMINFO_NAME, &tn_str);

    if (scrollback_lines > 0) {
        /* Set generous byte limit alongside line limit so line limit governs history. */
        size_t max_bytes = 50u * 1024u * 1024u;
        ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &max_bytes);
        ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &scrollback_lines);
    }

    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &t->default_fg);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &t->default_bg);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &t->default_cursor);
    ghostty_terminal_resize(t->terminal, cols, rows, t->cell_width_px, t->cell_height_px);

    /* Create real macOS PTY pair. */
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_col = cols;
    ws.ws_row = rows;
    ws.ws_xpixel = (unsigned short)(cols * t->cell_width_px);
    ws.ws_ypixel = (unsigned short)(rows * t->cell_height_px);

    int master_fd = -1;
    int slave_fd = -1;
    if (openpty(&master_fd, &slave_fd, NULL, NULL, &ws) != 0) {
        bled_term_free((uint64_t)(uintptr_t)t);
        return 0;
    }

    /* Duplicate argv as NULL-terminated array before fork(). */
    char **child_argv = (char **)calloc(argc + 1, sizeof(char *));
    if (child_argv == NULL) {
        close(master_fd);
        close(slave_fd);
        bled_term_free((uint64_t)(uintptr_t)t);
        return 0;
    }
    for (size_t i = 0; i < argc; i++) {
        if (argv[i] == NULL) {
            child_argv[i] = NULL;
            break;
        }
        child_argv[i] = strdup(argv[i]);
        if (child_argv[i] == NULL) {
            for (size_t j = 0; j < i; j++) free(child_argv[j]);
            free(child_argv);
            close(master_fd);
            close(slave_fd);
            bled_term_free((uint64_t)(uintptr_t)t);
            return 0;
        }
    }

    char safe_cwd[PATH_MAX];
    bool has_safe_cwd = (cwd != NULL && cwd[0] != '\0' &&
                         bled_sanitize_cwd_path(cwd, strlen(cwd), safe_cwd, sizeof(safe_cwd)));

    pid_t pid = fork();
    if (pid < 0) {
        for (size_t i = 0; i < argc; i++) free(child_argv[i]);
        free(child_argv);
        close(master_fd);
        close(slave_fd);
        bled_term_free((uint64_t)(uintptr_t)t);
        return 0;
    }

    if (pid == 0) {
        /* Child process */
        close(master_fd);
        setsid();
        ioctl(slave_fd, TIOCSCTTY, 0);
        dup2(slave_fd, STDIN_FILENO);
        dup2(slave_fd, STDOUT_FILENO);
        dup2(slave_fd, STDERR_FILENO);
        if (slave_fd > STDERR_FILENO) close(slave_fd);

        signal(SIGPIPE, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);

        if (has_safe_cwd) {
            if (chdir(safe_cwd) != 0) {
                const char *home = getenv("HOME");
                if (home != NULL && home[0] == '/') (void)chdir(home);
            }
        }

        setenv("TERM", "xterm-256color", 1);
        setenv("COLORTERM", "truecolor", 1);
        setenv("TERM_PROGRAM", "moss", 1);
        if (getenv("LANG") == NULL) {
            setenv("LANG", "en_US.UTF-8", 1);
        }
        if (env_kv != NULL) {
            for (size_t i = 0; i < env_count; i++) {
                set_env_kv(env_kv[i]);
            }
        }

        execvp(child_argv[0], child_argv);
        _exit(127);
    }

    /* Parent process */
    close(slave_fd);
    for (size_t i = 0; i < argc; i++) free(child_argv[i]);
    free(child_argv);

    int flags = fcntl(master_fd, F_GETFL, 0);
    if (flags >= 0) {
        (void)fcntl(master_fd, F_SETFL, flags | O_NONBLOCK);
    }
    (void)fcntl(master_fd, F_SETFD, FD_CLOEXEC);

    t->master_fd = master_fd;
    t->pid = pid;
    t->alive = 1;

    sync_render_state(t);
    return (uint64_t)(uintptr_t)t;
}

uint64_t bled_term_new_cmd_packed(
    uint16_t cols,
    uint16_t rows,
    size_t scrollback_lines,
    const uint8_t *packed_argv,
    size_t packed_len,
    size_t argc,
    const char *cwd) {
    if (packed_argv == NULL || packed_len == 0 || argc == 0) return 0;

    char **argv = (char **)calloc(argc, sizeof(char *));
    if (argv == NULL) return 0;

    size_t off = 0;
    size_t count = 0;
    while (count < argc && off < packed_len) {
        const uint8_t *start = packed_argv + off;
        const uint8_t *nul = (const uint8_t *)memchr(start, '\0', packed_len - off);
        size_t slen = nul ? (size_t)(nul - start) : (packed_len - off);
        char *s = (char *)malloc(slen + 1);
        if (s == NULL) {
            for (size_t j = 0; j < count; j++) free(argv[j]);
            free(argv);
            return 0;
        }
        if (slen > 0) memcpy(s, start, slen);
        s[slen] = '\0';
        argv[count++] = s;
        off += slen + (nul ? 1u : 0u);
    }

    uint64_t h = 0;
    if (count > 0) {
        h = bled_term_new_cmd(
            cols, rows, scrollback_lines,
            (const char *const *)argv, count,
            cwd, NULL, 0);
    }
    for (size_t j = 0; j < count; j++) free(argv[j]);
    free(argv);
    return h;
}

uint64_t bled_term_new(
    uint16_t cols,
    uint16_t rows,
    size_t scrollback_lines,
    const char *shell,
    const char *cwd,
    const char *const *env_kv,
    size_t env_count) {
    const char *sh = shell;
    if (sh == NULL || sh[0] != '/') {
        sh = getenv("SHELL");
    }
    if (sh == NULL || sh[0] != '/') {
        sh = "/bin/zsh";
    }
    const char *argv[2] = { sh, "-l" };
    return bled_term_new_cmd(cols, rows, scrollback_lines, argv, 2, cwd, env_kv, env_count);
}

void bled_term_free(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return;

    if (t->master_fd >= 0) {
        close(t->master_fd);
        t->master_fd = -1;
    }

    if (t->alive && t->pid > 0) {
        kill(t->pid, SIGHUP);
        reap_child(t);
    }

    if (t->row_cells != NULL) ghostty_render_state_row_cells_free(t->row_cells);
    if (t->row_iter != NULL) ghostty_render_state_row_iterator_free(t->row_iter);
    if (t->render_state != NULL) ghostty_render_state_free(t->render_state);
    if (t->terminal != NULL) ghostty_terminal_free(t->terminal);

    free(t->title);
    free(t->pwd);
    free(t->pending_tx);
    free(t);
}

int bled_term_fd(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    return t->master_fd;
}

int bled_term_pid(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL || !t->alive) return -1;
    return (int)t->pid;
}

int bled_term_is_alive(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return 0;
    reap_child(t);
    return t->alive ? 1 : 0;
}

int bled_term_exit_status(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    reap_child(t);
    return t->alive ? -1 : t->exit_status;
}

int bled_term_resize_px(
    uint64_t handle,
    uint16_t cols,
    uint16_t rows,
    uint32_t cell_width_px,
    uint32_t cell_height_px) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL || cols == 0 || rows == 0) return -1;

    if (cell_width_px == 0) cell_width_px = t->cell_width_px;
    if (cell_height_px == 0) cell_height_px = t->cell_height_px;

    t->cols = cols;
    t->rows = rows;
    t->cell_width_px = cell_width_px;
    t->cell_height_px = cell_height_px;

    if (t->master_fd >= 0) {
        struct winsize ws;
        memset(&ws, 0, sizeof(ws));
        ws.ws_col = cols;
        ws.ws_row = rows;
        ws.ws_xpixel = (unsigned short)(cols * cell_width_px);
        ws.ws_ypixel = (unsigned short)(rows * cell_height_px);
        (void)ioctl(t->master_fd, TIOCSWINSZ, &ws);
    }

    if (ghostty_terminal_resize(t->terminal, cols, rows, cell_width_px, cell_height_px) != GHOSTTY_SUCCESS) {
        return -1;
    }

    t->state_needs_update = true;
    sync_render_state(t);
    return 0;
}

int bled_term_resize(uint64_t handle, uint16_t cols, uint16_t rows) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    return bled_term_resize_px(handle, cols, rows, t->cell_width_px, t->cell_height_px);
}

int bled_term_pump(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    if (t->master_fd < 0) return -1;

    (void)flush_tx(t);

    uint8_t buf[BLED_READ_CHUNK];
    int total = 0;
    int eof = 0;

    while ((size_t)total < BLED_MAX_PUMP_BYTES) {
        ssize_t n = read(t->master_fd, buf, sizeof(buf));
        if (n > 0) {
            ghostty_terminal_vt_write(t->terminal, buf, (size_t)n);
            total += (int)n;
            t->state_needs_update = true;
        } else if (n == 0) {
            eof = 1;
            break;
        } else if (errno == EINTR) {
            continue;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            break;
        } else if (errno == EIO) {
            /* On macOS, slave PTY close delivers EIO on master read. */
            eof = 1;
            break;
        } else {
            eof = 1;
            break;
        }
    }

    (void)flush_tx(t);
    sync_render_state(t);
    reap_child(t);

    if (total > 0) return total;
    if (eof) return -1;
    return 0;
}

int64_t bled_term_write(uint64_t handle, const uint8_t *ptr, size_t len) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL || t->master_fd < 0) return -1;
    if (len == 0) return 0;
    if (ptr == NULL) return -1;

    if (t->pending_off < t->pending_len) {
        (void)flush_tx(t);
    }
    if (t->pending_off < t->pending_len) {
        queue_tx(t, ptr, len);
        return (int64_t)len;
    }

    size_t written = 0;
    while (written < len) {
        ssize_t n = write(t->master_fd, ptr + written, len - written);
        if (n > 0) {
            written += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            queue_tx(t, ptr + written, len - written);
            return (int64_t)len;
        } else {
            return written > 0 ? (int64_t)written : -1;
        }
    }
    return (int64_t)written;
}

typedef struct {
    const uint8_t *data;
    size_t len;
} PasteCtx;

static bool paste_mime_reader(void *userdata, GhosttyString mime, GhosttyWriter writer) {
    (void)mime;
    PasteCtx *ctx = (PasteCtx *)userdata;
    if (ctx == NULL || ctx->len == 0) return true;
    return writer.write(writer.userdata, ctx->data, ctx->len);
}

int bled_term_paste(uint64_t handle, const uint8_t *ptr, size_t len, int allow_unsafe) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL || t->master_fd < 0) return -1;
    if (len == 0) return 0;
    if (ptr == NULL) return -1;

    const char *plain = "text/plain";
    GhosttyString mime = { .ptr = (const uint8_t *)plain, .len = strlen(plain) };
    PasteCtx ctx = { .data = ptr, .len = len };

    GhosttyPaste paste = GHOSTTY_INIT_SIZED(GhosttyPaste);
    paste.location = GHOSTTY_CLIPBOARD_LOCATION_STANDARD;
    paste.source = GHOSTTY_PASTE_SOURCE_CLIPBOARD;
    paste.mimes = &mime;
    paste.mimes_len = 1;
    paste.reader.read = paste_mime_reader;
    paste.reader.userdata = &ctx;
    paste.allow_unsafe = (allow_unsafe != 0);

    bool pasted = false;
    GhosttyResult res = ghostty_terminal_paste(t->terminal, &paste, &pasted);
    (void)flush_tx(t);
    if (res == GHOSTTY_REJECTED) return 1;
    return (res == GHOSTTY_SUCCESS) ? 0 : -1;
}

int bled_term_scroll(uint64_t handle, int32_t delta_rows) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    GhosttyTerminalScrollViewport vp;
    memset(&vp, 0, sizeof(vp));
    vp.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA;
    vp.value.delta = (intptr_t)delta_rows;
    if (ghostty_terminal_scroll_viewport(t->terminal, vp) != GHOSTTY_SUCCESS) {
        return -1;
    }
    t->state_needs_update = true;
    sync_render_state(t);
    return 0;
}

int bled_term_scroll_bottom(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    GhosttyTerminalScrollViewport vp;
    memset(&vp, 0, sizeof(vp));
    vp.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM;
    if (ghostty_terminal_scroll_viewport(t->terminal, vp) != GHOSTTY_SUCCESS) {
        return -1;
    }
    t->state_needs_update = true;
    sync_render_state(t);
    return 0;
}

int bled_term_get_scrollbar(
    uint64_t handle,
    uint64_t *out_total,
    uint64_t *out_offset,
    uint64_t *out_len) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    GhosttyTerminalScrollbar sb = {0};
    if (ghostty_terminal_get(t->terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &sb) != GHOSTTY_SUCCESS) {
        return -1;
    }
    if (out_total) *out_total = sb.total;
    if (out_offset) *out_offset = sb.offset;
    if (out_len) *out_len = sb.len;
    return 0;
}

void bled_term_set_theme(
    uint64_t handle,
    uint32_t fg_rgba,
    uint32_t bg_rgba,
    uint32_t cursor_rgba,
    const uint32_t *palette16_rgba) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return;

    t->default_fg = unpack_rgb(fg_rgba);
    t->default_bg = unpack_rgb(bg_rgba);
    t->default_cursor = unpack_rgb(cursor_rgba);
    t->has_explicit_cursor = true;
    t->is_light = ghostty_color_perceived_luminance(&t->default_bg) > 0.5;

    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &t->default_fg);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &t->default_bg);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &t->default_cursor);

    GhosttyColorRgb palette[256];
    ghostty_color_palette_default(palette);
    if (palette16_rgba != NULL) {
        for (int i = 0; i < 16; i++) {
            palette[i] = unpack_rgb(palette16_rgba[i]);
        }
    }
    ghostty_color_palette_generate(
        palette,
        NULL,
        &t->default_bg,
        &t->default_fg,
        true,
        palette);
    ghostty_terminal_set(t->terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, palette);

    t->state_needs_update = true;
    sync_render_state(t);
}

int bled_term_get_colors(
    uint64_t handle,
    uint32_t *out_fg_rgba,
    uint32_t *out_bg_rgba,
    uint32_t *out_cursor_rgba) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    sync_render_state(t);

    GhosttyColorRgb fg = t->default_fg;
    GhosttyColorRgb bg = t->default_bg;
    GhosttyColorRgb cur = t->default_cursor;
    (void)ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_COLOR_FOREGROUND, &fg);
    (void)ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_COLOR_BACKGROUND, &bg);
    if (ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_COLOR_CURSOR, &cur) != GHOSTTY_SUCCESS) {
        cur = t->has_explicit_cursor ? t->default_cursor : fg;
    }

    if (out_fg_rgba) *out_fg_rgba = pack_rgba(fg, 0xFFu);
    if (out_bg_rgba) *out_bg_rgba = pack_rgba(bg, 0xFFu);
    if (out_cursor_rgba) *out_cursor_rgba = pack_rgba(cur, 0xFFu);
    return 0;
}

int bled_term_get_cursor(
    uint64_t handle,
    uint16_t *out_col,
    uint16_t *out_row,
    int *out_visible,
    int *out_style) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    sync_render_state(t);

    GhosttyRenderStateCursor c = GHOSTTY_INIT_SIZED(GhosttyRenderStateCursor);
    if (ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_CURSOR, &c) != GHOSTTY_SUCCESS) {
        return -1;
    }
    if (out_col) *out_col = c.viewport_has_value ? c.viewport_x : 0;
    if (out_row) *out_row = c.viewport_has_value ? c.viewport_y : 0;
    if (out_visible) *out_visible = (c.visible && c.viewport_has_value) ? 1 : 0;
    if (out_style) *out_style = (int)c.visual_style;
    return 0;
}

int bled_term_get_size(uint64_t handle, uint16_t *out_cols, uint16_t *out_rows) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;
    if (out_cols) *out_cols = t->cols;
    if (out_rows) *out_rows = t->rows;
    return 0;
}

int bled_term_get_modes(
    uint64_t handle,
    int *out_alt_screen,
    int *out_bracketed_paste,
    int *out_app_cursor,
    int *out_mouse_tracking) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return -1;

    if (out_alt_screen) {
        GhosttyTerminalScreen scr = GHOSTTY_TERMINAL_SCREEN_PRIMARY;
        (void)ghostty_terminal_get(t->terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &scr);
        *out_alt_screen = (scr == GHOSTTY_TERMINAL_SCREEN_ALTERNATE) ? 1 : 0;
    }
    if (out_bracketed_paste) {
        GhosttyTerminalModeConfig mc = { .mode = GHOSTTY_MODE_BRACKETED_PASTE, .value = false };
        (void)ghostty_terminal_get(t->terminal, GHOSTTY_TERMINAL_DATA_MODE, &mc);
        *out_bracketed_paste = mc.value ? 1 : 0;
    }
    if (out_app_cursor) {
        GhosttyTerminalModeConfig mc = { .mode = GHOSTTY_MODE_CURSOR_KEYS, .value = false };
        (void)ghostty_terminal_get(t->terminal, GHOSTTY_TERMINAL_DATA_MODE, &mc);
        *out_app_cursor = mc.value ? 1 : 0;
    }
    if (out_mouse_tracking) {
        bool mt = false;
        (void)ghostty_terminal_get(t->terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &mt);
        *out_mouse_tracking = mt ? 1 : 0;
    }
    return 0;
}

size_t bled_term_get_title(uint64_t handle, char *buf, size_t cap) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return copy_cstr("", 0, buf, cap);
    return copy_cstr(t->title ? t->title : "", t->title_len, buf, cap);
}

size_t bled_term_get_pwd(uint64_t handle, char *buf, size_t cap) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return copy_cstr("", 0, buf, cap);
    return copy_cstr(t->pwd ? t->pwd : "", t->pwd_len, buf, cap);
}

int bled_term_take_bell(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return 0;
    int v = t->bell_flag;
    t->bell_flag = 0;
    return v;
}

int bled_term_is_dirty(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return 0;
    sync_render_state(t);
    GhosttyRenderStateDirty d = GHOSTTY_RENDER_STATE_DIRTY_FALSE;
    if (ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_DIRTY, &d) != GHOSTTY_SUCCESS) {
        return 0;
    }
    return (int)d;
}

void bled_term_mark_clean(uint64_t handle) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return;
    ghostty_render_state_clean(t->render_state);
}

int bled_term_read_rows(
    uint64_t handle,
    uint16_t row_start,
    uint16_t row_count,
    BledTermCell *out_cells,
    uint32_t *out_cols) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL || out_cells == NULL) return -1;
    sync_render_state(t);

    uint16_t cols = 0;
    uint16_t rows = 0;
    ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_COLS, &cols);
    ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_ROWS, &rows);
    if (out_cols) *out_cols = (uint32_t)cols;

    if (row_start >= rows || row_count == 0 || cols == 0) {
        return 0;
    }
    uint16_t end = (uint16_t)(row_start + row_count);
    if (end > rows || end < row_start) end = rows;

    GhosttyColorRgb def_fg = t->default_fg;
    GhosttyColorRgb def_bg = t->default_bg;
    (void)ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_COLOR_FOREGROUND, &def_fg);
    (void)ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_COLOR_BACKGROUND, &def_bg);
    uint32_t def_fg_rgba = pack_rgba(def_fg, 0xFFu);
    uint32_t def_bg_rgba = pack_rgba(def_bg, 0xFFu);

    if (ghostty_render_state_get(
            t->render_state,
            GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
            &t->row_iter) != GHOSTTY_SUCCESS) {
        return -1;
    }

    int written_rows = 0;
    uint16_t y = 0;
    while (ghostty_render_state_row_iterator_next(t->row_iter)) {
        if (y >= end) break;
        if (y >= row_start) {
            BledTermCell *row_out = out_cells + (size_t)written_rows * (size_t)cols;

            if (ghostty_render_state_row_get(
                    t->row_iter,
                    GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
                    &t->row_cells) != GHOSTTY_SUCCESS) {
                memset(row_out, 0, sizeof(BledTermCell) * (size_t)cols);
                written_rows++;
                y++;
                continue;
            }

            uint16_t x = 0;
            while (ghostty_render_state_row_cells_next(t->row_cells) && x < cols) {
                BledTermCell out = { 0, def_fg_rgba, def_bg_rgba, 0 };

                GhosttyCell raw = 0;
                if (ghostty_render_state_row_cells_get(
                        t->row_cells,
                        GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW,
                        &raw) == GHOSTTY_SUCCESS) {
                    uint32_t cp = 0;
                    (void)ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &cp);
                    out.cp = cp;

                    GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
                    (void)ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);
                    if (wide == GHOSTTY_CELL_WIDE_WIDE) {
                        out.flags |= BLED_TERM_CELL_WIDE;
                    } else if (wide == GHOSTTY_CELL_WIDE_SPACER_TAIL) {
                        out.flags |= BLED_TERM_CELL_WIDE_TAIL;
                    }
                }

                GhosttyColorRgb fg_rgb;
                if (ghostty_render_state_row_cells_get(
                        t->row_cells,
                        GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR,
                        &fg_rgb) == GHOSTTY_SUCCESS) {
                    out.fg = pack_rgba(fg_rgb, 0xFFu);
                }

                GhosttyColorRgb bg_rgb;
                if (ghostty_render_state_row_cells_get(
                        t->row_cells,
                        GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR,
                        &bg_rgb) == GHOSTTY_SUCCESS) {
                    out.bg = pack_rgba(bg_rgb, 0xFFu);
                }

                bool has_styling = false;
                (void)ghostty_render_state_row_cells_get(
                    t->row_cells,
                    GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_HAS_STYLING,
                    &has_styling);
                if (has_styling) {
                    GhosttyStyle style;
                    ghostty_style_default(&style);
                    if (ghostty_render_state_row_cells_get(
                            t->row_cells,
                            GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE,
                            &style) == GHOSTTY_SUCCESS) {
                        if (style.flags & GHOSTTY_STYLE_FLAG_BOLD) out.flags |= BLED_TERM_CELL_BOLD;
                        if (style.flags & GHOSTTY_STYLE_FLAG_ITALIC) out.flags |= BLED_TERM_CELL_ITALIC;
                        if (style.flags & GHOSTTY_STYLE_FLAG_FAINT) out.flags |= BLED_TERM_CELL_DIM;
                        if (style.flags & GHOSTTY_STYLE_FLAG_BLINK) out.flags |= BLED_TERM_CELL_BLINK;
                        if (style.flags & GHOSTTY_STYLE_FLAG_STRIKETHROUGH) out.flags |= BLED_TERM_CELL_STRIKETHROUGH;
                        if (style.flags & GHOSTTY_STYLE_FLAG_INVISIBLE) out.flags |= BLED_TERM_CELL_INVISIBLE;
                        if (style.flags & GHOSTTY_STYLE_FLAG_OVERLINE) out.flags |= BLED_TERM_CELL_OVERLINE;
                        if (GHOSTTY_STYLE_UNDERLINE(style) != GHOSTTY_SGR_UNDERLINE_NONE) {
                            out.flags |= BLED_TERM_CELL_UNDERLINE;
                        }
                        if (style.flags & GHOSTTY_STYLE_FLAG_INVERSE) {
                            out.flags |= BLED_TERM_CELL_INVERSE;
                            uint32_t tmp = out.fg;
                            out.fg = out.bg;
                            out.bg = tmp;
                        }
                    }
                }

                bool selected = false;
                if (ghostty_render_state_row_cells_get(
                        t->row_cells,
                        GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED,
                        &selected) == GHOSTTY_SUCCESS && selected) {
                    out.flags |= BLED_TERM_CELL_SELECTED;
                }

                row_out[x] = out;
                x++;
            }
            for (; x < cols; x++) {
                row_out[x].cp = 0;
                row_out[x].fg = def_fg_rgba;
                row_out[x].bg = def_bg_rgba;
                row_out[x].flags = 0;
            }
            written_rows++;
        }
        y++;
    }

    return written_rows;
}

size_t bled_term_read_row_utf8(uint64_t handle, uint16_t row, char *buf, size_t cap) {
    BledTerm *t = term_from_handle(handle);
    if (t == NULL) return copy_cstr("", 0, buf, cap);
    sync_render_state(t);

    uint16_t rows = 0;
    ghostty_render_state_get(t->render_state, GHOSTTY_RENDER_STATE_DATA_ROWS, &rows);
    if (row >= rows) return copy_cstr("", 0, buf, cap);

    if (ghostty_render_state_get(
            t->render_state,
            GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR,
            &t->row_iter) != GHOSTTY_SUCCESS) {
        return copy_cstr("", 0, buf, cap);
    }

    uint16_t y = 0;
    while (ghostty_render_state_row_iterator_next(t->row_iter)) {
        if (y == row) break;
        y++;
    }
    if (y != row) return copy_cstr("", 0, buf, cap);

    if (ghostty_render_state_row_get(
            t->row_iter,
            GHOSTTY_RENDER_STATE_ROW_DATA_CELLS,
            &t->row_cells) != GHOSTTY_SUCCESS) {
        return copy_cstr("", 0, buf, cap);
    }

    /* Build row UTF-8 into a dynamic scratch buffer so trailing empties can be trimmed cleanly. */
    size_t tmp_cap = 256;
    size_t tmp_len = 0;
    size_t last_non_empty = 0;
    char *tmp = (char *)malloc(tmp_cap);
    if (tmp == NULL) return copy_cstr("", 0, buf, cap);

    while (ghostty_render_state_row_cells_next(t->row_cells)) {
        GhosttyCell raw = 0;
        if (ghostty_render_state_row_cells_get(
                t->row_cells,
                GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW,
                &raw) == GHOSTTY_SUCCESS) {
            GhosttyCellWide wide = GHOSTTY_CELL_WIDE_NARROW;
            (void)ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide);
            if (wide == GHOSTTY_CELL_WIDE_SPACER_TAIL) continue;
        }

        uint8_t cell_utf8[64];
        GhosttyBuffer gb = { .ptr = cell_utf8, .cap = sizeof(cell_utf8), .len = 0 };
        GhosttyResult gr = ghostty_render_state_row_cells_get(
            t->row_cells,
            GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8,
            &gb);
        if (gr == GHOSTTY_OUT_OF_SPACE && gb.len > 0) {
            uint8_t *big = (uint8_t *)malloc(gb.len);
            if (big != NULL) {
                GhosttyBuffer gb2 = { .ptr = big, .cap = gb.len, .len = 0 };
                if (ghostty_render_state_row_cells_get(
                        t->row_cells,
                        GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8,
                        &gb2) == GHOSTTY_SUCCESS && gb2.len > 0) {
                    while (tmp_len + gb2.len > tmp_cap) {
                        tmp_cap *= 2;
                        char *n = (char *)realloc(tmp, tmp_cap);
                        if (n == NULL) {
                            free(big);
                            free(tmp);
                            return copy_cstr("", 0, buf, cap);
                        }
                        tmp = n;
                    }
                    memcpy(tmp + tmp_len, big, gb2.len);
                    tmp_len += gb2.len;
                    last_non_empty = tmp_len;
                }
                free(big);
            }
            continue;
        }

        if (gr == GHOSTTY_SUCCESS && gb.len > 0) {
            while (tmp_len + gb.len > tmp_cap) {
                tmp_cap *= 2;
                char *n = (char *)realloc(tmp, tmp_cap);
                if (n == NULL) {
                    free(tmp);
                    return copy_cstr("", 0, buf, cap);
                }
                tmp = n;
            }
            memcpy(tmp + tmp_len, cell_utf8, gb.len);
            tmp_len += gb.len;
            if (!(gb.len == 1 && cell_utf8[0] == ' ')) {
                last_non_empty = tmp_len;
            }
        } else {
            if (tmp_len + 1 > tmp_cap) {
                tmp_cap *= 2;
                char *n = (char *)realloc(tmp, tmp_cap);
                if (n == NULL) {
                    free(tmp);
                    return copy_cstr("", 0, buf, cap);
                }
                tmp = n;
            }
            tmp[tmp_len++] = ' ';
        }
    }

    size_t out_len = last_non_empty;
    size_t ret = copy_cstr(tmp, out_len, buf, cap);
    free(tmp);
    return ret;
}

size_t bled_term_version(char *buf, size_t cap) {
    const char *v = ghostty_version();
    if (v == NULL) v = GHOSTTY_VT_VERSION;
    return copy_cstr(v, strlen(v), buf, cap);
}
