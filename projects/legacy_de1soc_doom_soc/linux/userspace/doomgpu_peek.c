#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

int main(void)
{
    const off_t base = 0xff200000u;
    volatile uint32_t *regs;
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    unsigned int i;

    if (fd < 0) {
        fprintf(stderr, "open /dev/mem: %s\n", strerror(errno));
        return 1;
    }
    regs = mmap(NULL, 0x100000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, base);
    if (regs == MAP_FAILED) {
        fprintf(stderr, "mmap: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    for (i = 0; i < 0x100000 / 4; ++i) {
        uint32_t value = regs[i];
        if (value == 0x44475055u || (i % 0x400 == 0 && value != 0))
            printf("%06x %08x%s\n", i * 4, value,
                   value == 0x44475055u ? " DGPU" : "");
    }
    munmap((void *)regs, 0x100000);
    close(fd);
    return 0;
}
