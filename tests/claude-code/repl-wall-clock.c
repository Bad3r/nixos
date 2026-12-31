#ifndef WALL_CLOCK
#define WALL_CLOCK 30000
#endif
#ifndef MAX_TIMEOUT
#define MAX_TIMEOUT 600000
#endif
#ifndef COPIES
#define COPIES 1
#endif
#ifndef NEIGHBOURS
#define NEIGHBOURS 0
#endif
#ifndef STATUS
#define STATUS 0
#endif
#define TEXT_(x) #x
#define TEXT(x) TEXT_(x)

__asm__(".section .rodata\n"
        ".balign 8\n"
        "maxTimeout: .quad 0xfffe000000000000 + " TEXT(MAX_TIMEOUT) "\n"
        "next: .quad 0\n"
        ".text\n"
        ".rept " TEXT(NEIGHBOURS) "\n"
        "mov next(%rip), %rax\n"
        "mov %rax, -0x2c4338(%r13)\n"
        "movq $5, -0x285fd0(%r13)\n"
        ".endr\n"
        ".rept " TEXT(COPIES) "\n"
        "mov maxTimeout(%rip), %rax\n"
        "mov %rax, -0x2c4328(%r13)\n"
        "movq $" TEXT(WALL_CLOCK) ", -0x285fc0(%r13)\n"
        "mov next(%rip), %rax\n"
        "mov %rax, -0x2c4358(%r13)\n"
        ".endr\n");

int main(void) { return STATUS; }
