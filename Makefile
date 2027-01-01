# inferasm: an inference engine in x86-64 assembly (GNU as, Intel syntax, no libc).  Until D107
# the program, its builds and the targets here were named q4asm.
SRC := $(wildcard src/*.s)
OBJ := $(SRC:src/%.s=build/%.o)
INC := $(wildcard src/*.inc)
# The entry point is env_start (src/zenv.s): it finds the machine, then goes to _start.
# The z*.s files sort last and so are linked last: no code of the files before them moves.
# The order of the others is the one $(wildcard) gives, which follows the locale of the
# shell that builds: math2.o before math.o and zk_avx2.o before zk_avx.o under en_US.UTF-8,
# after them under C.  The two orders give programs that differ in where the code of
# those four files lies and, by 16 bytes, where 110 constants lie; no other code moves.
LDFLAGS := -static -e env_start
# Tokens of a prompt that go through the model at a time: 128, or 256 for a machine on which
# the memory and not the arithmetic bounds the reading of a prompt (docs/decisions.md, D192).
# On the command line or in local.mk; the checks take it from the environment.
BATCH ?= 128
BATCH_DEF = $(if $(filter-out 128,$(BATCH)),$(if $(filter 256,$(BATCH)), --defsym BATCH_256=1,$(error BATCH is 128 or 256, not $(BATCH))))
export BATCH
# Which build it is (src/zver.s): the beginning of a SHA-256 over the contents and names of
# the sources in the order in which they are linked, over LDFLAGS and over a BATCH that is not 128.  Nothing of git, of
# the time or of the path is in it, so a copy of the tree without .git gives the same.
# `make build-id` prints it for the tree as it is, under the locale of the shell (see
# above), and builds nothing.
BUILD_ID = { sha256sum $(SRC) $(sort $(INC)); echo "$(LDFLAGS)$(BATCH_DEF)"; } | sha256sum | cut -c1-16
# src/main.s lies in the middle of the link: its code and its constants are padded so
# that each grew by a whole page, and what lies behind it keeps its place within a page (D89).  A change
# of their size stops the build here; the two .skip of src/main.s are what to change.
# A file added before it in the link, or code added to another file, this does not see:
# check-place (T-PLACE) sees a code symbol that moved and a file whose code grew, and in
# the files with the kernels an instruction that moved (tests/place_check.py says what it
# does not see).
MAIN_SIZES := 9321 5195
inferasm: $(OBJ)
	@set -- $$(size -A build/main.o | awk '$$1 == ".text" || $$1 == ".rodata" {print $$2}'); \
	 test "$$1 $$2" = "$(MAIN_SIZES)" || { echo "inferasm: code and constants of src/main.s are $$1 and $$2 bytes, not $(MAIN_SIZES): change its two .skip so that each grows by whole pages, then MAIN_SIZES (docs/agent-engineering.md, Code placement)"; exit 1; }
	@$(ID_SAME)
	ld $(LDFLAGS) -o $@ $(OBJ)
build/%.o: src/%.s $(INC) build/build-id.inc
	@mkdir -p build
	as --64 -I src$(BATCH_DEF) -o $@ $<
# Looked at in every run of make and written only when it says something else.  Every object
# depends on it, not that of src/zver.s alone: make goes by times, and a source replaced by
# an older copy (tar, cp -p) would leave its old code in a program that names the new ones.
ID_OK = test "$$(echo $$id | wc -c)" -eq 17 || { echo "no build identity: is sha256sum there?" >&2; exit 1; }
# Before every link: are the sources still those of the identity?  One that changed while make
# ran would else be in a program that names the ones before.  The identity goes then, so that
# the next make assembles all of them.
ID_SAME = id=$$($(BUILD_ID)); grep -qs "\"$$id\"" build/build-id.inc || { rm -f build/build-id.inc; echo "$@: a source changed while make ran: run make again" >&2; exit 1; }
build/build-id.inc: FORCE
	@mkdir -p build
	@id=$$($(BUILD_ID)); $(ID_OK); line="    .ascii \"$$id\""; \
	 test "$$line" = "$$(cat $@ 2>/dev/null)" || { echo "$$line" > $@.$$$$ && mv $@.$$$$ $@; }
.PHONY: build-id FORCE
build-id:
	@id=$$($(BUILD_ID)); $(ID_OK); echo $$id
FORCE:
# The macOS build (docs/machines/mbp2019.md): the same sources with MACOS (every system
# call goes through src/macos.s), linked as usual and turned into a static Mach-O
# executable for macOS 10.14.  Built here, on Linux; copy inferasm-macos to the Mac.
MACDEF := --defsym MACOS=1
inferasm-macos: build/mac/inferasm.elf tools/elf2macho.py
	python3 tools/elf2macho.py $< $@
# src/main.s has another size there (its system calls are calls), guarded as above.
MAIN_SIZES_MAC := 9330 5195
build/mac/inferasm.elf: $(SRC:src/%.s=build/mac/%.o)
	@set -- $$(size -A build/mac/main.o | awk '$$1 == ".text" || $$1 == ".rodata" {print $$2}'); \
	 test "$$1 $$2" = "$(MAIN_SIZES_MAC)" || { echo "inferasm-macos: code and constants of src/main.s are $$1 and $$2 bytes, not $(MAIN_SIZES_MAC): change its .skip under MACOS (docs/agent-engineering.md, Code placement)"; exit 1; }
	@$(ID_SAME)
	ld $(LDFLAGS) -o $@ $^
build/mac/%.o: src/%.s $(INC) build/build-id.inc
	@mkdir -p build/mac
	as --64 -I src$(BATCH_DEF) $(MACDEF) -o $@ $<
# The same build with tests/darwin_emu.s in the place of the macOS kernel: a Linux program
# that runs the macOS layer.  `make check-... Q=./inferasm-macemu` runs a check through it.
inferasm-macemu: $(SRC:src/%.s=build/macemu/%.o) build/macemu/darwin_emu.o
	@$(ID_SAME)
	ld $(LDFLAGS) -o $@ $^
build/macemu/%.o: src/%.s $(INC) build/build-id.inc
	@mkdir -p build/macemu
	as --64 -I src$(BATCH_DEF) $(MACDEF) --defsym DARWIN_EMU=1 -o $@ $<
build/macemu/darwin_emu.o: tests/darwin_emu.s
	@mkdir -p build/macemu
	as --64 -o $@ $<
# gpu/q4g: the whole forward pass on an integrated GPU, a program of its own in C and
# OpenCL (docs/machines/laptop.md).  Not part of inferasm and not built by default; needs a
# C compiler and the OpenCL library.
q4g: build/q4g
build/q4g: gpu/q4g.c gpu/files.h gpu/keep.h gpu/q4g.cl
	@mkdir -p build
	gcc -O2 -o $@ gpu/q4g.c -l:libOpenCL.so.1 -lm
# The program the checks run.
Q ?= ./inferasm
# Paths of the machine: W = a built llama.cpp tree that implements qwen4exp (for the
# reference tool and gguf-py), MODEL = the path of the model's split files without
# "-00001-of-00002.gguf", MTP = optionally a GGUF file with another draft block (-M).
# Give them on the command line or in local.mk, which is not
# tracked on the main branch (local.mk.example shows the form).
-include local.mk
# The AArch64 port (a64/, docs/arm64.md): the same program for an ARM server, as far as it
# is ported.  On an x86 machine it is assembled with the cross binutils
# (binutils-aarch64-linux-gnu) and run by qemu-aarch64-static (qemu-user-static); on an
# AArch64 machine with as and ld, and run as it is.  build/a64/run is what the checks start.
A64NATIVE := $(filter aarch64,$(shell uname -m))
A64AS ?= $(if $(A64NATIVE),as,aarch64-linux-gnu-as)
A64LD ?= $(if $(A64NATIVE),ld,aarch64-linux-gnu-ld)
A64RUN ?= $(if $(A64NATIVE),,qemu-aarch64-static)
# a64/dense.s is the pass of these models as it was written by hand before a64/zzdense.s was made
# from src/zzdense.s; it is not part of the program.
A64SRC := $(sort $(filter-out a64/dense.s,$(wildcard a64/*.s)))
A64INC := a64/defs.inc a64/zztpl.inc a64/zzzjinja.inc $(sort $(INC))
A64OBJ := $(A64SRC:a64/%.s=build/a64/%.o)
A64LDFLAGS := -static -e env_start
# Its build identity (a64/zver.s): as BUILD_ID, over the sources of the port.
A64_ID = { sha256sum $(A64SRC) $(A64INC); echo "$(A64LDFLAGS)"; } | sha256sum | cut -c1-16
# (Objects of sources that are gone leave with the link: some checks take all there are.)
inferasm-a64: $(A64OBJ)
	@rm -f $(filter-out $(A64OBJ),$(wildcard build/a64/*.o))
	@id=$$($(A64_ID)); grep -qs "\"$$id\"" build/a64/build-id.inc || { rm -f build/a64/build-id.inc; echo "$@: a source changed while make ran: run make again" >&2; exit 1; }
	$(A64LD) $(A64LDFLAGS) -o $@ $(A64OBJ)
build/a64/%.o: a64/%.s $(A64INC) build/a64/build-id.inc
	$(A64AS) -march=armv8.2-a+dotprod -I a64 -I src -o $@ $<
build/a64/build-id.inc: FORCE
	@mkdir -p build/a64
	@id=$$($(A64_ID)); $(ID_OK); line="    .ascii \"$$id\""; \
	 test "$$line" = "$$(cat $@ 2>/dev/null)" || { echo "$$line" > $@.$$$$ && mv $@.$$$$ $@; }
build/a64/run: inferasm-a64
	printf '#!/bin/sh\nexec $(A64RUN) "$(CURDIR)/inferasm-a64" "$$@"\n' > $@
	chmod +x $@
# The port's program for T-PART (below), which make check-part Q=build/a64/run takes.  Its zzwith.s
# is made each time, and written when it is another: the times of the files say nothing here.
build/a64/part/zzwith.s: FORCE
	@mkdir -p build/a64/part
	python3 tools/a64/port.py --with PT_CHECK zzwith $@
build/a64/part/zzwith.o: build/a64/part/zzwith.s build/a64/build-id.inc
	$(A64AS) -march=armv8.2-a+dotprod -I a64 -I src -o $@ $<
build/a64/part/inferasm: inferasm-a64 build/a64/part/zzwith.o
	$(A64LD) $(A64LDFLAGS) -o $@ $(filter-out build/a64/zzwith.o,$(A64OBJ)) build/a64/part/zzwith.o
build/a64/part/run: build/a64/part/inferasm
	printf '#!/bin/sh\nexec $(A64RUN) "$(CURDIR)/build/a64/part/inferasm" "$$@"\n' > $@
	chmod +x $@
# The checks of the port: those of check-nomodel that say something about it.  T-PORT; then,
# where both engines write the same, the port beside the x86 engine; the others as check-macemu
# runs them, with the port in the place of the program; and those with a part of their own in
# assembly, which tests/objtools.py translates and links with the objects of the port.  On an
# x86-64 machine the x86 engine is built and run beside the port; on an AArch64 machine it cannot
# be, and the checksums below stand for its output in T-EXP, T-MATH, T-LINEAR, T-LORA, T-KFILE, T-TOKFILE,
# T-DENSE and T-LOSSY (of 2026-12-24; T-DENSE's of 2026-12-30; T-LORA's of 2027-01-01; T-MATH's of 2026-12-26, with the angles of
# the positions up to MAX_CTX: it changes with it).
# No model needed.
# The checksums are of what the x86 engine writes: when src/math.s, src/math2.s, src/vec.s,
# the kernels, the tokenizer or the commands change that, they change too.  Each is renewed
# by its check, run on the x86 engine without --bits and with a switch that prints the
# checksum behind the word named here; the check must pass against its own oracle, and why
# the bits changed belongs in the commit:
#   A64_EXP_BITS      EXP_BITS=1 python3 tests/exp_check.py ./inferasm           EXPBITS
#   A64_MATH_BITS     MATH_BITS=1 python3 tests/math_check.py ./inferasm         MATHBITS
#   A64_LINEAR_BITS   LINEAR_BITS=1 python3 tests/linear_check.py ./inferasm     LINEARBITS
#   A64_LORA_BITS     LORA_BITS=1 python3 tests/lora_check.py ./inferasm         LORABITS
#   A64_KFILE_BITS    KFILE_BITS=1 python3 tests/kfile_check.py ./inferasm       KFILEBITS
#   A64_TOKFILE_BITS  TOKFILE_BITS=1 python3 tests/tokfile_check.py ./inferasm   TOKFILEBITS
#   A64_DENSE_BITS    DENSE_BITS=1 python3 tests/dense_check.py ./inferasm       DENSEBITS
#   A64_LOSSY_BITS    LOSSY_BITS=1 python3 tests/lossy_check.py ./inferasm       LOSSYBITS
# check-lora, check-kfile, check-tokfile, check-dense and check-lossy hold the x86 engine to the last five; check-make (T-MAKE)
# runs the first three commands and asks for the checksums that stand here.
# What T-HC, T-FEW, T-QSA, T-ISA and T-LOSSY do not run of a64/model.s, the
# attention without a window, the tables of the embedding, the draft head, has no check here: that takes the model:
#   make check-fwd check-tok check-batch check-two check-decide check-part Q=build/a64/run CHECK_SLOW=30
A64SLOW := $(if $(A64NATIVE),,CHECK_SLOW=$(or $(CHECK_SLOW),4))
A64_X86 := $(if $(A64NATIVE),,./inferasm)
A64_EXP_BITS := 2488cfb0f3935d8bc41ad6da88aacb818bf7e6a547ee6ee61c0015a851b34488
A64_MATH_BITS := 267a784b2bede2ca4773d32545d29d15c5e4b214a057b5ca8db8924645e75506
A64_LINEAR_BITS := cfc89e20a2d55e5adfbddc859677df56e7fa5f4d95162e62c20ff85b66dc515b
A64_LORA_BITS := 95973632c090c3d9fb5c5b2be745fea6213a45f296d492d080892336b1274f64
A64_KFILE_BITS := 11107ed8ddc7601c9c128214da9d832b04477696d6b8eab50ed98e1cab538e82
A64_DENSE_BITS := ad24194775a313e53fd6d0d2f468a15589e88e37d2456ebf1135be79b6fece0f
A64_TOKFILE_BITS := 2581af9a49f796fb062ebfde9d2efd789b100323e2bef5c0f13d496b67c9dc23
.PHONY: check-a64 check-list
A64_LOSSY_BITS := 5d6bb7adc01c98f41b8d204e6e19541ec07713eb39e4f58fa1b7fcf2d7729c2f
A64_CHECKS := check-args check-embed check-dnchat check-dntool check-logp check-dndecide check-jinja check-jserve check-q8convert check-isa-file
check-a64: build/a64/run $(if $(A64NATIVE),,inferasm)
	python3 tests/port_check.py
	python3 tests/a64_read_check.py
	python3 tests/version_check.py --a64 build/a64/run inferasm-a64
	python3 tests/gguf_check.py build/a64/run build/gguf-tmp-a64
	python3 tests/list_check.py build/a64/run
	python3 tests/dequant_file_check.py build/a64/run
	python3 tests/exp_check.py --bits $(A64_EXP_BITS) $(A64_X86) build/a64/run
	python3 tests/math_check.py --bits $(A64_MATH_BITS) $(A64_X86) build/a64/run
	python3 tests/linear_check.py --bits $(A64_LINEAR_BITS) $(A64_X86) build/a64/run
	python3 tests/kfile_check.py --bits $(A64_KFILE_BITS) $(A64_X86) build/a64/run
	python3 tests/pool_check.py build/a64/run
	python3 tests/lora_check.py --bits $(A64_LORA_BITS) $(A64_X86) build/a64/run
	python3 tests/io_check.py $(A64_X86) build/a64/run
	python3 tests/tokfile_check.py --bits $(A64_TOKFILE_BITS) $(A64_X86) build/a64/run
	python3 tests/spm_check.py $(A64_X86) build/a64/run
	python3 tests/dense_check.py --bits $(A64_DENSE_BITS) $(A64_X86) build/a64/run
	python3 tests/dngen_check.py $(A64_X86) build/a64/run
	python3 tests/lossy_check.py --bits $(A64_LOSSY_BITS) $(A64_X86) build/a64/run
	$(A64SLOW) $(MAKE) $(A64_CHECKS) Q=build/a64/run
	python3 tests/hc_check.py build/a64 build/a64/run
	python3 tests/few_check.py build/a64 build/a64/run
	python3 tests/init_check.py build/a64 build/a64/run
	python3 tests/whole_check.py build/a64
	python3 tests/long_check.py build/a64
	python3 tests/sample_check.py build/a64
	python3 tests/act_check.py build/a64
	python3 tests/json_check.py build/a64
	python3 tests/prompt_check.py build/a64
	$(A64SLOW) python3 tests/qsa_check.py build/a64
	$(A64SLOW) python3 tests/keep_check.py build/a64
	python3 tests/schema_check.py build/a64
	python3 tests/wake_check.py build/a64
	python3 tests/lock_check.py build/a64 build/a64/run
	python3 tests/day_check.py build/a64
	$(A64SLOW) python3 tests/serve_stub_check.py build/a64
	@echo "check-a64: passed, but for what a line above says was not run; the pass of the large model is not among it: see the Makefile"
W ?=
MODEL ?=
MTP ?=
GGUF_PY ?= $(W)/gguf-py
export GGUF_PY
.PHONY: need-w need-model need-refs refs check check-gguf check-fwd check-tok check-chat check-batch check-two check-spec check-srv check-again clean
need-w:
	@test -n "$(W)" || { echo "inferasm: set W=<llama.cpp tree> on the command line or in local.mk"; exit 1; }
need-model:
	@test -n "$(MODEL)" || { echo "inferasm: set MODEL=<prefix of the split files> on the command line or in local.mk"; exit 1; }
# Reference tool on that llama.cpp build (C++, test side only).
build/ref: tests/ref.cpp | need-w
	@mkdir -p build
	g++ -O2 -std=c++17 -I$(W)/include -I$(W)/ggml/include $< -o $@ \
	    -L$(W)/build/bin -lllama -lggml -lggml-base -Wl,-rpath,$(W)/build/bin
# Reference dumps of llama.cpp for the forward-pass checks (about two minutes).
GGUF := $(MODEL)-00001-of-00002.gguf $(MODEL)-00002-of-00002.gguf
IDS5 := 760 6511 314 9338 369
empty :=
space := $(empty) $(empty)
comma := ,
refs: build/ref need-model
	rm -rf build/ref1 build/ref5 && mkdir -p build/ref1 build/ref5
	build/ref $(firstword $(GGUF)) dump build/ref1 $(firstword $(IDS5))
	build/ref $(firstword $(GGUF)) dump build/ref5 $(IDS5)
# The dumps `make refs` writes; logits.bin is the file a dump ends with.  The checks that
# read them stop here when they are missing: writing them loads the model in llama.cpp,
# which no check does by itself.
need-refs:
	@test -f build/ref1/logits.bin -a -f build/ref5/logits.bin || { echo "inferasm: the reference dumps build/ref1 and build/ref5 are missing: run 'make refs' once (it needs W and MODEL and loads the model in llama.cpp, about two minutes)"; exit 1; }
# T-FWD1, T-FWD5, T-FWD5B, T-FWD5F (docs/plan.md, M4), against the dumps of `make refs`.
check-fwd: $(Q) need-model need-refs
	rm -f build/fwd1.bin build/fwd5r.bin build/fwd5b.bin build/fwd5.bin
	$(Q) fwd build/fwd1.bin $(firstword $(IDS5)) $(GGUF)
	python3 tests/fwd_check.py build/fwd1.bin build/ref1
	python3 tests/fwd_route.py build/ref5 5 build/route5.bin
	$(Q) fwd-route build/fwd5r.bin $(subst $(space),$(comma),$(IDS5)) build/route5.bin $(GGUF)
	python3 tests/fwd_check.py build/fwd5r.bin build/ref5 --forced
	$(Q) -b 5 fwd-route build/fwd5b.bin $(subst $(space),$(comma),$(IDS5)) build/route5.bin $(GGUF)
	python3 tests/fwd_check.py build/fwd5b.bin build/ref5 --forced
	$(Q) fwd build/fwd5.bin $(subst $(space),$(comma),$(IDS5)) $(GGUF)
	python3 tests/fwd_check.py build/fwd5.bin build/ref5 --argmax-only
# T-TOK: the tokenizer against llama.cpp.
check-tok: $(Q) build/ref need-model
	python3 tests/tok_check.py $(Q) build/ref $(firstword $(GGUF))
# T-CHAT: chat template and tool-call reader (no model run).  Needs jinja2; a private copy
# goes into build/venv.
build/venv/ok:
	python3 -m venv build/venv
	build/venv/bin/pip install -q jinja2
	touch $@
check-chat: $(Q) build/venv/ok need-model
	build/venv/bin/python tests/chat_check.py $(Q) $(GGUF)
# T-BATCH: a batch computes every position exactly as a single pass does.
IDS48 := 760,6511,314,9338,369,11751,13,561,6511,314,9564,369,19241,13,561,6511,314,14898,369,21047,13,561,6511,314,17163,369,23327,13,561,220,21,20956,9197,30183,1110,1850,37705,17972,79084,81099,12102,11495,10589,36346,7613,291,2176,198
IDS100 := $(IDS48),$(IDS48),760,6511,314,9338
IDS256 := $(IDS100),$(IDS100),$(IDS48),760,6511,314,9338,369,11751,13,561
check-batch: $(Q) need-model
	$(Q) -b 1 -l fwd build/batch1.bin $(IDS48) $(GGUF) > /dev/null
	$(Q) -b 5 -l fwd build/batch5.bin $(IDS48) $(GGUF) > /dev/null
	$(Q) -b 16 -l fwd build/batch16.bin $(IDS48) $(GGUF) > /dev/null
	$(Q) -b 64 -l fwd build/batch48.bin $(IDS48) $(GGUF) > /dev/null
	cmp build/batch1.bin build/batch5.bin
	cmp build/batch1.bin build/batch16.bin
	cmp build/batch1.bin build/batch48.bin
	$(Q) -b 1 -l fwd build/batch1x.bin $(IDS100) $(GGUF) > /dev/null
	$(Q) -b 64 -l fwd build/batch100.bin $(IDS100) $(GGUF) > /dev/null
	cmp build/batch1x.bin build/batch100.bin
	$(Q) -b 128 -l fwd build/batch100w.bin $(IDS100) $(GGUF) > /dev/null
	cmp build/batch1x.bin build/batch100w.bin
	$(if $(filter 256,$(BATCH)),$(Q) -b 64 -l fwd build/batch256n.bin $(IDS256) $(GGUF) > /dev/null)
	$(if $(filter 256,$(BATCH)),$(Q) -b 256 -l fwd build/batch256w.bin $(IDS256) $(GGUF) > /dev/null)
	$(if $(filter 256,$(BATCH)),cmp build/batch256n.bin build/batch256w.bin)
	$(Q) -b 16 -l -P fwd build/batch16p.bin $(IDS48) $(GGUF) > /dev/null
	cmp build/batch1.bin build/batch16p.bin
	@echo "T-BATCH: logits of batches of 1, 5, 16, 48, 64 + 36 and 100 are identical$(if $(filter 256,$(BATCH)),; 256 in batches of 64 and in one too), and with the lookup tables copied (-P)"
# T-SPEC: speculative decoding leaves tokens and state as plain decoding does (about 15 minutes).
check-spec: $(Q) need-model
	python3 tests/spec_check.py $(Q) $(GGUF) $(if $(MTP),-M $(MTP)) -F data/draft-ids.txt
# T-LIVE: tests/bench_live.py against itself and a stand-in for the server; needs no model.
check-live:
	python3 tests/bench_live.py selftest
.PHONY: check-live
# T-SRV: the server through HTTP, with the malformed requests.  Starts its own server.
PORT ?= 8197
check-srv: $(Q) need-model
	python3 tests/serve_run.py $(PORT) $(Q) $(GGUF)
# T-AGAIN: a request asked again (the copy from what was generated before), every draft option.
check-again: $(Q) need-model
	python3 tests/again_check.py $(PORT) $(Q) $(GGUF) $(if $(MTP),-M $(MTP)) -F data/draft-ids.txt
check-two: $(Q) need-model
	python3 tests/two_check.py $(Q) $(GGUF)
# T-PART: the state behind a prompt that a batch with drafts keeps (src/zzpart.s) is the state the
# prompt's tokens leave in batches of their own, byte for byte.  A program of its own: the engine
# with the comparison in src/zzwith.s (PT_CHECK), which the engine does not have (it names the
# engine's build: the sources are the same).
build/part/zzwith.o: src/zzwith.s $(INC) build/build-id.inc
	@mkdir -p build/part
	as --64 -I src$(BATCH_DEF) --defsym PT_CHECK=1 -o $@ $<
build/part/inferasm: $(OBJ) build/part/zzwith.o
	@$(ID_SAME)
	ld $(LDFLAGS) -o $@ $(filter-out build/zzwith.o,$(OBJ)) build/part/zzwith.o
PART ?= $(if $(filter build/a64/run,$(Q)),build/a64/part/run,build/part/inferasm)
.PHONY: check-part
check-part: $(PART) $(Q) need-model
	python3 tests/part_check.py $(PORT) $(PART) $(Q) $(GGUF) $(if $(MTP),-M $(MTP)) -F data/draft-ids.txt
# T-DECIDE: the answers of `decide` and of POST /v1/systemone against the logits of `fwd` for the
# same tokens, and the fixed part of a question that is not read again.  Starts its own server.
.PHONY: check-decide
check-decide: $(Q) need-model
	python3 tests/decide_check.py $(PORT) $(Q) build/decide-tmp $(GGUF)
# T-GGUF: damaged and hostile model files stop the program with a message (no model needed;
# one scratch file is sparse, 11.5 GB on paper).  Every run has a directory of its own in
# the one named here, and removes it.
check-gguf: $(Q)
	python3 tests/gguf_check.py $(Q) build/gguf-tmp$(patsubst inferasm%,%,$(notdir $(Q)))
# T-HPARAM: the numbers of src/zhparam.s, which a model file is compared with, are those of
# src/model.s (its object: constants, tables of shapes).  Of the Linux build, whatever Q
# is.  No model needed.
.PHONY: check-hparam
check-hparam: inferasm
	python3 tests/hparam_check.py inferasm build/model.o src
# T-VERSION: the build that the three programs name, against the sources, and a copy of the
# sources that is built, changed and built again.  No model needed.
.PHONY: check-version
check-version: inferasm inferasm-macemu inferasm-macos
	python3 tests/version_check.py inferasm inferasm-macemu inferasm-macos
# T-ARGS: command lines without a command or without the value of an option end with the
# usage text, never with a signal (no model needed).
.PHONY: check-args
check-args: $(Q)
	python3 tests/args_check.py $(Q)
# T-LIST on files written by the test: the tensor table against gguf-py's (no model needed).
check-list: $(Q)
	python3 tests/list_check.py $(Q)
# T-DEQUANT on a file written by the test (every element type, bit for bit against gguf-py)
# and T-EXP (test-exp against NumPy).  No model needed.
.PHONY: check-dequant check-exp check-math check-linear
# T-LINEAR on a file written by the test: the products of the types that go through the
# float kernel against NumPy (the others: T-KFILE).  No model needed.
check-linear: $(Q)
	python3 tests/linear_check.py $(Q)
# T-LOSSY on a file written by the test: the Q8_0 rows stored with 6, 5 and 4 bits a value
# (option -q), with every level of kernels.  No model needed.
.PHONY: check-lossy
check-lossy: $(Q)
	python3 tests/lossy_check.py --bits $(A64_LOSSY_BITS) $(Q)
# T-PORT: the files of a64/ that are made from src/ (tools/a64/port.py) are those of the
# sources as they are: after a change to src/, run python3 tools/a64/port.py.  No model needed.
.PHONY: check-port
check-port:
	python3 tests/port_check.py
# T-A64READ: the files of a64/ and the drivers of the checks for it, read as the assembler, ld and
# the processor take them, where there is none of the three: names, numbers, and the return address.
.PHONY: check-a64read
check-a64read:
	python3 tests/a64_read_check.py
# T-TOOLS: ids_text.py, draft_ids.py, replay.py and figures.py of tools/, with small vocabularies and a
# server of the check.  No model needed.
.PHONY: check-tools
check-tools: $(Q)
	python3 tests/tools_check.py $(Q)
# T-GPUFILE: the files the program for the GPU reads and writes (gpu/files.h), without a GPU, OpenCL
# or a model.  Needs a C compiler; without one it says that it asked nothing.
.PHONY: check-gpufile
check-gpufile:
	python3 tests/gpufile_check.py
# T-MATH: the functions of math2.s and vec.s (test-math) against NumPy.  No model needed.
check-math: $(Q)
	python3 tests/math_check.py $(Q)
check-dequant: $(Q)
	python3 tests/dequant_file_check.py $(Q)
check-exp: $(Q)
	python3 tests/exp_check.py $(Q)
# T-ISA: every choice of kernels and of the form of the weights that the processor can
# run (src/zenv.s) gives the same products: a small file with one matrix of every integer
# type against NumPy and among the choices (no model needed), then the logits of 48 tokens
# of the model, 16 a batch, with the kernels of every level and the experts in the file
# against the machine's own choice (of a model with Q8_0 stacks of experts, and with
# INFERASM_MEM=file set for the check: tests/isa_check.py says what is compared then).
# The check asks the program which levels the processor has (`inferasm env`) when it runs.
check-isa: $(Q) need-model
	@mkdir -p build
	python3 tests/isa_check.py $(Q) build $(IDS48) $(GGUF)
# T-ISA, the part on the small file alone: no model needed.
.PHONY: check-isa-file
check-isa-file: $(Q)
	python3 tests/isa_check.py $(Q)
# T-HC: the hyper-connection mix, called from a small program of its own, against NumPy with
# every level of kernels the processor has; no model needed.
.PHONY: check-hc
check-hc: $(Q)
	python3 tests/hc_check.py build $(Q)
# T-FEW: the experts of a block, from the router to its output, and options -e and -E (fewer
# experts a token), against NumPy with every level of kernels; no model needed.
.PHONY: check-few
check-few: $(Q)
	python3 tests/few_check.py build $(Q)
# T-WAKE: what src/zzwake.s asks for when the experts or the private copy have left the memory,
# in a program of its own on a file of 120 MB it writes; no model needed.
.PHONY: check-wake
check-wake: inferasm
	python3 tests/wake_check.py build
# T-LOCK: option -w, which weights stay in memory (src/zzlock.s), by what the system says is locked; no model needed.
.PHONY: check-lock
check-lock: $(Q)
	python3 tests/lock_check.py build $(Q)
# T-INIT: a program that is the first process of a container ends by SIGTERM, SIGINT and SIGHUP
# (src/zzinit.s), with models the check writes.  No model needed; needs jinja2.
.PHONY: check-init
check-init: $(Q)
	python3 tests/init_check.py build $(Q)
# T-DAY: the dates in the prompts of the chat templates, on every day until 2200, in a program of its
# own against Python's calendar; no model needed.
.PHONY: check-day
check-day: inferasm
	python3 tests/day_check.py build
# T-TOPO: what src/zenv.s finds of a machine and chooses for it, on machines that are not there: its
# cpuid, xgetbv and syscall are calls of a driver in a program of its own.  No model needed.
.PHONY: check-topo
check-topo: inferasm
	python3 tests/topo_check.py build
# T-ROAM: when the threads leave a crowded cpu and when they are bound again (src/zzroam.s), in a
# program of its own with five threads; the waiting is written by the check, so the load of the
# machine does not matter.  No model needed.
.PHONY: check-roam
check-roam: inferasm
	python3 tests/roam_check.py build
# T-ROWS: which products go out in guided chunks and which in fixed shares, by the machine
# (src/zzrows.s), in a program of its own.  No model needed.
.PHONY: check-rows
check-rows: inferasm
	python3 tests/rows_check.py build
# T-PAGE: on which machine the copy of the weights is asked for in large pages (src/zzpage.s), in a
# program of its own.  No model needed.
.PHONY: check-page
check-page: inferasm
	python3 tests/page_check.py build
# T-QSA: the block-sparse selection of the full-attention blocks and the angles of the
# positions, up to the last position of the context, against NumPy, in a program of its own
# that calls the engine's full_attn on one written block; about ten seconds, below 1 GB; no
# model needed.
.PHONY: check-qsa
check-qsa: inferasm
	python3 tests/qsa_check.py build
# T-KEEP: which kept conversation gives way (src/zpark.s, option -c), and the file of -k
# written, read and damaged, in a program of its own with stand-ins for the model; no model
# needed.  It writes some hundred MB below the directory for temporary files (TMPDIR).  With a C
# compiler it asks for the file of q4g -k too (gpu/keep.h); without one it says that it did not.
.PHONY: check-keep
check-keep: inferasm
	python3 tests/keep_check.py build
# T-SCHEMA: answers in JSON with a schema (src/zzzschema.s): schemas written by hand and made at
# random, against a definition written again in Python, in a program of its own; no model needed.
.PHONY: check-schema
check-schema: inferasm
	python3 tests/schema_check.py build
# T-SAMPLE: the sampler of src/gen.s on logits made by the test, against its definition; no model needed.
.PHONY: check-sample
check-sample: inferasm
	python3 tests/sample_check.py build
# T-ACT: activations as bytes (act_q8, act_q8k, act_q8kp of src/qdot.s) for zeros, NaN, infinities, subnormal numbers and
# what does not fit, against the same arithmetic in NumPy; no model needed.
.PHONY: check-act
check-act: inferasm
	python3 tests/act_check.py build
# T-JSON: the JSON reader and writer (src/json.s) on texts made at random, whole and damaged, each in front of a page that
# must not be touched, against Python's json; no model needed.
.PHONY: check-json
check-json: inferasm
	python3 tests/json_check.py build
# T-PROMPT: the prompt of the large model and its reader of tool calls (src/chat.s) on requests and texts made at random,
# against the rules of the template written a second time in Python; no model needed.  (T-CHAT holds these to the template.)
.PHONY: check-prompt
check-prompt: inferasm
	python3 tests/prompt_check.py build
# T-THREAD: the thread pool (src/thread.s) in a program of its own: jobs of every kind in an order made at random, every row,
# index and call exactly once, and every thread at work; no model needed.
.PHONY: check-thread
check-thread: inferasm
	python3 tests/thread_check.py build
# T-WHOLE: the kept short answers (src/zzwhole.s): which answer is offered as the drafts of
# a round, in a program of its own against the rules written again in Python; no model needed.
.PHONY: check-whole
check-whole: inferasm
	python3 tests/whole_check.py build
# T-LORA: synthetic GGUF adapters on base matrices of eight types, checked against NumPy.
.PHONY: check-lora
check-lora: $(Q)
	python3 tests/lora_check.py --bits $(A64_LORA_BITS) $(Q)
# T-KFILE: the kernels for K rows in the file's form (src/kfile.inc, with every level the
# processor has) and for Q8_0 rows against NumPy on gguf-py weights, one activation and
# several; no model needed, gguf-py from GGUF_PY or an installed gguf package.
# KFILE_THREADS=1 runs it with one thread only (the check's own choice: 1 2 4).
.PHONY: check-kfile
KFILE_THREADS ?=
check-kfile: $(Q)
	python3 tests/kfile_check.py --bits $(A64_KFILE_BITS) $(Q) $(KFILE_THREADS)
# T-TOKFILE: the tokenizer on a vocabulary the test writes, against a tokenizer in Python
# (T-TOK is the check against llama.cpp on the model's vocabulary).  The texts that are no
# UTF-8 have no such reference: for them, and for all, the ids must have the checksum
# recorded above for the port.  No model needed.
.PHONY: check-tokfile
check-tokfile: $(Q)
	python3 tests/tokfile_check.py --bits $(A64_TOKFILE_BITS) $(Q)
# T-LONG: a long piece of text without a break (src/zzlong.s): the same ids as the way of the short
# ones and as the definition, and a time that grows with the length alone.  No model needed.
.PHONY: check-long
check-long: inferasm
	python3 tests/long_check.py build
# T-SPM: the tokenizer SPM (src/zzspm.s: tokenizer.ggml.model "llama") on vocabularies the test
# writes, against its definition in Python, and what it refuses.  No model needed.
.PHONY: check-spm
check-spm: $(Q)
	python3 tests/spm_check.py $(Q)
# T-DENSE: the forward pass of the dense decoders (src/zzdense.s: llama, qwen2, qwen3) on
# small models the test writes, against a pass in NumPy, and what it refuses.  No model needed.
.PHONY: check-dense
check-dense: $(Q)
	python3 tests/dense_check.py --bits $(A64_DENSE_BITS) $(Q)
# T-DNGEN: text generation (`gen`) with those decoders on small models the test writes, against
# the pass in NumPy: the tokens, the token before a text, the ends of one.  No model needed.
.PHONY: check-dngen
check-dngen: $(Q)
	python3 tests/dngen_check.py $(Q)
# T-EMBED: embeddings (`embed`, and `serve` with a model for them) on small models the test
# writes, against the definition in NumPy of T-DENSE; no model needed.
.PHONY: check-embed
check-embed: $(Q)
	python3 tests/embed_check.py $(Q)
# T-DNCHAT: the chat server (`serve`) with a model of those architectures: prompts as jinja2
# writes them from the templates, answers as the pass in NumPy gives them. No model needed;
# needs jinja2.
.PHONY: check-dnchat
check-dnchat: $(Q)
	python3 tests/dnchat_check.py $(Q)
# T-DNTOOL: tools with those models: the prompts as jinja2 writes them, the calls that come
# out of answers. No model needed; needs jinja2.
.PHONY: check-dntool
check-dntool: $(Q)
	python3 tests/dntool_check.py $(Q)
# T-LOGP: logprobs of a chat completion: the numbers against those computed in Python from the logits, and
# that each token of the content has one, in groups of the checks around it.  No model needed; needs jinja2.
.PHONY: check-logp
check-logp: $(Q)
	python3 tests/logprobs_check.py $(Q)

# T-JINJA: the interpreter for chat templates (`template`) against jinja2, on small templates, random
# programs and the templates of the two checks above.  No model needed; needs jinja2.
.PHONY: check-jinja
check-jinja: $(Q)
	python3 tests/jinja_check.py $(Q)
# T-JSERVE: the chat server with a template that is none of those it knows, which it runs: the
# templates of T-DNCHAT with a comment behind them, and others.  No model needed; NumPy, gguf-py
# and jinja2.
.PHONY: check-jserve
check-jserve: $(Q)
	python3 tests/jinja_serve_check.py $(Q)

# T-DNDECIDE: decisions (`decide`, POST /v1/systemone) with those models.
.PHONY: check-dndecide
check-dndecide: $(Q)
	python3 tests/dndecide_check.py $(Q)
# T-Q8CONVERT: tools/q8_convert.py on files the test writes: the rule against exact
# fractions, the overlay and the whole file against each other in the engine, damaged
# files.  No model needed.
.PHONY: check-q8convert
check-q8convert: $(Q)
	python3 tests/q8convert_check.py $(Q)
# T-CTX: a conversation of about 250,000 tokens, near the limit of 262,144 (D100).  About an
# hour, so not part of `make check`.  Starts its own server, with the options of CTX_OPTS:
# `make check-ctx CTX_OPTS="-M <draft block> -F data/draft-ids.txt -P"`.  CTX_CHARS=30000
# takes so many characters of the text and not all 829,947: a few minutes, to try the script.
check-ctx: $(Q) need-model
	CTX_CHARS=$(CTX_CHARS) python3 tests/ctx_check.py $(PORT) $(Q) $(GGUF) $(CTX_OPTS)
# T-PLACE: the code of the files that are not src/main.s and not z*.s (but the zk_*.s,
# which hold kernels) lies where tests/place.txt records it: every code symbol, where the
# code of each file begins and how long it is, and for the files with the kernels and the
# code measured around them where the instructions begin inside each symbol; and the
# constants and variables of the files have the sizes, and begin at the places within a
# page, that are recorded.  Not seen: code that moves between two symbols of a file
# without kernels.  Of the Linux build, whatever Q is.
# `python3 tests/place_check.py --write inferasm tests/place.txt` renews the list and prints
# what the commit has to explain.  No model needed; reads the objects with nm and objdump.
.PHONY: check-place
check-place: inferasm
	python3 tests/place_check.py inferasm tests/place.txt
	python3 tests/fall_check.py inferasm
# T-CLOBBER: the general registers that a routine changes, read from the objects, against what the comment above it says,
# and code that reads one of them after a call.  Of the Linux build, whatever Q is.  No model needed.
.PHONY: check-clobber
check-clobber: inferasm
	python3 tests/clobber_check.py build
# T-STUB: requests that wait at the server (src/zserve.s, and what http.s, chat.s, gen.s and
# fiber.s do with several requests), and what src/zreq.s does, over HTTP on free ports of 127.0.0.1, with
# tests/serve_stub.s in the place of the model and the tokenizer.  It links the objects of
# the Linux build, whatever Q is; then, for what asks the system for more than the sockets
# (-L, the random state), those of inferasm-macemu.  About half a minute; no model needed.
.PHONY: check-serve-stub
check-serve-stub: inferasm inferasm-macemu
	python3 tests/serve_stub_check.py build
	python3 tests/serve_stub_check.py build/macemu fast saving chance
# T-ABS: tests/abs_check.py on the objects of the three builds (its head says what it asks
# of them; src/macos.s has code in the macOS builds only).  No model needed.
.PHONY: check-abs
check-abs: inferasm inferasm-macos inferasm-macemu
	python3 tests/abs_check.py build build/mac build/macemu
# tests/io_check.py on the program (its head says what it asks of it).  No model needed.
.PHONY: check-io
check-io: $(Q)
	python3 tests/io_check.py $(Q)
# T-MACHO: inferasm-macos is a Mach-O file the loader of macOS 10.14 accepts, read with
# llvm-objdump (LLVM; the check fails where it is not installed, LLVM_OBJDUMP names it
# where it has another name), and holds the segments of the ELF file it was made from.
# No model needed.
.PHONY: check-macho
check-macho: inferasm-macos
	python3 tests/macho_check.py inferasm-macos build/mac/inferasm.elf
# T-MACEMU, the part that needs no model: the checks below through the macOS build's
# engine with tests/darwin_emu.s in the place of the kernel.  They are the checks without
# a model that start the program they are given.  The others have nothing to run there:
# T-LIVE starts no engine, T-PLACE and T-ABS read objects, T-HPARAM asks the Linux build
# about src/model.s, T-VERSION starts inferasm-macemu itself, T-HC, T-FEW, T-WAKE, T-LOCK, T-INIT, T-DAY, T-QSA, T-KEEP and T-STUB link
# the objects of the Linux build with drivers of their own, T-MACHO reads
# inferasm-macos, T-MACENV starts both builds itself, T-INSTALL is about an installer for
# Linux with systemd, and T-MAKE is about this file.
# With the model, by hand: `make check-batch check-two Q=./inferasm-macemu` (T-SRV does not
# pass through it as it is written: docs/machines/mbp2019.md).
MACEMU_CHECKS := check-args check-gguf check-list check-dequant check-exp check-math check-linear check-lora check-kfile check-tokfile check-spm check-dense check-dngen check-embed check-dnchat check-dntool check-logp check-dndecide check-jinja check-jserve check-q8convert check-isa-file check-lossy check-io
.PHONY: check-macemu
check-macemu: inferasm-macemu
	$(MAKE) $(MACEMU_CHECKS) Q=./inferasm-macemu
# T-MACENV: the macOS build asks the system for its memory (hw.memsize), and the stand-in
# answers with the MacBook's 8 GiB; the Linux build prints the machine's.  No model needed.
.PHONY: check-macenv
check-macenv: inferasm inferasm-macemu
	python3 tests/macenv_check.py ./inferasm ./inferasm-macemu
# T-INSTALL: deploy/install, the installer of the systemd user service, with stand-ins for
# systemctl, loginctl, journalctl and the engine, and model files that are headers only;
# what it says to the engine is also tried on the program itself.  No model, no systemd.
.PHONY: check-install
check-install: $(Q)
	python3 tests/install_check.py $(Q)
# T-MAKE: the targets of this file against themselves: every check is in `check` or named
# as left out, those without a model are all in check-nomodel and, where they are given
# the program, in check-macemu; `check` asks for the model and the dumps before a check
# loads the model; check-fwd stops without both dumps; the three checksums above that no
# other target of `check` compares are those the engine writes.  No model needed.
.PHONY: check-make
check-make: $(Q)
	python3 tests/make_check.py $(Q)
# The checks that need no model, no llama.cpp tree and no server.  They need Python with
# NumPy and gguf-py (GGUF_PY or an installed gguf package), for T-DNCHAT, T-JINJA and T-INIT jinja2 and for T-MACHO
# llvm-objdump.
.PHONY: check-nomodel
check-nomodel: check-place check-clobber check-port check-a64read check-gpufile check-tools check-version check-live check-args check-gguf check-hparam check-list check-dequant check-exp check-math check-linear check-lora check-kfile check-tokfile check-long check-sample check-act check-json check-prompt check-thread check-spm check-dense check-dngen check-embed check-dnchat check-dntool check-logp check-dndecide check-jinja check-jserve check-q8convert check-isa-file check-lossy check-hc check-few check-wake check-lock check-init check-topo check-roam check-rows check-page check-day check-qsa check-serve-stub check-keep check-schema check-whole check-io check-abs check-macho check-macemu check-macenv check-install check-make
# All checks but T-CTX above and check-a64: those without the model first, then
# need-model, need-refs and build/ref (which asks for W), so that a tree without the
# model, the dumps of `make refs` or the llama.cpp tree is told so before the first check
# loads the model.
check: check-nomodel need-model need-refs build/ref check-isa check-tok check-chat check-fwd check-batch check-two check-spec check-srv check-again check-part check-decide
# The programs under the name of before D107 go too: a tree that was built then has them.
clean:
	rm -rf build inferasm inferasm-macos inferasm-macemu inferasm-a64 q4asm q4asm-macos q4asm-macemu q4asm-a64
.PHONY: clean refs check-gguf check-fwd check-tok check-chat check-batch check-two check-spec check-srv check-again check-ctx check check-isa q4g
