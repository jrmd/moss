#include "ghostty_bridge.h"

#include <assert.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void pump_until_eof_or_match(uint64_t h, const char *needle, int max_ms) {
    int elapsed = 0;
    char rowbuf[1024];
    uint16_t cols = 0, rows = 0;
    bled_term_get_size(h, &cols, &rows);

    while (elapsed < max_ms) {
        int fd = bled_term_fd(h);
        if (fd < 0) break;

        struct pollfd pfd = { .fd = fd, .events = POLLIN, .revents = 0 };
        int pr = poll(&pfd, 1, 20);
        if (pr > 0) {
            int n = bled_term_pump(h);
            if (n < 0) break;
        } else {
            (void)bled_term_pump(h);
        }

        if (needle != NULL) {
            for (uint16_t r = 0; r < rows; r++) {
                bled_term_read_row_utf8(h, r, rowbuf, sizeof(rowbuf));
                if (strstr(rowbuf, needle) != NULL) return;
            }
        }
        elapsed += 20;
    }
}

static int find_text_in_cells(
    uint64_t h,
    const char *needle,
    uint16_t *out_row,
    uint16_t *out_col,
    BledTermCell *out_first_cell) {
    uint16_t cols = 0, rows = 0;
    bled_term_get_size(h, &cols, &rows);
    size_t ncells = (size_t)cols * (size_t)rows;
    BledTermCell *cells = (BledTermCell *)calloc(ncells, sizeof(BledTermCell));
    assert(cells != NULL);

    uint32_t read_cols = 0;
    int got_rows = bled_term_read_rows(h, 0, rows, cells, &read_cols);
    assert(got_rows == rows);
    assert(read_cols == cols);

    size_t nlen = strlen(needle);
    int found = 0;
    for (uint16_t r = 0; r < rows && !found; r++) {
        for (uint16_t c = 0; c + nlen <= cols; c++) {
            int match = 1;
            for (size_t i = 0; i < nlen; i++) {
                if (cells[(size_t)r * cols + c + i].cp != (uint32_t)(unsigned char)needle[i]) {
                    match = 0;
                    break;
                }
            }
            if (match) {
                if (out_row) *out_row = r;
                if (out_col) *out_col = c;
                if (out_first_cell) *out_first_cell = cells[(size_t)r * cols + c];
                found = 1;
                break;
            }
        }
    }

    free(cells);
    return found;
}

