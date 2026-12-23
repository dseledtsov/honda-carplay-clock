#include "android_abi.h"
#include "media_rate_code.h"

/* Firmware 01.603.001, honda_3ya, AArch64.
 * Only process-private executable pages are written. No files are patched.
 */
enum {
    CALL_OFFSET = 0x292b8,
    STUB_OFFSET = 0x2cbd0,
    BUILD_ID_OFFSET = 0x298,
    RX_OFFSET = 0x15000,
    MAX_THREADS = 192,
    STOCK = 3,
    INCOMPATIBLE = 4,
    NOT_READY = 5,
    PTRACE_SEIZE = 0x4206,
    PTRACE_INTERRUPT = 0x4207,
    PTRACE_DETACH = 17,
    PTRACE_POKETEXT = 4,
    WALL = 0x40000000,
    NOHANG = 1,
    EVENT_STOP = 128,
    SIGTRAP = 5,
    ESRCH = 3,
};

static const uint32_t original_branch = 0x94000dd6U;
static const uint32_t patched_branch = 0x94000e46U;
static const unsigned char build_id[] = {
    0xdc,0x57,0x38,0x7c,0x49,0x54,0x0f,0xfe,
    0xc6,0x66,0xad,0xb8,0x29,0x77,0xc6,0xe6
};

typedef struct {
    int tid;
    int stopped;
    int signal;
} Thread;

static Thread threads[MAX_THREADS];
static int thread_count;
static volatile int cancelled;
static int memory_fd = -1;
static uint64_t call_address, stub_address;
static unsigned char stub[80];

static void stop_requested(int sig) {
    (void)sig;
    cancelled = 1;
}

static long millis(void) {
    Timespec now;
    clock_gettime(1, &now);
    return now.seconds * 1000 + now.nanos / 1000000;
}

static void delay_ms(int ms) {
    Timespec delay = {ms / 1000, (ms % 1000) * 1000000L};
    nanosleep(&delay, 0);
}

static long trace(int request, int tid, uint64_t address, uint64_t value) {
    return ptrace(request, tid, (void *)address, (void *)value);
}

static int read_memory(uint64_t address, void *data, size_t size) {
    return pread64(memory_fd, data, size, address) == (long)size;
}

static int write_word(int tid, uint64_t address, uint64_t value) {
    uint64_t actual = 0;
    return trace(PTRACE_POKETEXT, tid, address, value) == 0 &&
           read_memory(address, &actual, sizeof(actual)) && actual == value;
}

static int wait_stopped(Thread *thread) {
    long deadline = millis() + 180;
    do {
        int status = 0;
        int result = waitpid(thread->tid, &status, WALL | NOHANG);
        if (result == thread->tid) {
            if ((status & 255) != 127) {
                thread->tid = 0;
                return 0;
            }
            thread->stopped = 1;
            int signal = (status >> 8) & 255;
            thread->signal = ((status >> 16) == EVENT_STOP && signal == SIGTRAP)
                ? 0 : signal;
            return 1;
        }
        if (result < 0 && *__errno() != 4) return 0;
        delay_ms(2);
    } while (millis() < deadline);
    return 0;
}

static int interrupt_thread(Thread *thread) {
    if (thread->stopped) return 1;
    if (trace(PTRACE_INTERRUPT, thread->tid, 0, 0) < 0 && *__errno() == ESRCH) {
        thread->tid = 0;
        return 0;
    }
    return wait_stopped(thread);
}

static int hold_thread(int tid) {
    if (thread_count == MAX_THREADS) return 0;
    if (trace(PTRACE_SEIZE, tid, 0, 0) < 0) return *__errno() == ESRCH;
    Thread *thread = &threads[thread_count++];
    thread->tid = tid;
    return interrupt_thread(thread) || thread->tid == 0;
}

static int seen_thread(int tid) {
    for (int i = 0; i < thread_count; ++i) {
        if (threads[i].tid == tid) return 1;
    }
    return 0;
}

static int hold_process(int pid) {
    char path[80];
    snprintf(path, sizeof(path), "/proc/%d/task", pid);
    long deadline = millis() + 2000;
    for (;;) {
        int added = 0;
        Dir *directory = opendir(path);
        if (!directory) return 0;
        for (DirectoryEntry *entry; (entry = readdir(directory)) != 0;) {
            int tid = atoi(entry->name);
            if (tid > 0 && !seen_thread(tid)) {
                if (!hold_thread(tid)) {
                    closedir(directory);
                    return 0;
                }
                added = 1;
            }
            if (cancelled || millis() > deadline) {
                closedir(directory);
                return 0;
            }
        }
        closedir(directory);
        if (!added) return thread_count > 0;
    }
}

static int detach_process(void) {
    int ok = 1;
    for (int i = 0; i < thread_count; ++i) {
        Thread *thread = &threads[i];
        if (!thread->tid) continue;
        if (!interrupt_thread(thread)) {
            if (thread->tid) ok = 0;
            continue;
        }
        if (trace(PTRACE_DETACH, thread->tid, 0, thread->signal) < 0 &&
            *__errno() != ESRCH) {
            ok = 0;
        }
    }
    return ok;
}

