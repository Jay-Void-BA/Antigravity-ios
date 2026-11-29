// SPDX-License-Identifier: GPL-3.0-only
#ifndef ANTIGRAVITY_NATIVE_H
#define ANTIGRAVITY_NATIVE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <zlib.h>

typedef struct {
    size_t start;
    size_t end;
    uint32_t count;
} AGYZipDirectory;

typedef struct {
    size_t name_start;
    size_t name_len;
    size_t data_start;
    size_t compressed_size;
    size_t uncompressed_size;
    size_t next;
    uint32_t method;
    uint32_t crc;
} AGYZipEntry;

// The caller supplies readable bytes for the duration of the call. Results use
// offsets into the same archive. On failure the output is left untouched.
int32_t agy_zip_directory(const uint8_t *bytes, size_t length, AGYZipDirectory *out);
int32_t agy_zip_entry(const uint8_t *bytes, size_t length, size_t cursor,
                      size_t directory_start, size_t directory_end, AGYZipEntry *out);

// Returns the number of consecutive printable ASCII bytes at the beginning.
size_t agy_printable_ascii_prefix(const uint8_t *bytes, size_t length);
bool agy_valid_utf8(const uint8_t *bytes, size_t length);

#endif
