#define _DARWIN_C_SOURCE

#include "moss_cli.h"

#include <arpa/inet.h>
#include <errno.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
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

static int moss_is_disallowed_ipv4_host_order(uint32_t ip) {
    uint32_t a = (ip >> 24) & 0xFFu;
    uint32_t b = (ip >> 16) & 0xFFu;
    uint32_t c = (ip >> 8) & 0xFFu;
    if (a == 0u) return 1;                             /* 0.0.0.0/8 */
    if (a == 10u) return 1;                            /* 10.0.0.0/8 RFC1918 */
    if (a == 100u && b >= 64u && b <= 127u) return 1;  /* 100.64.0.0/10 CGNAT */
    if (a == 127u) return 1;                           /* 127.0.0.0/8 loopback */
    if (a == 169u && b == 254u) return 1;              /* 169.254.0.0/16 link-local / metadata */
    if (a == 172u && b >= 16u && b <= 31u) return 1;   /* 172.16.0.0/12 RFC1918 */
    if (a == 192u && b == 0u && c == 0u) return 1;     /* 192.0.0.0/24 IETF */
    if (a == 192u && b == 0u && c == 2u) return 1;     /* 192.0.2.0/24 TEST-NET-1 */
    if (a == 192u && b == 168u) return 1;              /* 192.168.0.0/16 RFC1918 */
    if (a == 198u && (b == 18u || b == 19u)) return 1; /* 198.18.0.0/15 benchmarking */
    if (a == 198u && b == 51u && c == 100u) return 1;  /* 198.51.100.0/24 TEST-NET-2 */
    if (a == 203u && b == 0u && c == 113u) return 1;   /* 203.0.113.0/24 TEST-NET-3 */
    if (a >= 224u) return 1;                           /* multicast + reserved + broadcast */
    return 0;
}

static int moss_is_disallowed_ipv6(const uint8_t s[16]) {
    /* NAT64 well-known prefix 64:ff9b::/96 (RFC 6052): allowed ONLY if embedded IPv4 is globally routable. */
    if (s[0] == 0x00u && s[1] == 0x64u && s[2] == 0xFFu && s[3] == 0x9Bu &&
        s[4] == 0u && s[5] == 0u && s[6] == 0u && s[7] == 0u &&
        s[8] == 0u && s[9] == 0u && s[10] == 0u && s[11] == 0u) {
        uint32_t v4 = ((uint32_t)s[12] << 24) | ((uint32_t)s[13] << 16) |
                      ((uint32_t)s[14] << 8) | (uint32_t)s[15];
        return moss_is_disallowed_ipv4_host_order(v4);
    }

    /* Fail closed: only IANA Global Unicast (2000::/3) is globally routable.
     * This automatically blocks ::, ::1, ::/96, ::ffff:0:0/96, ::ffff:0:0:0/96 (SIIT),
     * 64:ff9b:1::/48 (NAT64 local-use), 100::/64 (discard), fc00::/7 (ULA),
     * fe80::/10 (link-local), fec0::/10 (site-local), ff00::/8 (multicast), and reserved space. */
    if ((s[0] & 0xE0u) != 0x20u) return 1;

    /* Block special-purpose & transition prefixes inside 2000::/3: */
    if (s[0] == 0x20u && s[1] == 0x01u && s[2] == 0x00u && s[3] == 0x00u) return 1; /* 2001::/32 Teredo (RFC 4380) */
    if (s[0] == 0x20u && s[1] == 0x01u && s[2] == 0x00u && s[3] == 0x02u &&
        s[4] == 0x00u && s[5] == 0x00u) return 1;                                   /* 2001:2::/48 benchmarking (RFC 5180) */
    if (s[0] == 0x20u && s[1] == 0x01u && s[2] == 0x00u && (s[3] & 0xF0u) == 0x10u) return 1; /* 2001:10::/28 ORCHID */
    if (s[0] == 0x20u && s[1] == 0x01u && s[2] == 0x00u && (s[3] & 0xF0u) == 0x20u) return 1; /* 2001:20::/28 ORCHIDv2 */
    if (s[0] == 0x20u && s[1] == 0x01u && s[2] == 0x0Du && s[3] == 0xB8u) return 1; /* 2001:db8::/32 documentation */
    if (s[0] == 0x20u && s[1] == 0x02u) return 1;                                   /* 2002::/16 6to4 (RFC 7526 deprecated) */

    return 0;
}

int moss_cli_resolve_public_ip(const char *host, char *out_buf, int out_cap) {
    if (out_buf != NULL && out_cap > 0) out_buf[0] = '\0';
    if (host == NULL || host[0] == '\0' || out_buf == NULL || out_cap <= 1) return -1;

    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    struct addrinfo *res = NULL;
    if (getaddrinfo(host, NULL, &hints, &res) != 0 || res == NULL) {
        return -1;
    }

    char chosen_v4[INET_ADDRSTRLEN];
    char chosen_v6[INET6_ADDRSTRLEN + 4];
    chosen_v4[0] = '\0';
    chosen_v6[0] = '\0';
    int any_valid = 0;

    for (struct addrinfo *p = res; p != NULL; p = p->ai_next) {
        if (p->ai_family == AF_INET && p->ai_addrlen >= sizeof(struct sockaddr_in)) {
            const struct sockaddr_in *sin = (const struct sockaddr_in *)p->ai_addr;
            uint32_t ip = ntohl(sin->sin_addr.s_addr);
            if (moss_is_disallowed_ipv4_host_order(ip)) {
                freeaddrinfo(res);
                return -2;
            }
            if (chosen_v4[0] == '\0') {
                if (inet_ntop(AF_INET, &sin->sin_addr, chosen_v4, sizeof(chosen_v4)) != NULL) {
                    any_valid = 1;
                }
            } else {
                any_valid = 1;
            }
        } else if (p->ai_family == AF_INET6 && p->ai_addrlen >= sizeof(struct sockaddr_in6)) {
            const struct sockaddr_in6 *sin6 = (const struct sockaddr_in6 *)p->ai_addr;
            if (moss_is_disallowed_ipv6(sin6->sin6_addr.s6_addr)) {
                freeaddrinfo(res);
                return -2;
            }
            if (chosen_v6[0] == '\0') {
                char raw6[INET6_ADDRSTRLEN];
                if (inet_ntop(AF_INET6, &sin6->sin6_addr, raw6, sizeof(raw6)) != NULL) {
                    snprintf(chosen_v6, sizeof(chosen_v6), "[%s]", raw6);
                    any_valid = 1;
                }
            } else {
                any_valid = 1;
            }
        } else {
            freeaddrinfo(res);
            return -2;
        }
    }

    freeaddrinfo(res);
    if (!any_valid) return -1;
    const char *pick = (chosen_v4[0] != '\0') ? chosen_v4 : chosen_v6;
    int written = copy_path_out(pick, out_buf, out_cap);
    return (written > 0) ? written : -1;
}
