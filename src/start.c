#include "android_abi.h"

extern int main(int, char **, char **);

void honda_start(void *raw_args) {
    static const unsigned long structors[8] = {0};
    __libc_init(raw_args, 0, main, structors);
}
