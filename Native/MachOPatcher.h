#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Writes an iOS-tagged thin arm64 copy of `in` to `out`. flatList (may be NULL) is a file of
   symbol names to switch to flat-namespace lookup. Returns 0 on success. */
int mp_patch(const char *in, const char *out, const char *flatList, char *err, size_t errLen);
#ifdef __cplusplus
}
#endif
