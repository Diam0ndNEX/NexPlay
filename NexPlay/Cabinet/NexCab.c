#include "NexCab.h"
#include "mspack.h"
#include "mspack_system.h"
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static uint32_t le32(const unsigned char *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static uint32_t le16(const unsigned char *p) { return p[0] | p[1] << 8; }

long long nexcab_find(const char *path) {
    static const long long limit = 16 << 20;   // RPG Maker's stub is under 200 KB
    enum { CHUNK = 1 << 16 };
    unsigned char buffer[CHUNK + 36];
    FILE *file = fopen(path, "rb");
    if (!file) return -1;
    long long size = -1, found = -1;
    if (fseeko(file, 0, SEEK_END) == 0) size = ftello(file);
    for (long long start = 0; found == -1 && start < limit && start < size; start += CHUNK) {
        if (fseeko(file, start, SEEK_SET) != 0) break;
        size_t count = fread(buffer, 1, sizeof buffer, file);
        for (size_t i = 0; i + 36 <= count && i < CHUNK; i++) {
            const unsigned char *p = buffer + i;
            if (p[0] != 'M' || memcmp(p, "MSCF", 4) != 0) continue;
            // The words MSCF also stand in the stub itself: the header has to make sense, too.
            long long whole = le32(p + 8), files = le32(p + 16);
            if (whole < 36 || whole * 2 < size) continue;
            if (files < 36 || files >= whole || p[25] != 1 || le16(p + 26) == 0 || le16(p + 28) == 0) continue;
            if (start + (long long)i + whole > size) {
                // Cut short: only believed when the reserved fields are right as well.
                if (p[24] == 3 && !le32(p + 4) && !le32(p + 12) && !le32(p + 20)) { found = -2; break; }
                continue;
            }
            found = start + (long long)i;
            break;
        }
    }
    fclose(file);
    return found;
}

// libmspack's own file access, with a look at every write.
struct watched { struct mspack_system system; void *context; nexcab_wrote_fn wrote; int stopped, full; };
// One import runs at a time, each on its own thread.
static _Thread_local struct watched *current;

static int watched_write(struct mspack_file *file, void *buffer, int bytes) {
    if (current->wrote && current->wrote(current->context, bytes)) { current->stopped = 1; return -1; }
    errno = 0;
    int done = mspack_default_system->write(file, buffer, bytes);
    if (done != bytes && errno == ENOSPC) current->full = 1;
    return done;
}

static const char *reason(int code) {
    switch (code) {
    case MSPACK_ERR_OPEN: return "a file could not be opened";
    case MSPACK_ERR_READ: case MSPACK_ERR_SEEK: return "the file ends too early (incomplete download?)";
    case MSPACK_ERR_WRITE: return "a file could not be written";
    case MSPACK_ERR_NOMEMORY: return "not enough memory";
    case MSPACK_ERR_CHECKSUM: return "damaged data (checksum); download it again";
    case MSPACK_ERR_DECRUNCH: return "damaged data; download it again";
    default: return "not a readable cabinet";
    }
}

int nexcab_extract(const char *path, void *context, nexcab_name_fn name, nexcab_wrote_fn wrote, char *problem, int problemSize) {
    struct watched watch = { *mspack_default_system, context, wrote, 0, 0 };
    watch.system.write = watched_write;
    struct watched *before = current;
    current = &watch;
    int result = 1;
    struct mscab_decompressor *cab = mspack_create_cab_decompressor(&watch.system);
    if (cab) {
        struct mscabd_cabinet *all = cab->search(cab, path);
        for (struct mscabd_cabinet *one = all; one && result < 2; one = one->next) {
            for (struct mscabd_file *file = one->files; file && result < 2; file = file->next) {
                char target[4096];
                result = 0;
                int answer = name(context, file->filename, (file->attribs & MSCAB_ATTRIB_UTF_NAME) != 0, file->length, target, sizeof target);
                if (answer < 0) { result = 3; break; }
                if (answer > 0) continue;
                int code = cab->extract(cab, file, target);
                if (code == MSPACK_ERR_OK) continue;
                result = watch.stopped ? 3 : watch.full ? 4 : 2;
                snprintf(problem, (size_t)problemSize, "%s", reason(code));
            }
        }
        if (all) cab->close(cab, all);
        mspack_destroy_cab_decompressor(cab);
    }
    current = before;
    return result;
}
