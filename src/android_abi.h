#ifndef HONDA_CLOCK_ANDROID_ABI_H
#define HONDA_CLOCK_ANDROID_ABI_H

/* Stable LP64 Android libc interfaces used by the standalone ARM64 helpers.
 * The helpers link against the target's public libc/AAudio libraries.
 */
#include <stdint.h>
#include <stddef.h>

typedef struct File File;
typedef struct Dir Dir;
typedef struct {
    uint64_t ino;
    int64_t off;
    unsigned short reclen;
    unsigned char type;
    char name[256];
} DirectoryEntry;
typedef struct { void *base; size_t len; } Iov;
typedef struct { long seconds, nanos; } Timespec;

extern File *fopen(const char *, const char *);
extern char *fgets(char *, int, File *);
extern int fclose(File *);
extern int snprintf(char *, size_t, const char *, ...);
extern int sscanf(const char *, const char *, ...);
extern int printf(const char *, ...);
extern int fflush(void *);
extern void *memset(void *, int, size_t);
extern void *memcpy(void *, const void *, size_t);
extern int memcmp(const void *, const void *, size_t);
extern int strcmp(const char *, const char *);
extern char *strstr(const char *, const char *);
extern int atoi(const char *);
extern Dir *opendir(const char *);
extern DirectoryEntry *readdir(Dir *);
extern int closedir(Dir *);
extern long ptrace(int, ...);
extern int waitpid(int, int *, int);
extern int *__errno(void);
extern int open(const char *, int, ...);
extern long pread64(int, void *, size_t, int64_t);
extern int close(int);
extern int clock_gettime(int, Timespec *);
extern int nanosleep(const Timespec *, Timespec *);
extern void (*signal(int, void (*)(int)))(int);
extern void __libc_init(void *, void *, int (*)(int, char **, char **), const void *)
    __attribute__((noreturn));

#endif
