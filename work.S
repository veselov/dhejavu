/* SPDX-License-Identifier: GPL-3.0-or-later */
/* What the core's other thread does while the loops in loops.S run. Its results are not checked.
 * These are the instructions that ran in the experiment where this store loop failed most often,
 * frozen in assembly so that no compiler can change them.
 *
 * void NAME(uint64_t seed, struct buffers *w)       struct buffers is in dhejavu.c */
	.text

/* Fill w->a (64 KB) with random numbers, then copy it to w->b + 7 and back, 16 times each way, with
 * 32-byte AVX loads and stores. This is the main trigger. */
	.globl	work_copy
	.type	work_copy, @function
	.p2align 4
work_copy:
	movabsq	$-1209445295817842688, %r8
	movq	%rdi, %rcx
	movq	%rsi, %rdi
	movabsq	$-7046029254386353131, %r11
	movabsq	$-4658895280553007687, %r10
	addq	%rcx, %r8
	movabsq	$-7723592293110705685, %r9
	.p2align 6
	.p2align 4
	.p2align 3
.L1:
	addq	%r11, %rcx
	addq	$8, %rsi
	movq	%rcx, %rdx
	shrq	$30, %rdx
	xorq	%rcx, %rdx
	imulq	%r10, %rdx
	movq	%rdx, %rax
	shrq	$27, %rax
	xorq	%rdx, %rax
	imulq	%r9, %rax
	movq	%rax, %rdx
	shrq	$31, %rdx
	xorq	%rdx, %rax
	movq	%rax, -8(%rsi)
	cmpq	%rcx, %r8
	jne	.L1
	xorl	%esi, %esi
	leaq	65600(%rdi), %r8
.L2:
	movl	%esi, %eax
	movq	%r8, %r9
	movq	%rdi, %rcx
	andl	$1, %eax
	cmovne	%rdi, %r9
	cmovne	%r8, %rcx
	cmpb	$1, %al
	sbbq	%rdx, %rdx
	andl	$7, %edx
	testl	%eax, %eax
	movl	$0, %eax
	leaq	(%r9,%rdx), %rdx
	je	.L3
	.p2align 5
	.p2align 4
	.p2align 3
.L4:
	vmovdqu	7(%rcx,%rax), %ymm0
	vmovdqu	%ymm0, (%rdx,%rax)
	addq	$32, %rax
	cmpq	$65536, %rax
	jne	.L4
.L5:
	addl	$1, %esi
	cmpl	$32, %esi
	jne	.L2
	vzeroupper
	ret
	.p2align 5
	.p2align 4,,10
	.p2align 3
.L3:
	vmovdqa	(%rcx,%rax), %ymm0
	vmovdqu	%ymm0, (%rdx,%rax)
	addq	$32, %rax
	cmpq	$65536, %rax
	jne	.L3
	jmp	.L5
	.size	work_copy, . - work_copy

/* Fill w->tab (4096 words) with random numbers, then read every word twice, 16 times over. */
	.globl	work_read
	.type	work_read, @function
	.p2align 4
work_read:
	movq	%rsi, %r11
	movq	%rdi, %rsi
	movabsq	$8618649388945854464, %rcx
	addq	%rsi, %rcx
	movabsq	$-7046029254386353131, %r9
	movabsq	$-4658895280553007687, %r10
	movabsq	$-7723592293110705685, %r8
	leaq	262336(%r11), %rdi
	.p2align 6
.L6:
	addq	%r9, %rsi
	addq	$4, %rdi
	movq	%rsi, %rdx
	shrq	$30, %rdx
	xorq	%rsi, %rdx
	imulq	%r10, %rdx
	movq	%rdx, %rax
	shrq	$27, %rax
	xorq	%rdx, %rax
	imulq	%r8, %rax
	movq	%rax, %rdx
	shrq	$31, %rdx
	xorq	%rdx, %rax
	movl	%eax, -4(%rdi)
	cmpq	%rsi, %rcx
	jne	.L6
	movq	%r11, %rdi
	movl	$16, %esi
	leaq	278720(%rdi), %rdx
.L7:
	leaq	262336(%rdi), %rax
	.p2align 4
	.p2align 4
	.p2align 3
.L8:
	movl	(%rax), %ecx
	movl	(%rax), %ecx
	addq	$4, %rax
	cmpq	%rax, %rdx
	jne	.L8
	subl	$1, %esi
	jne	.L7
	ret
	.size	work_read, . - work_read
	.section .note.GNU-stack, "", @progbits
