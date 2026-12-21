    .text
    .hidden kd_alsa_functions
    .set .Lslot, 0

    // Tail branches preserve the caller's arguments and return address.
    .macro trampoline name
    .globl \name
    .hidden \name
    .type \name, %function
\name:
#if defined(__x86_64__)
    jmp *kd_alsa_functions+.Lslot(%rip)
#elif defined(__aarch64__)
    adrp x16, kd_alsa_functions+.Lslot
    ldr x16, [x16, :lo12:kd_alsa_functions+.Lslot]
    br x16
#endif
    .size \name, .-\name
    .set .Lslot, .Lslot+8
    .endm

#define ALSA_SYMBOL(name) trampoline name
#include "alsa_symbols.h"

    // The loader's reference to the table pulls this archive member in
    // before later archives introduce references to snd_*.
    .bss
    .p2align 3
    .globl kd_alsa_functions
    .type kd_alsa_functions, %object
kd_alsa_functions:
    .zero .Lslot
    .size kd_alsa_functions, .-kd_alsa_functions

    .section .note.GNU-stack,"",%progbits
