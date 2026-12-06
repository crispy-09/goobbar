#include "goobshm.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

int goob_shm_create(size_t bytes) {
    for (int tries = 0; tries < 8; tries++) {
        char name[32];   // PSHMNAMLEN is 31
        snprintf(name, sizeof name, "/goobbar.%d.%08x", (int)getpid() % 100000, arc4random());
        int fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
        if (fd < 0) { if (errno == EEXIST) continue; return -1; }
        shm_unlink(name);
        if (ftruncate(fd, (off_t)bytes) != 0) { int e = errno; close(fd); errno = e; return -1; }
        return fd;
    }
    errno = EEXIST;
    return -1;
}
