#ifndef SAFE_ZIP_H
#define SAFE_ZIP_H
// The caller provides a new, private, empty directory.
int extract_payload(const char *archive_path, const char *directory, int info_only);
#endif
