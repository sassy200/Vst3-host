#include "../Native/MachOPatcher.h"
#include <cstdio>
int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "usage: macho_patch in out [flatlist]\n"); return 2; }
    char err[256] = {0};
    int r = mp_patch(argv[1], argv[2], argc > 3 ? argv[3] : nullptr, err, sizeof err);
    if (r) fprintf(stderr, "error: %s\n", err);
    return r;
}
