#define _DARWIN_C_SOURCE

#include "moss_cli.h"

#include <errno.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int copy_path_out(const char *src, char *out_buf, int out_cap) {
    if (src == NULL || out_buf == NULL || out_cap <= 1) return 0;
    size_t len = strlen(src);
    if (len == 0 || len >= (size_t)out_cap) return 0;
    memcpy(out_buf, src, len + 1);
    return (int)len;
}

int moss_cli_executable_path(char *out_buf, int out_cap) {
    if (out_buf == NULL || out_cap <= 1) return 0;
    out_buf[0] = '\0';

    char stack_buf[PATH_MAX];
    uint32_t size = (uint32_t)sizeof(stack_buf);
    char *raw = stack_buf;
    char *heap_buf = NULL;

    if (_NSGetExecutablePath(stack_buf, &size) != 0) {
        if (size == 0 || size > 65536u) return 0;
        heap_buf = (char *)malloc((size_t)size);
        if (heap_buf == NULL) return 0;
        if (_NSGetExecutablePath(heap_buf, &size) != 0) {
            free(heap_buf);
            return 0;
        }
        raw = heap_buf;
    }

    char resolved[PATH_MAX];
    const char *final_path = realpath(raw, resolved);
    if (final_path == NULL) {
        final_path = raw;
    }

    int written = copy_path_out(final_path, out_buf, out_cap);
    free(heap_buf);
    return written;
}

int moss_cli_inspect_path(const char *link_path, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) {
        out_buf[0] = '\0';
    }
    if (link_path == NULL || link_path[0] == '\0') return -1;

    struct stat st;
    if (lstat(link_path, &st) != 0) {
        if (errno == ENOENT) return 0;
        return -1;
    }
    if (!S_ISLNK(st.st_mode)) {
        return 2;
    }

    if (out_buf != NULL && out_cap > 1) {
        char raw[PATH_MAX];
        ssize_t n = readlink(link_path, raw, sizeof(raw) - 1);
        if (n < 0) return -1;
        raw[n] = '\0';

        char resolved[PATH_MAX];
        const char *final_path = realpath(link_path, resolved);
        if (final_path == NULL) {
            final_path = raw;
        }
        (void)copy_path_out(final_path, out_buf, out_cap);
    }
    return 1;
}

int moss_cli_install_symlink(const char *target_path, const char *link_path) {
    if (target_path == NULL || target_path[0] == '\0' ||
        link_path == NULL || link_path[0] == '\0') {
        return 1;
    }

    struct stat st;
    if (lstat(link_path, &st) == 0) {
        if (!S_ISLNK(st.st_mode)) {
            return 2;
        }
    } else if (errno != ENOENT) {
        return 3;
    }

    char tmp_path[PATH_MAX];
    int tmp_len = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%ld", link_path, (long)getpid());
    if (tmp_len <= 0 || tmp_len >= (int)sizeof(tmp_path)) {
        return 3;
    }

    (void)unlink(tmp_path);
    if (symlink(target_path, tmp_path) != 0) {
        return 3;
    }
    if (rename(tmp_path, link_path) != 0) {
        (void)unlink(tmp_path);
        return 4;
    }
    return 0;
}
