#ifndef MOSS_UPDATER_H
#define MOSS_UPDATER_H

#ifdef __cplusplus
extern "C" {
#endif

/* Updater status constants returned by moss_updater_poll_status(). */
#define MOSS_UPDATER_IDLE        0
#define MOSS_UPDATER_CHECKING    1
#define MOSS_UPDATER_AVAILABLE   2
#define MOSS_UPDATER_UP_TO_DATE  3
#define MOSS_UPDATER_ERROR       4
#define MOSS_UPDATER_UNAVAILABLE 5

/*
 * Initializes the macOS Sparkle 2 updater dynamically via dlopen().
 * Only activates when running inside a .app bundle containing
 * Contents/Frameworks/Sparkle.framework/Sparkle, with NSApp present and either
 * Info.plist SUFeedURL or a non-empty `feed_url_override`.
 *
 * `channel`: "stable" (default/fallback), "beta", or "nightly".
 * `auto_check`: non-zero to enable automatic update checks.
 * `feed_url_override`: optional feed URL overriding Info.plist SUFeedURL.
 *
 * Returns 1 if Sparkle initialized successfully, 0 if gracefully disabled.
 */
int moss_updater_init(const char *channel, int auto_check, const char *feed_url_override);

/* Returns 1 if the Sparkle updater initialized and is active, else 0. */
int moss_updater_is_available(void);

/*
 * User-initiated check for updates (`-[SPUStandardUpdaterController checkForUpdates:]`).
 * Opens the standard Sparkle progress/release-notes dialog. Safe no-op if unavailable.
 */
void moss_updater_check_now(void);

/*
 * Quiet background update check (`-[SPUUpdater checkForUpdatesInBackground]`).
 * Updates the status snapshot on delegate callbacks. Safe no-op if unavailable.
 */
void moss_updater_check_background(void);

/*
 * Opens the standard Sparkle update UI (e.g. after a background update was found)
 * so the user can review release notes before installing. Safe no-op if unavailable.
 */
void moss_updater_open_update_ui(void);

/*
 * Dynamically switches the Sparkle update channel without restart.
 * Valid values: "stable", "beta", "nightly". Unknown/NULL/empty falls back to "stable".
 */
void moss_updater_set_channel(const char *channel);

/* Updates `updater.automaticallyChecksForUpdates`. Safe no-op if unavailable. */
void moss_updater_set_auto_check(int enabled);

/*
 * Overrides the feed URL dynamically at runtime.
 * Passing NULL or "" clears the override and falls back to Info.plist SUFeedURL.
 */
void moss_updater_set_feed_url(const char *feed_url_override);

/* Returns the current MOSS_UPDATER_* status constant. Thread-safe. */
int moss_updater_poll_status(void);

/*
 * Copies the available update display version (e.g. "0.2.0" or "0.2.0-beta.1")
 * into `out_buf` (NUL-terminated). Returns byte length written (excluding NUL).
 * Thread-safe.
 */
int moss_updater_available_version(char *out_buf, int out_cap);

/*
 * Copies the available update build string (e.g. "2") into `out_buf`
 * (NUL-terminated). Returns byte length written (excluding NUL). Thread-safe.
 */
int moss_updater_available_build(char *out_buf, int out_cap);

/*
 * Copies the last updater error message into `out_buf` (NUL-terminated).
 * Returns byte length written (excluding NUL). Thread-safe.
 */
int moss_updater_last_error(char *out_buf, int out_cap);

/*
 * Returns the Unix epoch seconds of the last completed update check, or 0 if
 * never checked. Thread-safe.
 */
long long moss_updater_last_checked_unix(void);

/*
 * Clears MOSS_UPDATER_AVAILABLE back to MOSS_UPDATER_IDLE when the user
 * dismisses the update-available indicator. Thread-safe.
 */
void moss_updater_dismiss_available(void);

#ifdef __cplusplus
}
#endif

#endif /* MOSS_UPDATER_H */
