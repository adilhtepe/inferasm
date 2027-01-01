# The system calls that take whole pages.  AArch64.
#
# A page has 4096 bytes on x86-64, and the addresses that src/ computes for madvise and mincore are
# multiples of that.  An AArch64 kernel may have pages of 16 or 64 KB and refuses an address that is not
# the beginning of one of its own.  The files made from src/ call these two (SYS_MADVISE and
# SYS_MINCORE of defs.inc), which fit the range to the pages there are; with pages of 4096 bytes it
# stays as it was.
.include "defs.inc"

.equ MADV_WILLNEED, 3

.data
.balign 8
.globl page_size
page_size:  .quad 4096              // env_start (zenv.s) writes that of the system here

.text
.balign 4
.globl page_madvise, page_mincore

# madvise(rdi, rsi, rdx) -> rax.  What is read ahead (MADV_WILLNEED) grows to whole pages; any
# other advice holds for the pages that lie in the range as a whole: what gives memory back must not
# reach beyond it.
# Clobbers rcx, r11, x8, t6; the flags stay.
page_madvise:
    LA x8, page_size
    ldr x8, [x8]
    sub x8, x8, #1
    mov t6, rdi
    mov r11, rsi
    add rsi, rdi, rsi               // the end
    sub rcx, rdx, #MADV_WILLNEED
    cbz rcx, 1f
    add rdi, rdi, x8
    bic rsi, rsi, x8
1:  bic rdi, rdi, x8
    sub rsi, rsi, rdi
    mov rax, #0
    cbz rsi, 2f
    tbnz rsi, #63, 2f               // no whole page
    mov x8, #SYS_madvise
    svc #0
    mov rax, x0
2:  mov rdi, t6
    mov rsi, r11
    ret

# mincore(rdi, rsi, rdx) -> rax.  The range begins with the page of rdi.  Clobbers the same.
page_mincore:
    LA x8, page_size
    ldr x8, [x8]
    sub x8, x8, #1
    mov t6, rdi
    mov r11, rsi
    add rsi, rdi, rsi
    bic rdi, rdi, x8
    sub rsi, rsi, rdi
    mov x8, #SYS_mincore
    svc #0
    mov rax, x0
    mov rdi, t6
    mov rsi, r11
    ret
