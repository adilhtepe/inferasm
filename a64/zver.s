# AArch64.  Written by tools/a64/port.py from src/zver.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# Which build the program is: `inferasm version`, the last line of `inferasm env`, and the line the
# server writes after the one that says where it listens.
#
# The identity is the beginning (16 hex digits) of a SHA-256 over the contents of the files
# of src/, in the order in which they are linked, and over the options of the link; the
# Makefile writes it into build/build-id.inc, and `make build-id` prints it for a checkout
# without building anything.  No time, no path and no commit is in it: the same sources
# give the same program.  The two macOS builds have the identity of the Linux build of the
# same sources, and say behind it which they are.
#
# deploy/install looks for the text "inferasm build " and the 16 digits behind it in the bytes
# of a program, without starting it: they must stand in the program once and together.
#
# Linked behind the kernels (docs/agent-engineering.md, Code placement).  zenv.s, which
# is linked before them, and http.s reach the file through instructions of the same length.
.include "defs.inc"

.text
v_version:
    .asciz "version"
v_env:
    .asciz "build:     "
    MSG_IN
v_serve:
    .asciz "inferasm: build "
v_build:
    .ascii "inferasm build "
v_id:
.include "build/a64/build-id.inc"   // .ascii "<16 digits>"
    .asciz "\n"
    MSG_OUT 2

.globl ver_word, ver_env, ver_serve

# From env_start (zenv.s), in the place of its call of env_eq: rsi = the first word of the
# command line, rdi = "env".  For the word "version" prints the build and ends the program;
# else goes on as env_eq: -> the zero flag, clobbers rax, rdx.
.balign 4
ver_word:
    PUSH x30
    PUSH rdi
    LA rdi, v_version
    bl env_eq
    POP rdi
    b.eq 199f
    POP x30
    b env_eq
199:
    LA rsi, v_build
    b 1f

# The end of env_report (zenv.s), in the place of its jump to exit_ok.  Does not return.
ver_env:
    LA rsi, v_env
    bl out_cstr
    LA rsi, v_id
1:  bl out_cstr
    POP x30
    b exit_ok

# From serve (http.s), in the place of its call of out_flush: the line about the port is
# in the buffer; both go out together.  Clobbers what out_cstr and out_flush clobber.
ver_serve:
    PUSH x30
    LA rsi, v_serve
    bl out_cstr
    LA rsi, v_id
    bl out_cstr
    POP x30
    b out_flush