int main(void) {
    char ver[64] = {0};
    bled_term_version(ver, sizeof(ver));
    printf("libghostty-vt version: %s\n", ver);

    /* Test 1: colored output + cell reading + theme */
    {
        const char *argv[] = {
            "/bin/sh",
            "-c",
            "printf '\\033]0;BledTestTitle\\007\\033[31;1mHELLO_GHOSTTY\\033[0m\\r\\n'"
        };
        uint64_t h = bled_term_new_cmd(80, 24, 1000, argv, 3, "/tmp", NULL, 0);
        assert(h != 0);

        uint32_t pal[16] = {
            0x1B1D2BFFu, 0xFF757FFFu, 0xC3E88DFFu, 0xFFC777FFu,
            0x82AAFFFFu, 0xC099FFFFu, 0x86E1FCFFu, 0x828BB8FFu,
            0x444A73FFu, 0xFF8D94FFu, 0xC7FB6DFFu, 0xFFD8ABFFu,
            0x9AB8FFFFu, 0xCAABFFFFu, 0xB2EBFFFFu, 0xC8D3F5FFu,
        };
        bled_term_set_theme(h, 0xC8D3F5FFu, 0x222436FFu, 0xC8D3F5FFu, pal);

        pump_until_eof_or_match(h, NULL, 2000);

        uint16_t row = 0, col = 0;
        BledTermCell first = {0};
        int ok = find_text_in_cells(h, "HELLO_GHOSTTY", &row, &col, &first);
        assert(ok == 1);
        printf("Test 1 PASS: found HELLO_GHOSTTY at (%u,%u) fg=0x%08X bg=0x%08X flags=0x%X\n",
               row, col, first.fg, first.bg, first.flags);
        assert(first.fg == 0xFF757FFFu);
        assert((first.flags & BLED_TERM_CELL_BOLD) != 0);

        char title[128] = {0};
        bled_term_get_title(h, title, sizeof(title));
        assert(strcmp(title, "BledTestTitle") == 0);
        printf("Test 1b PASS: title='%s'\n", title);

        char rowbuf[256] = {0};
        bled_term_read_row_utf8(h, row, rowbuf, sizeof(rowbuf));
        assert(strstr(rowbuf, "HELLO_GHOSTTY") != NULL);

        assert(bled_term_resize(h, 100, 30) == 0);
        uint16_t nc = 0, nr = 0;
        bled_term_get_size(h, &nc, &nr);
        assert(nc == 100 && nr == 30);

        bled_term_mark_clean(h);
        assert(bled_term_is_dirty(h) == BLED_TERM_DIRTY_NONE);
        bled_term_free(h);
    }

    /* Test 2: interactive write + scrollback + paste + alt screen */
    {
        const char *argv[] = { "/bin/sh", "-i" };
        uint64_t h = bled_term_new_cmd(80, 10, 500, argv, 2, "/tmp", NULL, 0);
        assert(h != 0);
        assert(bled_term_is_alive(h) == 1);

        const char *cmd = "echo $((40 + 2))\r";
        assert(bled_term_write(h, (const uint8_t *)cmd, strlen(cmd)) == (int64_t)strlen(cmd));
        pump_until_eof_or_match(h, "42", 2000);

        uint16_t r = 0, c = 0;
        assert(find_text_in_cells(h, "42", &r, &c, NULL) == 1);
        printf("Test 2a PASS: interactive echo -> '42' at (%u,%u)\n", r, c);

        /* Scrollback test: print 30 numbered lines into 10-row viewport. */
        const char *sb_cmd = "i=1; while [ $i -le 30 ]; do echo LINE_$i; i=$((i+1)); done\r";
        assert(bled_term_write(h, (const uint8_t *)sb_cmd, strlen(sb_cmd)) == (int64_t)strlen(sb_cmd));
        pump_until_eof_or_match(h, "LINE_30", 2000);
        assert(find_text_in_cells(h, "LINE_30", NULL, NULL, NULL) == 1);

        uint64_t total = 0, offset = 0, len = 0;
        assert(bled_term_get_scrollbar(h, &total, &offset, &len) == 0);
        assert(total > 10);
        assert(bled_term_scroll(h, -25) == 0);
        assert(find_text_in_cells(h, "LINE_1", NULL, NULL, NULL) == 1);
        assert(bled_term_scroll_bottom(h) == 0);
        assert(find_text_in_cells(h, "LINE_30", NULL, NULL, NULL) == 1);
        printf("Test 2b PASS: scrollback total=%llu offset=%llu len=%llu\n",
               (unsigned long long)total, (unsigned long long)offset, (unsigned long long)len);

        /* Alt screen toggle test. Split literal in command so shell echo doesn't falsely match. */
        const char *alt_on = "printf '\\033[?1049h\\033[?2004hALT''_ACTIVE'\r";
        assert(bled_term_write(h, (const uint8_t *)alt_on, strlen(alt_on)) == (int64_t)strlen(alt_on));
        pump_until_eof_or_match(h, "ALT_ACTIVE", 2000);
        int alt = 0, bp = 0, app = 0, mouse = 0;
        assert(bled_term_get_modes(h, &alt, &bp, &app, &mouse) == 0);
        assert(alt == 1 && bp == 1);
        printf("Test 2c PASS: alt_screen=%d bracketed_paste=%d\n", alt, bp);

        /* Exit alt screen and test paste + exit. */
        const char *alt_off = "printf '\\033[?1049l\\033[?2004l'\r";
        assert(bled_term_write(h, (const uint8_t *)alt_off, strlen(alt_off)) == (int64_t)strlen(alt_off));
        pump_until_eof_or_match(h, "LINE_30", 2000);
        assert(bled_term_get_modes(h, &alt, &bp, NULL, NULL) == 0);
        assert(alt == 0);

        const char *p = "echo PASTE''_OK\r";
        assert(bled_term_paste(h, (const uint8_t *)p, strlen(p), 1) == 0);
        pump_until_eof_or_match(h, "PASTE_OK", 2000);
        assert(find_text_in_cells(h, "PASTE_OK", NULL, NULL, NULL) == 1);
        printf("Test 2d PASS: paste -> PASTE_OK\n");

        const char *exit_cmd = "exit 0\r";
        bled_term_write(h, (const uint8_t *)exit_cmd, strlen(exit_cmd));
        pump_until_eof_or_match(h, NULL, 1000);
        bled_term_free(h);
    }

    printf("ALL BRIDGE TESTS PASSED\n");
    return 0;
}
