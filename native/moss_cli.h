#ifndef MOSS_CLI_H
#define MOSS_CLI_H

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Resolves the canonical absolute path of the running executable (`_NSGetExecutablePath`
 * followed by `realpath`). Writes a NUL-terminated UTF-8 path into `out_buf`
 * (capacity `out_cap`). Returns byte length written (excluding NUL) on success,
 * or 0 on failure.
 */
int moss_cli_executable_path(char *out_buf, int out_cap);

/*
 * Inspects `link_path` using `lstat`.
 * Return codes:
 *   0 = does not exist
 *   1 = symlink (canonicalized target written to `out_buf` when non-NULL and fits)
 *   2 = exists and is not a symlink (regular file, directory, etc.)
 *  -1 = invalid args or stat/readlink error
 */
int moss_cli_inspect_path(const char *link_path, char *out_buf, int out_cap);

/*
 * Atomically creates or replaces a symlink at `link_path` pointing to `target_path`.
 * Refuses to overwrite a non-symlink entry.
 * Return codes:
 *   0 = success
 *   1 = invalid/empty argument
 *   2 = `link_path` exists and is not a symlink
 *   3 = failed to stat or create temporary symlink
 *   4 = failed to rename temporary symlink into place
 */
int moss_cli_install_symlink(const char *target_path, const char *link_path);

#ifdef __cplusplus
}
#endif

#endif /* MOSS_CLI_H */
