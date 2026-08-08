#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/stat.h>
#include <sys/times.h>

extern char __heap_start__;
extern char __heap_end__;

static char *heap_cursor = &__heap_start__;

void *_sbrk(ptrdiff_t increment)
{
    char *previous = heap_cursor;

    if (increment < 0 || heap_cursor + increment > &__heap_end__)
    {
        errno = ENOMEM;
        return (void *)-1;
    }
    heap_cursor += increment;
    return previous;
}

int _close(int fd) { (void)fd; errno = EBADF; return -1; }
int _fstat(int fd, struct stat *st)
{
    (void)fd;
    st->st_mode = S_IFCHR;
    return 0;
}
int _isatty(int fd) { (void)fd; return 1; }
int _lseek(int fd, int offset, int whence)
{
    (void)fd; (void)offset; (void)whence; errno = ESPIPE; return -1;
}
int _open(const char *path, int flags, ...)
{
    (void)path; (void)flags; errno = ENOENT; return -1;
}
int _read(int fd, void *buffer, size_t length)
{
    (void)fd; (void)buffer; (void)length; errno = EBADF; return -1;
}
int _write(int fd, const void *buffer, size_t length)
{
    (void)fd; (void)buffer; return (int)length;
}
int _getpid(void) { return 1; }
int _kill(int pid, int sig)
{
    (void)pid; (void)sig; errno = EINVAL; return -1;
}
int _unlink(const char *path) { (void)path; errno = EROFS; return -1; }
int _link(const char *oldpath, const char *newpath)
{
    (void)oldpath; (void)newpath; errno = EROFS; return -1;
}
int _stat(const char *path, struct stat *st)
{
    (void)path; (void)st; errno = ENOENT; return -1;
}
int mkdir(const char *path, mode_t mode)
{
    (void)path; (void)mode; errno = EROFS; return -1;
}
clock_t _times(struct tms *buf) { (void)buf; return (clock_t)-1; }

/* Keep the startup hooks visible when the whole image is linked with LTO. */
void __attribute__((used, externally_visible)) _init(void) {}
void __attribute__((used, externally_visible)) _fini(void) {}

void _exit(int status)
{
    volatile uint32_t *mailbox = (volatile uint32_t *)0xffd08094u;

    mailbox[0] = 0x444f4f45u; /* DOOE */
    mailbox[2] = (uint32_t)status;
    for (;;)
    {
        __asm__ volatile("wfi");
    }
}
