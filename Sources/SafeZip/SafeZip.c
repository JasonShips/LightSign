#include "SafeZip.h"
#include <sys/stat.h>
#include <stdint.h>
#include <unistd.h>
#include <string.h>
#include <fcntl.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>

// macOS ships the libarchive ABI and SDK linker stub without archive.h.
struct archive;
struct archive_entry;
extern struct archive *archive_read_new(void);
extern int archive_read_support_format_zip(struct archive *);
extern int archive_read_open_filename(struct archive *, const char *, size_t);
extern int archive_read_next_header(struct archive *, struct archive_entry **);
extern int archive_read_free(struct archive *);
extern ssize_t archive_read_data(struct archive *, void *, size_t);
extern const char *archive_entry_pathname(struct archive_entry *);
extern const char *archive_entry_symlink(struct archive_entry *);
extern const char *archive_entry_hardlink(struct archive_entry *);
extern mode_t archive_entry_filetype(struct archive_entry *);
extern mode_t archive_entry_perm(struct archive_entry *);

int extract_payload(const char *archive_path, const char *directory, int info_only) {
    struct archive *reader = archive_read_new();
    if (!reader) return 1;
    int status = 1, fd = -1, count = 0;
    int64_t remaining = info_only ? (2LL << 20) : (8LL << 30);
    if (archive_read_support_format_zip(reader) != 0 ||
        archive_read_open_filename(reader, archive_path, 65536) != 0) goto done;
    for (;;) {
        struct archive_entry *entry;
        int result = archive_read_next_header(reader, &entry);
        if (result == 1) { status = 0; break; } // ARCHIVE_EOF
        if (result != 0) goto done;
        if (++count > 120000) { status = 3; goto done; }
        const char *name = archive_entry_pathname(entry);
        if (!name) goto done;
        if (strncmp(name, "Payload/", 8)) continue;
        if (info_only) {
            const char *slash = strchr(name + 8, '/');
            if (!slash || slash - name < 13 || strncmp(slash - 4, ".app", 4)) continue;
            if (strcmp(slash, "/Info.plist")) {
                // Preview only immediate child bundle metadata. Full extraction
                // still performs its own path, link and size checks at sign time.
                const char *container = slash + 1;
                if (strncmp(container, "PlugIns/", 8) && strncmp(container, "Extensions/", 11) &&
                    strncmp(container, "Watch/", 6) && strncmp(container, "AppClips/", 9)) continue;
                const char *child = strchr(container, '/') + 1;
                const char *tail = strchr(child, '/');
                if (!tail || strcmp(tail, "/Info.plist")) continue;
            }
        }
        mode_t type = archive_entry_filetype(entry);
        status = 2;
        if ((type != S_IFDIR && type != S_IFREG) || archive_entry_symlink(entry) ||
            archive_entry_hardlink(entry) || strstr(name, "//") || strchr(name, '\\') ||
            strstr(name, "/../") || strstr(name, "/./") ||
            !strcmp(strrchr(name, '/'), "/..") || !strcmp(strrchr(name, '/'), "/.")) goto done;
        char path[PATH_MAX];
        if (snprintf(path, sizeof(path), "%s/%s", directory, name) >= sizeof(path)) goto done;
        status = 4;
        for (char *p = path + strlen(directory) + 1; *p; p++) {
            if (*p != '/') continue;
            *p = 0;
            if (mkdir(path, 0755) && errno != EEXIST) goto done;
            *p = '/';
        }
        if (type == S_IFDIR) {
            if (mkdir(path, 0755) && errno != EEXIST) goto done;
            continue;
        }
        fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
                  (archive_entry_perm(entry) & 0111) ? 0755 : 0644);
        if (fd < 0) goto done;
        char buffer[65536];
        for (;;) {
            ssize_t n = archive_read_data(reader, buffer, sizeof(buffer));
            if (n < 0) { status = 1; goto done; }
            if (!n) break;
            if ((remaining -= n) < 0) { status = 3; goto done; }
            for (ssize_t i = 0; i < n;) {
                ssize_t wrote = write(fd, buffer + i, n - i);
                if (wrote <= 0) goto done;
                i += wrote;
            }
        }
        int err = close(fd);
        fd = -1;
        if (err) goto done;
        status = 1;
    }
done:
    if (fd >= 0) close(fd);
    archive_read_free(reader);
    return status;
}
