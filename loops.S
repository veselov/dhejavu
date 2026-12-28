/* SPDX-License-Identifier: GPL-3.0-or-later */
/* The loops that expose the fault, in assembly so that no compiler can change them.
 *
 * One thread of a core runs them while the other thread runs the work in work.S.
 * The loop with the store is the machine code that failed on a faulty core. The other loops differ only in
 * the instruction under test. The versions for AX, BX and CX are the same instructions with the register
 * names swapped.
 */
        .section .rodata
letters: .ascii "etaoin shrdlu\n<>"
        .text

/* void NAME(uint64_t seed, uint8_t *scratch, uint8_t *out)
 * Writes 32768 records of 4 bytes to out: 1, tag, low byte and RESULT for a pseudo-random value. The result
 * is the high byte of the value, or only its top bit (0 or 1) for the kinds test and testl.
 * T = register under test (a, b, c or d); P, O, B = the other three: temporary, offset, base of out.
 * kind = the instruction under test: store, and, movzbl or test. The controls shift and testl get the same
 * results without using a high-byte register. */
.macro CHECK_LOOP name, T, P, O, B, kind
        .globl  \name
        .type   \name, @function
        .p2align 4
\name:
        push    %rbx
        push    %rbp
        push    %r12
        push    %r13
        push    %r14
        mov     %rsi, %r8                       /* scratch */
        mov     %rdx, %r9                       /* out, moved to its register below */
        mov     %r9, %r\B\()x
        xor     %e\O\()x, %e\O\()x
        movabs  $0xbf58476d1ce4e5b9, %r11
        movabs  $0x94d049bb133111eb, %r10
        movabs  $0x9e3779b97f4a7c15, %rbp
        movabs  $0xf1bbcdcbfa53e0a8, %r12       /* 8 * rbp: eight random numbers per record */
        lea     (%rdi,%r12), %r14
        .p2align 4
1:      lea     (%r\O\()x,%r\O\()x), %r9d
        .p2align 4
2:      add     %rbp, %rdi                      /* next random number (splitmix64) */
        mov     %rdi, %r\T\()x
        shr     $30, %r\T\()x
        xor     %rdi, %r\T\()x
        imul    %r11, %r\T\()x
        mov     %r\T\()x, %r\P\()x
        shr     $27, %r\P\()x
        xor     %r\T\()x, %r\P\()x
        imul    %r10, %r\P\()x
        mov     %r\P\()x, %rsi
        shr     $31, %rsi
        xor     %r\P\()x, %rsi
        mov     %r9d, %e\P\()x                  /* store one letter in scratch */
        add     $1, %r9d
        mov     %rsi, %r\T\()x
        and     $0x7fff, %e\P\()x
        and     $15, %e\T\()x
        movzbl  letters(%r\T\()x), %e\T\()x
        mov     %\T\()l, (%r8,%r\P\()x)
        cmp     %r14, %rdi
        jne     2b
        mov     %rsi, %r9
        shr     $40, %rsi
        shr     $20, %r9
        movzbl  %sil, %esi                      /* tag */
        movzwl  %r9w, %r9d                      /* value */
        mov     %r9, %r\T\()x
        mov     %sil, 1(%r\B\()x,%r\O\()x)
.ifc \kind,store
        mov     %\T\()h, 3(%r\B\()x,%r\O\()x)   /* <-- SUSPECT: may store the low byte instead */
.endif
.ifc \kind,and
        and     $0xff, %\T\()h                 /* <-- SUSPECT: must change nothing */
        mov     %e\T\()x, %esi
        shr     $8, %esi
        mov     %sil, 3(%r\B\()x,%r\O\()x)
.endif
.ifc \kind,movzbl
        movzbl  %\T\()h, %esi                  /* <-- SUSPECT */
        mov     %sil, 3(%r\B\()x,%r\O\()x)
.endif
.ifc \kind,test
        test    $0x80, %\T\()h                 /* <-- SUSPECT */
        setne   %sil
        mov     %sil, 3(%r\B\()x,%r\O\()x)
.endif
.ifc \kind,shift
        shr     $8, %e\T\()x                    /* control for store, and, movzbl */
        mov     %\T\()l, 3(%r\B\()x,%r\O\()x)
.endif
.ifc \kind,testl
        test    $0x8000, %e\T\()x               /* control for test: the same bit */
        setne   %sil
        mov     %sil, 3(%r\B\()x,%r\O\()x)
.endif
        mov     $1, %e\T\()x
        mov     %r9b, 2(%r\B\()x,%r\O\()x)
        mov     %\T\()l, (%r\B\()x,%r\O\()x)
        add     $4, %r\O\()x
        lea     (%rdi,%r12), %r14
        cmp     $0x20000, %r\O\()x
        jne     1b
        pop     %r14
        pop     %r13
        pop     %r12
        pop     %rbp
        pop     %rbx
        ret
        .size   \name, . - \name
.endm

        CHECK_LOOP store_ah, a, d, c, b, store
        CHECK_LOOP store_bh, b, a, c, d, store
        CHECK_LOOP store_ch, c, a, d, b, store
        CHECK_LOOP store_dh, d, a, c, b, store

        CHECK_LOOP and_ah, a, d, c, b, and
        CHECK_LOOP and_bh, b, a, c, d, and
        CHECK_LOOP and_ch, c, a, d, b, and
        CHECK_LOOP and_dh, d, a, c, b, and

        CHECK_LOOP movzbl_ah, a, d, c, b, movzbl
        CHECK_LOOP movzbl_bh, b, a, c, d, movzbl
        CHECK_LOOP movzbl_ch, c, a, d, b, movzbl
        CHECK_LOOP movzbl_dh, d, a, c, b, movzbl

        CHECK_LOOP test_ah, a, d, c, b, test
        CHECK_LOOP test_bh, b, a, c, d, test
        CHECK_LOOP test_ch, c, a, d, b, test
        CHECK_LOOP test_dh, d, a, c, b, test

        CHECK_LOOP shift_ah, a, d, c, b, shift
        CHECK_LOOP shift_bh, b, a, c, d, shift
        CHECK_LOOP shift_ch, c, a, d, b, shift
        CHECK_LOOP shift_dh, d, a, c, b, shift

        CHECK_LOOP testl_ah, a, d, c, b, testl
        CHECK_LOOP testl_bh, b, a, c, d, testl
        CHECK_LOOP testl_ch, c, a, d, b, testl
        CHECK_LOOP testl_dh, d, a, c, b, testl

        .section .note.GNU-stack, "", @progbits