static int find_target(int pid) {
    char path[80], line[512];
    snprintf(path, sizeof(path), "/proc/%d/cmdline", pid);
    File *file = fopen(path, "r");
    if (!file) return NOT_READY;
    int matches = fgets(line, sizeof(line), file) &&
                  strcmp(line, "com.hsae.carplay") == 0;
    fclose(file);
    if (!matches) return INCOMPATIBLE;

    snprintf(path, sizeof(path), "/proc/%d/maps", pid);
    file = fopen(path, "r");
    if (!file) return NOT_READY;
    uint64_t base = 0;
    while (fgets(line, sizeof(line), file)) {
        unsigned long start, end, offset;
        char permissions[5];
        if (!strstr(line, "/system/lib64/libcarplay.so") ||
            sscanf(line, "%lx-%lx %4s %lx", &start, &end, permissions, &offset) != 4 ||
            offset != RX_OFFSET || strcmp(permissions, "r-xp") != 0) continue;
        base = start - offset;
        if (base + STUB_OFFSET + sizeof(stub) > end) base = 0;
        break;
    }
    fclose(file);
    if (!base) return NOT_READY;

    snprintf(path, sizeof(path), "/proc/%d/mem", pid);
    memory_fd = open(path, 0);
    if (memory_fd < 0) return INCOMPATIBLE;
    unsigned char actual_id[sizeof(build_id)];
    if (!read_memory(base + BUILD_ID_OFFSET, actual_id, sizeof(actual_id)) ||
        memcmp(actual_id, build_id, sizeof(build_id)) != 0) return INCOMPATIBLE;

    call_address = base + CALL_OFFSET;
    stub_address = base + STUB_OFFSET;
    return 0;
}

static int status(void) {
    uint32_t code[3];
    unsigned char padding[sizeof(stub)], zero[sizeof(stub)] = {0};
    if (!read_memory(call_address - 4, code, sizeof(code)) ||
        code[0] != 0xb9405661U || code[2] != 0xf9400be0U ||
        !read_memory(stub_address, padding, sizeof(padding))) return INCOMPATIBLE;

    int matching_stub = memcmp(padding, stub, sizeof(stub)) == 0;
    if (code[1] == patched_branch && matching_stub) return 0;
    if (code[1] == original_branch &&
        (matching_stub || memcmp(padding, zero, sizeof(padding)) == 0)) return STOCK;
    return INCOMPATIBLE;
}

static int set_branch(int tid, uint32_t expected, uint32_t replacement) {
    uint64_t word;
    if (!read_memory(call_address, &word, sizeof(word)) ||
        (uint32_t)word != expected ||
        (uint32_t)(word >> 32) != 0xf9400be0U) return 0;
    return write_word(tid, call_address,
                      (word & 0xffffffff00000000ULL) | replacement);
}

static int change_code(int tid, int undo) {
    int state = status();
    if (undo) {
        /* Leave the dormant stub available for any thread already inside it.
         * The next process launch discards the entire private page. */
        return state == STOCK ||
               (state == 0 && set_branch(tid, patched_branch, original_branch));
    }
    if (state == 0) return 1;
    if (state != STOCK || cancelled) return 0;

    unsigned char padding[sizeof(stub)], zero[sizeof(stub)] = {0};
    if (!read_memory(stub_address, padding, sizeof(padding))) return 0;
    if (memcmp(padding, zero, sizeof(padding)) == 0) {
        size_t written = 0;
        for (; written < sizeof(stub); written += 8) {
            uint64_t word;
            memcpy(&word, stub + written, 8);
            if (cancelled || !write_word(tid, stub_address + written, word)) break;
        }
        if (written != sizeof(stub) ||
            !read_memory(stub_address, padding, sizeof(padding)) ||
            memcmp(padding, stub, sizeof(stub)) != 0) {
            /* The original call is still intact. Clear any partial stub. */
            for (size_t i = 0; i < sizeof(stub); i += 8)
                write_word(tid, stub_address + i, 0);
            return 0;
        }
    }
    if (cancelled) return 0;
    if (set_branch(tid, original_branch, patched_branch) && status() == 0)
        return 1;
    /* Restore the call if the write succeeded but read-back failed. */
    set_branch(tid, patched_branch, original_branch);
    return 0;
}

int main(int argc, char **argv, char **envp) {
    (void)envp;
    if (argc != 4) return 2;
    int pid = atoi(argv[1]), rate = atoi(argv[3]);
    int check = strcmp(argv[2], "check") == 0;
    int undo = strcmp(argv[2], "undo") == 0;
    if (pid < 2 || rate < 43439 || rate > 44761 ||
        (!check && !undo && strcmp(argv[2], "apply") != 0)) return 2;
    memcpy(stub, media_rate_code, sizeof(stub));
    uint32_t mov_rate = 0x52800001U | ((uint32_t)rate << 5);
    memcpy(stub + 0x44, &mov_rate, sizeof(mov_rate));

    signal(2, stop_requested);
    signal(15, stop_requested);
    signal(1, stop_requested);
    int target = find_target(pid);
    if (target) {
        if (memory_fd >= 0) close(memory_fd);
        return target;
    }
    int state = status();
    if (check || (undo && state == STOCK) || (!undo && state == 0)) {
        close(memory_fd);
        return check ? state : 0;
    }
    if (state == INCOMPATIBLE) {
        close(memory_fd);
        return state;
    }

    int ok = hold_process(pid), tid = 0;
    if (ok) {
        for (int i = 0; i < thread_count; ++i) {
            if (threads[i].tid && threads[i].stopped) {
                tid = threads[i].tid;
                break;
            }
        }
        ok = tid && change_code(tid, undo);
    }
    int detached = detach_process();
    close(memory_fd);
    printf("%s %s pid=%d rate=%d threads=%d\n",
           undo ? "UNDO" : "APPLY", ok && detached ? "OK" : "FAILED",
           pid, rate, thread_count);
    return ok && detached ? 0 : 1;
}
