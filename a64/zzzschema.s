# AArch64.  Written by tools/a64/port.py from src/zzzschema.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The schema of an answer in JSON (D161): "response_format" with a "schema".
#
# The answer is read by the reader of JSON of gen.s (jc_step), one state for all of it.  Beside
# it go one or more readings of the schema, at most SB_MAX: where the schema leaves a choice
# (anyOf, oneOf) the text says only later which one was taken, so each choice is a reading of its
# own and the ones the text contradicts are dropped.  A byte may come when jc_step takes it and a
# reading is left.  Every reading that is left can be brought to an end, so one that finds no
# place may be dropped as well.
#
# Before the answer the schema is put into nodes (sb_open): one for each place in the text of the
# schema a value is described at, which is also how a schema that refers to itself ends.  What
# holds together ($ref beside other keys, allOf) goes into one node; a node with a choice is an
# array of nodes, each with all that stands beside the choice.  N_NEED of a node is how many
# containers must at least be open inside its value: jc_step takes JC_DEPTH of them, and what does not
# fit into the rest is not begun.
#
# sb_msgs     for sy_msgs (zzsys.s): the schema of the request, or status 400
# sb_tok, sb_take, sb_first   in the place of jc_tok, jc_take and tg_first, which they go to when
# the answer has no schema (dnc_* in zzchat.s, through which the sampler comes here)
# sb_open     the schema at rsi, for sb_msgs and tests/schema_driver.s
# sa_begin, sa_tool   for jt_begin (zzcall.s): the tools of a request, whose arguments are held to their schemas in
# the same way, and sa_byte for jt_one: one byte of them
#
# A request can hold up all others by what its schema makes the server do.  So what is done for the nodes is counted
# (sb_spend), and a schema that needs too much is refused.  What is done for a byte is kept small: N_BEG, the bits and
# the ranges in T_NUM, sb_slots.  It still grows with the readings and with the members of a choice that begin alike, and
# an answer cannot be refused halfway: so it is counted too (sb_steps), and when it is too much for one place, of the
# tokens that were not asked about yet only those of one byte are taken, which sb_bytes has looked up (sb_tok).
#
# The sampler comes to dnc_first and dnc_take only with tg_on, the grammar of calls.  There are no
# calls in an answer in JSON, so the first question about a token sets it, and TS_ST, which is not
# read otherwise.  Before that question tg_on is 0, as src/zzwith.s wants it.
#
# The sampler has numbers in xmm0 and xmm1 while it asks: what runs then uses xmm2 to xmm6.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
.include "defs.inc"

.equ SB_MAX, 64                     // readings at a time
.equ SB_SLOTS, 24                   // states behind the first byte of a token that are kept
.equ SB_ROOM, (4 << 20) + SB_SLOTS*SB_SIZE // bytes for the states and the nodes
.equ SB_TEXT, 256 << 10             // bytes the schema may have
.equ SB_NODES, 4096
.equ SB_FILLS, 16384                // texts put into nodes ($ref: the same one again and again)
.equ SB_DEEP, 256                   // of them, and of choices, one in the other without a value between
.equ SB_VALUES, 32768               // listed values, those of a choice once for each of its members
.equ SB_WORK, 64 << 20              // steps for the nodes: bytes looked at, those of an object put into one eightfold,
# and entries of lists gone through
.equ SB_ENTS, 256                   // properties in the list of a node, those counted that a choice has changed: never so
# many, since sb_fewer leaves one of each
.equ SB_ALSO, 64                    // schemas that hold together for one value
.equ SB_STEPS, 24 << 20             // steps for the tokens asked about before one is chosen
.equ SB_ASKS, 8                     // questions before the bytes that may come next are looked for
.equ SB_DIGITS, 15                  // of a number with bounds: a double has them all

.equ N_NEXT, 0                      // a node: the one made before it,
.equ N_TEXT, 8                      // the text it was made of (0: put together of several),
.equ N_PROPS, 16                    // its properties, the last first (E_*),
.equ N_REQ, 24                      // which of them must be there (bits),
.equ N_ADDL, 32                     // the node of a property that is none of them, 0 = there is none,
.equ N_ITEMS, 40                    // of an item,
.equ N_PFX, 48                      // and those of the first items (an array of N_NPFX),
.equ N_ENUM, 56                     // the values it can have (an array of N_NENUM E_*, in the order of their bytes),
.equ N_ALTS, 64                     // N_NALT nodes, of which it is one,
.equ N_ANY, 72                      // and before they are made the text of anyOf,
.equ N_MIN, 80                      // the bounds of a number (doubles),
.equ N_MAX, 88
.equ N_MINI, 96                     // of the number of items,
.equ N_MAXI, 104
.equ N_MINL, 112                    // and of the characters of a text
.equ N_MAXL, 120
.equ N_NPFX, 128
.equ N_NALT, 132
.equ N_NPROP, 136
.equ N_TYPES, 140                   // the types as jt_kind has them, and 1: a number may have a fraction
.equ N_BND, 144                     // 1: a number has bounds, 2: more than N_MIN, 4: less than N_MAX
.equ N_FLAGS, 148                   // NF_*
.equ N_NEED, 152                    // containers inside each other a value has at least (SB_NEVER: there is no value),
.equ N_NEEDO, 156                   // an object,
.equ N_NEEDA, 160                   // an array
.equ N_NENUM, 164
.equ N_ADDS, 168                    // what its objects say of other properties (R_*)
.equ N_NENT, 176                    // entries in N_PROPS
.equ N_BEG, 180                     // the bytes a value can begin with (bits as sb_begins has them)
.equ N_ITEMX, 184                   // what describes an item (X_*, as E_TEXT), of which N_ITEMS is made
.equ N_TODO, 192                    // while it is not filled: the next of those,
.equ N_OF, 200                      // and the schemas it is made of (X_*, 0: N_TEXT)
.equ N_SIZE, 208
.equ NF_ENUM, 4                     // N_ENUM is given
.equ NF_PROP, 8                     // there are "properties", if only none
.equ NF_OTHER, 16                   // something is said of others, if only that they may be anything
.equ SB_NEVER, 99

.equ E_NEXT, 0                      // a property or a value of enum: the next (of values: until they are in order),
.equ E_PTR, 8                       // the name behind its quotation mark, with the one that ends it; or the value;
.equ E_LEN, 16                      // both as this server writes JSON (js_copy)
.equ E_NODE, 24
.equ E_TEXT, 32                     // what describes it (X_*, the last first; 0: only "required" names it),
.equ E_BIT, 40                      // its bit; of a value: the containers inside each other
.equ E_OWN, 44                      // the node it was made for (the low half of its address)
.equ E_SIZE, 48

.equ X_NEXT, 0                      // a schema and those behind it, which hold together: they stay as they are, so
.equ X_TEXT, 8                      // several properties may have the end of a list in common
.equ X_NODE, 16                     // the node of all from here on, or 0: not made yet
.equ X_SIZE, 24

.equ Y_NEXT, 0                      // a node of several schemas that hold together:
.equ Y_SUM, 8                       // the sum of their addresses,
.equ Y_LIST, 16                     // and they (X_*)
.equ Y_SIZE, 24

.equ R_NEXT, 0                      // an object of the schema with additionalProperties or patternProperties:
.equ R_MASK, 8                      // the properties it describes itself (bits); of all others
.equ R_TEXT, 16                     // this schema holds (0: none),
.equ R_PAT, 24                      // and that of its pattern, when it has one
.equ R_FLAGS, 32                    // 1: it has patterns, 2: false
.equ R_SIZE, 40

.equ FF_TYPES, 0                    // of one object while it is put into a node: the types it names,
.equ FF_NULL, 8                     // and null with them,
.equ FF_ITEMS, 16                   // N_ITEMX when all of it is of this object: another part has added to it when it is
# not this any more,
.equ FF_TEXT, 24                    // its text,
.equ FF_MASK, 32                    // the properties it describes (bits),
.equ FF_ADDL, 40                    // what it says of others (a text, or 0),
.equ FF_PAT, 48                     // and its patternProperties: the schema of the one there is, 1: several, 0: none
.equ FF_ONCE, 56                    // 1: additionalItems was seen, 2: exclusiveMinimum: true, 4: exclusiveMaximum: true,
# 8: the first items (N_PFX) are of this object
.equ FF_SIZE, 64

.equ T_VAL, 0                       // a reading: the node of the value that comes or is read (0: an item comes),
.equ T_LIT, 8                       // 1: it is one of N_ENUM, 2: and a number,
.equ T_REF, 16                      // a name (E_*) that begins as what is there, or the place of the first such value in
# N_ENUM,
.equ T_LEN, 24                      // of which so many bytes are there (-1: a name that is none of them); or digits,
.equ T_CNT, 32                      // the characters of a text,
.equ T_NUM, 40                      // the digits of a number; in a name: all that begin so (bits); in a listed value: the
# place behind the last one that does
.equ T_FRAC, 48                     // those behind the point and 1, or 0,
.equ T_NEG, 56
.equ T_FR, 64                       // and for each open container:
.equ F_NODE, 0
.equ F_SEEN, 8                      // the properties given,
.equ F_CNT, 16                      // the items begun
.equ F_SIZE, 24
.equ T_SIZE, T_FR + JC_DEPTH*F_SIZE

.equ SB_JS, 0                       // a state: that of jc_step,
.equ SB_N, 56                       // the number of readings,
.equ SB_TH, 64                      // the readings
.equ SB_SIZE, SB_TH + SB_MAX*T_SIZE

.equ SV_M0, 0                       // of one byte: the mode of jc_step before it and behind it,
.equ SV_M1, 8
.equ SV_D0, 16                      // the open containers,
.equ SV_D1, 24
.equ SV_KEY, 32                     // whether the string is a name,
.equ SV_CNT, 40                     // and the digits of \u that are still to come
.equ SV_BEG, 48                     // where a value may begin: the bit of the byte in N_BEG, or 0
.equ SV_SIZE, 56

.section fbss,"aw",@nobits          // per request that runs, see fiber.s: each has a room of its own
.balign 8
sb_on:
    .skip 8                         // the answer has a schema
sb_cur:
    .skip 8                         // the state behind the tokens so far, and two others
sb_t1:
    .skip 8
sb_t2:
    .skip 8
sb_ptr:
    .skip 8                         // where the next node goes,
sb_end:
    .skip 8                         // and the end of the room
sb_root:
    .skip 8                         // the text of the schema
sb_top:
    .skip 8                         // its node
sb_nodes:
    .skip 8                         // the node made last
sb_sets:
    .skip 8                         // the last one made of several schemas (Y_*)
sb_any:
    .skip 8                         // the one of any value
sb_err:
    .skip 8                         // what is wrong with the schema, or 0
sb_nn:
    .skip 4                         // nodes,
sb_nf:
    .skip 4                         // texts put into them,
sb_deep:
    .skip 4                         // and how many of them are open
sb_nv:
    .skip 4                         // listed values
sb_work:
    .skip 8                         // steps (SB_WORK)
sb_todo:
    .skip 8                         // the nodes that are not filled (N_TODO)
sb_made:
    .skip 8                         // the state before the first token is there
sb_dead:
    .skip 8                         // no byte may come (there is no such state: a guard): then the answer may end
sb_asks:
    .skip 8                         // tokens asked about since the last one was taken; SB_ASKS + 1: the bytes that
sb_fs:
    .skip 32                        // may come next are here,
sb_blank:
    .skip 8                         // and 1: white space changes no reading,
sb_slots:
    .skip 8                         // the states that are kept behind one of them,
sb_nslot:
    .skip 8                         // how many there are,
sb_slot1:
    .skip 256                       // and for each byte the number of its own, from 1, or 0
sb_steps:
    .skip 8                         // steps for the tokens since then (SB_STEPS),
sb_some:
    .skip 8                         // and whether there is one that may come: one asked about, or one of these:
sb_lone:
    .skip 32                        // the bytes that are a token by themselves,
sb_known:
    .skip 8                         // once they have been looked for
sb_lim:
    .skip 8                         // containers inside each other that an answer may have (JC_DEPTH), or arguments
sa_on:
    .skip 8                         // calls are held to schemas: one of these two is there
sa_tops:
    .skip 8                         // for each tool of the grammar of calls the node of its arguments, or 0; 0: none has one
sa_pars:
    .skip 8                         // and for each parameter, where the calls are XML
sa_back:
    .skip 32                        // what sa_undo gives back
sa_raw:
    .skip 8                         // 1: the bytes for sa_byte are those of a text, not of JSON
sa_seq:
    .skip 8                         // one of them, as JSON writes it (esc_put: the listed values are written so, too)
sa_tmp:
    .skip 8                         // four states: two for sa_seq, two for sa_text
sa_at:
    .skip 8                         // the tool of the request that is looked at, from 1
sa_atp:
    .skip 8                         // its parameter, from 1; 0: all of them (JSON)
sa_down:
    .skip 8                         // how many tools (parameters) are held to their types only, for rq_types (zreq.s)
sa_dwhy:
    .skip 8                         // why the first of them is, and
sa_dat:
    .skip 8                         // its two numbers
sa_datp:
    .skip 8
sa_key:
    .skip 256                       // the name of a parameter of the request, decoded
sa_endk:
    .skip 8                         // what sa_ending says of the parameters of this tool, or -1: not asked yet

.section zcode,"ax",@progbits
.globl sb_on, sb_msgs, sb_tok, sb_take, sb_first, sb_open, sb_given, sa_begin, sa_tool, sa_at, sa_down, sa_dwhy, sa_dat, sa_datp, sa_tops, sa_byte, sa_held, sa_fresh, sa_first, sa_spent
.globl sa_on, sa_build, sa_params, sa_pars, sa_par, sa_text, sa_late, sa_step, sa_gtext, sa_gend, sg_tok, sg_take, sg_first
.globl sb_byte, sb_cur, sb_t1, sb_asks, sb_made, sb_ready, sb_full, sb_steps, sb_known // tests/schema_driver.s
.globl sb_some                      // zzcall.s

.balign 4
sb_tab:
                                    // what the names of sb_keys go to
    .long .Lk_type - sb_tab, .Lk_nullable - sb_tab, .Lk_props - sb_tab, .Lk_req - sb_tab
    .long .Lk_addl - sb_tab, .Lk_pat - sb_tab, .Lk_items - sb_tab, .Lk_pfx - sb_tab
    .long .Lk_mini - sb_tab, .Lk_maxi - sb_tab, .Lk_minl - sb_tab, .Lk_maxl - sb_tab
    .long .Lk_enum - sb_tab, .Lk_const - sb_tab, .Lk_any - sb_tab, .Lk_any - sb_tab
    .long .Lk_all - sb_tab, .Lk_ref - sb_tab, .Lk_min - sb_tab, .Lk_max - sb_tab
    .long .Lk_xmin - sb_tab, .Lk_xmax - sb_tab, .Lk_aitems - sb_tab
sb_keys:
    .asciz "type"
    .asciz "nullable"
    .asciz "properties"
    .asciz "required"
    .asciz "additionalProperties"
    .asciz "patternProperties"
sb_kitems:
    .asciz "items"
    .asciz "prefixItems"
    .asciz "minItems"
    .asciz "maxItems"
    .asciz "minLength"
    .asciz "maxLength"
    .asciz "enum"
    .asciz "const"
    .asciz "anyOf"
    .asciz "oneOf"
    .asciz "allOf"
    .asciz "$ref"
sb_kmin:
    .asciz "minimum"
sb_kmax:
    .asciz "maximum"
    .asciz "exclusiveMinimum"
    .asciz "exclusiveMaximum"
    .asciz "additionalItems"
    .byte 0
sb_types:
    .byte 64
    .asciz "string"
    .byte 2
    .asciz "object"
    .byte 4
    .asciz "array"
    .byte 9
    .asciz "number"
    .byte 8
    .asciz "integer"
    .byte 16
    .asciz "boolean"
    .byte 32
    .asciz "null"
    .byte 0
sb_kfmt:
    .asciz "response_format"
sb_kjs:
    .asciz "json_schema"
sb_kschema:
    .asciz "schema"
sb_j1:
    .asciz "{\"error\":{\"message\":\"response_format: "
sb_j0:
    .asciz "{\"error\":{\"message\":\""
sb_j2:
    .asciz "\",\"type\":\"invalid_request_error\"}}"
sb_e1:
    .asciz "a schema is an object, true or false, and what it describes a value with has the form JSON Schema gives it"
sb_e2:
    .asciz "a $ref of the schema leads nowhere (it begins with # and names a place in the schema)"
sb_e3:
    .asciz "the schema is too large, or refers to itself without an end"
sb_e4:
    .asciz "nothing fits the schema (a number with bounds has at most 15 digits here, and no exponent)"
sb_e5:
    .asciz "the schema describes one value twice in a way that is not put together here (two of anyOf and oneOf, of enum and const, or of items)"
sb_e6:
    .asciz "the schema names a type that JSON does not have"
sb_e7:
    .asciz "an object of the schema has more than 64 properties"
sb_e8:
    .asciz "the schema is not UTF-8"
sa_w1:
    .asciz "a value that may be a text and something else than null is not told apart before its end"
sa_w2:
    .asciz "the template writes the texts of a call in quotation marks"
sa_w4:
    .asciz "the schema is too large, refers to itself without an end, or finds no room behind those before it"
sa_w5:
    .asciz "nothing that may stand there fits the schema (a number with bounds has at most 15 digits here, and no exponent)"
sa_w3:
    .asciz "the schema has /param, ]]> or an escape of one of their characters in it, so a text could not be ended"
sb_never:
    .asciz "false"                  // a schema
.balign 8
sb_pow:
    .quad 1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000
    .quad 10000000000, 100000000000, 1000000000000, 10000000000000, 100000000000000, 1000000000000000
sb_ninf:
    .quad 0xfff0000000000000
sb_pinf:
    .quad 0x7ff0000000000000
sb_far:
    .double 1e15                    // bounds beyond it: more digits than are followed
sb_1e9:
    .double 1e9
sb_ten:
    .double 10.0
sb_one:
    .double 1.0
sb_1e22:
    .double 1e22
sb_begins:
    .ascii "0123456789-\"{[tfn"     // bytes a value begins with
.equ SB_BEGINS, . - sb_begins

# ---- the request ----

# From sy_msgs, in the place of js_get for "messages" (rsi = the request, rdi = the key), with the
# return address of its call on the stack: the schema of the answer first.  One that cannot be
# kept to is status 400, and chat_complete, whose five registers are on the stack, ends.
# -> rax as js_get.  Clobbers rcx, rdx, rsi, r8, r9, r10, r11.
.balign 4
sb_msgs:
    PUSH x30
    PUSH rsi
    PUSH rdi
    bl lp_begin                     // (and what the request says of logprobs: zzlogp.s)
    cbnz rax, 1f
    ldr rdi, [sp]
    ldr rsi, [sp, #16]
    bl sb_begin
1:  POP rdi
    POP rsi
    cbnz rax, 199f
    POP x30
    b js_get
199:
    add sp, sp, #16
    PUSH rax
    bl rb_reset
    LA rsi, sb_j1
    adrp t1, lp_bad
    ldr t0, [t1, :lo12:lp_bad]
    cbz t0, 2f
    LA rsi, sb_j0
2:  bl rb_cstr
    POP rsi
    bl rb_cstr
    LA rsi, sb_j2
    bl rb_cstr
    LA rdi, st_400
    bl http_reply
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The schema of the request rsi: "json_schema": {"schema": ...} in "response_format", or "schema" in it.
# -> rax = its text, or 0.  Clobbers all caller-saved registers.
sb_given:
    PUSH x30
    LA rdi, sb_kfmt
    bl js_get
    cbz rax, 8f
    PUSH rax
    mov rsi, rax
    LA rdi, sb_kjs
    bl js_get
    mov rsi, rax
    cbz rax, 1f
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 1f
    LA rdi, sb_kschema
    bl js_get
    cbnz rax, 2f
1:  ldr rsi, [sp]
    LA rdi, sb_kschema
    bl js_get
2:  add sp, sp, #16
    cbz rax, 8f
    ldrb t0w, [rax]                 // null: none
    cmp t0w, #'n'
    b.eq 8f
    POP x30
    ret
8:  mov eax, #0
    POP x30
    ret

# It is made ready for the answer, when that is to be JSON.  -> rax = 0, or what is wrong.  Clobbers all caller-saved
# registers.
sb_begin:
    PUSH x30
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbz t0, 8f
    bl sb_given
    mov rsi, rax
    cbnz rax, .Lsb_open_in
8:  mov eax, #0
    POP x30
    ret

# The schema rsi for the answers from now on -> rax = 0, or what is wrong with it.  Clobbers all caller-saved
# registers.
sb_open:
    PUSH x30
.Lsb_open_in:
    PUSH rbx
    PUSH rsi
    mov eax, #JC_DEPTH
    bl sb_clean
    ldr rsi, [sp]
    bl sb_schema
    adrp t0, sb_err
    ldr rcx, [t0, :lo12:sb_err]
    cbnz rcx, 1f
    adrp t0, sb_top
    str rax, [t0, :lo12:sb_top]
    mov t0, #1
    adrp t1, sb_on
    str t0, [t1, :lo12:sb_on]
1:  mov rax, rcx
    POP rsi
    POP rbx
    POP x30
    ret

# Room for nodes, and none yet; a value may have eax containers inside each other.  Clobbers all caller-saved registers.
sb_clean:
    PUSH x30
    adrp t0, sb_lim
    str rax, [t0, :lo12:sb_lim]
    adrp t1, sb_cur
    ldr t0, [t1, :lo12:sb_cur]
    cbnz t0, 1f
    movz edi, #0x8600
    movk edi, #0x53, lsl #16
    bl alloc
    adrp t0, sb_slots
    str rax, [t0, :lo12:sb_slots]
    add rcx, rax, #5468160          // (behind the end: for what found no room)
    add rcx, rcx, #1536
    adrp t0, sb_end
    str rcx, [t0, :lo12:sb_end]
    add rax, rax, #1277952
    add rax, rax, #1536
    adrp t0, sb_cur
    str rax, [t0, :lo12:sb_cur]
    add rcx, rax, #53248
    add rcx, rcx, #64
    adrp t0, sb_t1
    str rcx, [t0, :lo12:sb_t1]
    add rcx, rcx, #53248
    add rcx, rcx, #64
    adrp t0, sb_t2
    str rcx, [t0, :lo12:sb_t2]
1:  adrp t0, sb_cur                 // the nodes begin behind the last of the three
    ldr rax, [t0, :lo12:sb_cur]
    adrp t0, sb_t1
    ldr rcx, [t0, :lo12:sb_t1]
    cmp rcx, rax
    csel rax, rcx, rax, hi
    adrp t0, sb_t2
    ldr rcx, [t0, :lo12:sb_t2]
    cmp rcx, rax
    csel rax, rcx, rax, hi
    add rax, rax, #53248
    add rax, rax, #64
    adrp t0, sb_ptr
    str rax, [t0, :lo12:sb_ptr]
    mov eax, #0
    adrp t0, sb_on
    str rax, [t0, :lo12:sb_on]
    adrp t0, sa_on
    str rax, [t0, :lo12:sa_on]
    adrp t0, sa_tops
    str rax, [t0, :lo12:sa_tops]
    adrp t0, sa_pars
    str rax, [t0, :lo12:sa_pars]
    adrp t0, sa_at
    str rax, [t0, :lo12:sa_at]
    adrp t0, sa_atp
    str rax, [t0, :lo12:sa_atp]
    adrp t0, sa_down
    str rax, [t0, :lo12:sa_down]
    adrp t0, sb_err
    str rax, [t0, :lo12:sb_err]
    adrp t0, sb_nodes
    str rax, [t0, :lo12:sb_nodes]
    adrp t0, sb_made
    str rax, [t0, :lo12:sb_made]
    adrp t0, sb_nn
    str eax, [t0, :lo12:sb_nn]
    adrp t0, sb_nf
    str eax, [t0, :lo12:sb_nf]
    adrp t0, sb_deep
    str eax, [t0, :lo12:sb_deep]
    adrp t0, sb_nv
    str eax, [t0, :lo12:sb_nv]
    adrp t0, sb_work
    str rax, [t0, :lo12:sb_work]
    bl sb_empty                     // any value: its items and its properties are any value
    adrp t0, sb_any
    str rax, [t0, :lo12:sb_any]
    str rax, [rax, #N_ITEMS]
    str rax, [rax, #N_ADDL]
    mov t0w, #((1 << SB_BEGINS) - 1)
    str t0w, [rax, #N_BEG]
    b .Lsb_needs_in

# The schema rsi -> rax = its node, unless sb_err says what is wrong with it.  It has no nodes in common with one before
# it but sb_any.  sb_part: it is a part of the schema rdi, which "$ref" speaks of.  Clobbers all caller-saved registers.
sb_schema:
    mov rdi, rsi
sb_part:
    PUSH x30
    PUSH rbx
    PUSH rsi
    mov eax, #0
    adrp t0, sb_nodes
    str rax, [t0, :lo12:sb_nodes]
    adrp t0, sb_sets
    str rax, [t0, :lo12:sb_sets]
    adrp t0, sb_todo
    str rax, [t0, :lo12:sb_todo]
    adrp t0, sb_deep
    str eax, [t0, :lo12:sb_deep]
    adrp t0, sb_root
    str rdi, [t0, :lo12:sb_root]
    bl js_skip
    mov rdx, rax
    ldr rsi, [sp]
    sub rax, rax, rsi
    cmp rax, #262144
    b.hi 7f
    bl sb_utf8
    LA rcx, sb_e8
    cbz eax, 6f
    ldr rsi, [sp]
    bl sb_node
    mov rbx, rax
    bl sb_make
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 8f
    bl sb_needs
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 8f
    LA rcx, sb_e4
    ldr eax, [rbx, #N_NEED]
    adrp t1, sb_lim
    ldr t0, [t1, :lo12:sb_lim]
    cmp rax, t0
    b.hi 6f
    b 8f
7:  LA rcx, sb_e3
6:  adrp t0, sb_err
    str rcx, [t0, :lo12:sb_err]
8:  mov rax, rbx
    POP rsi
    POP rbx
    POP x30
    ret

# ---- the arguments of a call ----

# From jt_begin, for the rdi tools of the grammar of calls, before sa_tool for each.  Clobbers all caller-saved registers.
sa_begin:
    PUSH x30
    adrp t1, sb_on                  // (the answer has a schema of its own: then there are no calls)
    ldr t0, [t1, :lo12:sb_on]
    cbnz t0, 9f
    PUSH rdi
    mov eax, #(JC_DEPTH-1)          // an object stands around them (jt_one)
    bl sb_clean
    POP rdi
    lsl rdi, rdi, #3
    bl sb_alloc
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    adrp t0, sa_tops
    str rax, [t0, :lo12:sa_tops]
    mov t0, #1
    adrp t1, sa_on
    str t0, [t1, :lo12:sa_on]
    POP x30
    b sa_fresh
9:  POP x30
    ret

# The nodes made from here on may be given back (sa_undo): what they took is free then, but not the steps.  Both clobber rax.
sa_mark:
    adrp t0, sb_ptr
    ldr rax, [t0, :lo12:sb_ptr]
    adrp t0, sa_back
    str rax, [t0, :lo12:sa_back]
    adrp t0, sb_nn
    ldr eax, [t0, :lo12:sb_nn]
    adrp t0, sa_back+8
    str rax, [t0, :lo12:sa_back+8]
    adrp t0, sb_nf
    ldr eax, [t0, :lo12:sb_nf]
    adrp t0, sa_back+16
    str rax, [t0, :lo12:sa_back+16]
    adrp t0, sb_nv
    ldr eax, [t0, :lo12:sb_nv]
    adrp t0, sa_back+24
    str rax, [t0, :lo12:sa_back+24]
    ret
sa_undo:
    adrp t0, sb_err
    str xzr, [t0, :lo12:sb_err]
    adrp t0, sa_back
    ldr rax, [t0, :lo12:sa_back]
    adrp t0, sb_ptr
    str rax, [t0, :lo12:sb_ptr]
    adrp t0, sa_back+8
    ldr rax, [t0, :lo12:sa_back+8]
    adrp t0, sb_nn
    str eax, [t0, :lo12:sb_nn]
    adrp t0, sa_back+16
    ldr rax, [t0, :lo12:sa_back+16]
    adrp t0, sb_nf
    str eax, [t0, :lo12:sb_nf]
    adrp t0, sa_back+24
    ldr rax, [t0, :lo12:sa_back+24]
    adrp t0, sb_nv
    str eax, [t0, :lo12:sb_nv]
    ret

# May a value of the node rax begin with the byte cl?  -> eax = 1 or 0.  No answer has begun: the states are free.
# Clobbers all caller-saved registers.
sa_opens:
    PUSH x30
    PUSH rcx
    adrp t0, sb_cur
    ldr rdi, [t0, :lo12:sb_cur]
    bl sa_start
    adrp t0, sb_cur
    ldr rdi, [t0, :lo12:sb_cur]
    adrp t0, sb_t1
    ldr rsi, [t0, :lo12:sb_t1]
    POP rax
    b .Lsb_byte_in

# The arguments of the tool rdi are to fit the schema rsi (its "parameters").  One that cannot be kept to, or that no object
# fits, is no error: the grammar of calls then holds them to the names and the types, as it did before there was this.
# Clobbers all caller-saved registers.
sa_tool:
    PUSH x30
    adrp t1, sa_tops
    ldr t0, [t1, :lo12:sa_tops]
    cbnz t0, 0f
    POP x30
    ret
0:  PUSH rbx
    mov rbx, rdi
    bl sa_mark
    bl sb_schema
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 1f
    PUSH rax
    mov ecx, #'{'
    bl sa_opens
    POP rcx
    cbz eax, 1f
    adrp t0, sa_tops
    ldr rax, [t0, :lo12:sa_tops]
    str rcx, [rax, rbx, lsl #3]
    POP rbx
    POP x30
    ret
1:  POP rbx
# The tool (parameter) at hand is held to its types only: for what is in sb_err, or since nothing fits (sa_fell: for the
# text rcx).  What it took is given back.  Clobbers rax, rcx.
    POP x30
sa_fall:
    adrp t0, sb_err
    ldr rcx, [t0, :lo12:sb_err]
    LA rax, sb_e3
    cmp rcx, rax
    b.eq 1f
    cbnz rcx, sa_fell
    LA rcx, sa_w5
    b sa_fell
1:  LA rcx, sa_w4                   // (all of a request share the room)
sa_fell:
    adrp t0, sa_down
    ldr rax, [t0, :lo12:sa_down]
    adrp t1, sa_down
    ldr t0, [t1, :lo12:sa_down]
    add t0, t0, #1
    adrp t2, sa_down
    str t0, [t2, :lo12:sa_down]
    cbnz rax, sa_undo
    adrp t0, sa_dwhy
    str rcx, [t0, :lo12:sa_dwhy]
    adrp t0, sa_at
    ldr rax, [t0, :lo12:sa_at]
    adrp t0, sa_dat
    str rax, [t0, :lo12:sa_dat]
    adrp t0, sa_atp
    ldr rax, [t0, :lo12:sa_atp]
    adrp t0, sa_datp
    str rax, [t0, :lo12:sa_datp]
    b sa_undo

# The state rdi before a value of the node rax.  Clobbers rcx.
sa_start:
    PUSH rdi
    PUSH rax
    mov ecx, #((SB_TH+T_FR)/8)
    mov eax, #0
    REP_STOSQ
    POP rax
    POP rdi
    mov t0, #1
    str t0, [rdi]
    mov t0, #1
    str t0, [rdi, #SB_N]
    str rax, [rdi, #(SB_TH+T_VAL)]
    ret

# A state that is neither rdi nor that of tg_st -> rsi.  Clobbers rcx.
sa_place:
    adrp t0, tg_st+TS_SB
    ldr rcx, [t0, :lo12:tg_st+TS_SB]
    adrp t0, sb_cur
    ldr rsi, [t0, :lo12:sb_cur]
    cmp rsi, rdi
    b.eq 1f
    cmp rsi, rcx
    b.ne 9f
1:  adrp t0, sb_t1
    ldr rsi, [t0, :lo12:sb_t1]
    cmp rsi, rdi
    b.eq 2f
    cmp rsi, rcx
    b.ne 9f
2:  adrp t0, sb_t2
    ldr rsi, [t0, :lo12:sb_t2]
9:  ret

# May the byte al come in the arguments, for the reader of calls r8 (tg_st, or a copy of it)?  rdx = their node: it is the first, else 0.
# -> eax = 1 or 0.  The state behind it never takes the place of the one of tg_st, so a copy that is thrown away leaves
# nothing.  Thousands of tokens begin with the same byte: the state behind that one is kept (sb_slots), as in sb_tok.
# Keeps rbx, r8, r9, r11, r12.  Clobbers all other caller-saved registers but xmm0 and xmm1.
sa_byte:
    PUSH x30
    PUSH r8
    PUSH r9
    PUSH r11
    PUSH rax
    cbz rdx, 1f
    mov edi, #0
    bl sa_place
    str rsi, [r8, #TS_SB]
    mov rdi, rsi
    mov rax, rdx
    bl sa_start
1:  ldr rdi, [r8, #TS_SB]
    LA rcx, tg_tmp                  // the first byte of a token that is asked about?
    cmp r8, rcx
    b.ne 3f
    adrp t1, tg_st+TS_SB
    ldr t0, [t1, :lo12:tg_st+TS_SB]
    cmp rdi, t0
    b.ne 3f
    ldrb eax, [sp]
    LA rcx, sb_slot1
    ldrb ecx, [rcx, rax]
    mov eax, #1
    cbnz ecx, 2f
    adrp t0, sb_nslot
    ldr rsi, [t0, :lo12:sb_nslot]
    cmp rsi, #SB_SLOTS
    b.hs 3f
    mov t0, #SB_SIZE
    mul rsi, rsi, t0
    adrp t1, sb_slots
    ldr t0, [t1, :lo12:sb_slots]
    add rsi, rsi, t0
    str rsi, [r8, #TS_SB]
    ldr rax, [sp]
    bl sa_put
    cbz eax, 4f
    adrp t0, sb_nslot
    ldr rdx, [t0, :lo12:sb_nslot]
    add rdx, rdx, #1
    adrp t0, sb_nslot
    str rdx, [t0, :lo12:sb_nslot]
    ldrb esi, [sp]
    LA rcx, sb_slot1
    strb edx, [rcx, rsi]
    b 4f
2:  sub ecx, ecx, #1
    mov t0, #SB_SIZE
    mul rcx, rcx, t0
    adrp t1, sb_slots
    ldr t0, [t1, :lo12:sb_slots]
    add rcx, rcx, t0
    str rcx, [r8, #TS_SB]
    b 4f
3:  bl sa_place
    str rsi, [r8, #TS_SB]
    ldr rax, [sp]
    bl sa_put
4:  add sp, sp, #16
    POP r11
    POP r9
    POP r8
    POP x30
    ret

# A token was chosen, or a request begins: nothing is known of the place behind it.  Clobbers rax, rcx, rdi.
sa_fresh:
    LA rdi, sb_slot1
    mov ecx, #32
    mov eax, #0
    REP_STOSQ
    adrp t0, sb_nslot
    str rax, [t0, :lo12:sb_nslot]
    adrp t0, sb_steps
    str rax, [t0, :lo12:sb_steps]
    adrp t0, sb_some
    str rax, [t0, :lo12:sb_some]
    ret

# Is what the tool of the reader r8 gets held to its schema?  -> ZF clear: yes, rcx = its node.  Clobbers rax.
sa_held:
    adrp t0, sa_tops
    ldr rcx, [t0, :lo12:sa_tops]
    cbz rcx, 9f
    ldr rax, [r8, #TS_TOOL]
    ldr rcx, [rcx, rax, lsl #3]
9:  cmp rcx, #0
    ret

# Behind jt_first: tg_fs has the bytes that may come next, and nobody has asked about a token yet.  Clobbers all
# caller-saved registers.
sa_first:
    PUSH x30
.Lsa_first_in:
    adrp t1, sa_on
    ldr t0, [t1, :lo12:sa_on]
    cbz t0, 9f
    bl sb_alone
    bl sa_fresh
    LA rsi, sb_lone
    LA rdi, tg_fs
    mov eax, #0
    mov edx, #4
1:  add t0, rsi, rdx, lsl #3
    ldr rcx, [t0, #-8]
    add t1, rdi, rdx, lsl #3
    ldr t0, [t1, #-8]
    and rcx, rcx, t0
    orr rax, rax, rcx
    subs edx, edx, #1
    b.ne 1b
    adrp t0, sb_some
    str rax, [t0, :lo12:sb_some]
9:  POP x30
    ret

# Before jt_tok or tg_tok looks at the token edi: was too much done for this place, and is it one that is passed over then
# (sb_tok)?  -> ZF clear: yes.  Keeps rdi.  Clobbers all other caller-saved registers but xmm0 and xmm1.
sa_spent:
    PUSH x30
    mov eax, #0
    adrp t1, sa_on
    ldr t0, [t1, :lo12:sa_on]
    cbz t0, 9f
    adrp t1, sb_steps
    ldr t0, [t1, :lo12:sb_steps]
    mov t2, #SB_STEPS
    cmp t0, t2
    b.lo 9f
    adrp t1, sb_some
    ldr t0, [t1, :lo12:sb_some]
    cbz t0, 9f
    mov ecx, edi
    adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rcx, t0
    b.hs 9f
    PUSH rdi
    bl tok_piece
    POP rdi
    mov eax, #0
    cmp rdx, #1
    b.ls 9f
    add eax, eax, #1
9:  cmp eax, #0
    POP x30
    ret

# ---- the values of calls in XML ----
#
# There each parameter stands by itself: a value that is JSON as it is, a text without quotation marks and up to what
# ends the parameter.  So each has its own node (sa_pars), and what is around them, which are given and which must be, is
# the matter of the reader (tg_byte in gen.s, xc_one in zzxcall.s).  The bytes of a text are asked about as JSON would write
# them.  Those with which the end may begin are held back until it is clear whether they are text: so long, one of the two must
# be possible.

# In chat.s, in the place of its call of tg_build: and the calls of the big model, which are XML.
# Clobbers all caller-saved registers.
sa_build:
    PUSH x30
    adrp t0, sa_on
    str xzr, [t0, :lo12:sa_on]
    adrp t0, sa_tops
    str xzr, [t0, :lo12:sa_tops]
    adrp t0, sa_pars
    str xzr, [t0, :lo12:sa_pars]
    adrp t0, sb_on                  // (that of the request before: sy_msgs comes behind this)
    str xzr, [t0, :lo12:sb_on]
    bl tg_build
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, sa_none
# The parameters of the tools in the table of the grammar: which are held to their schemas.  Clobbers all caller-saved registers.
    b .Lsa_params_in
sa_params:
    PUSH x30
.Lsa_params_in:
    adrp t1, tg_on
    ldr t0, [t1, :lo12:tg_on]
    cbz t0, sa_none
    adrp t1, sb_on
    ldr t0, [t1, :lo12:sb_on]
    cbnz t0, sa_none
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov eax, #(JC_DEPTH-1)          // (xc_one has an object around the value)
    bl sb_clean
    adrp t0, tg_np
    ldr rdi, [t0, :lo12:tg_np]
    lsl rdi, rdi, #3
    bl sb_alloc
    adrp t0, sa_pars
    str rax, [t0, :lo12:sa_pars]
    movz edi, #0x4100
    movk edi, #0x3, lsl #16
    bl sb_alloc
    adrp t0, sa_tmp
    str rax, [t0, :lo12:sa_tmp]
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbz t0, 1f
    adrp t0, sa_pars
    str xzr, [t0, :lo12:sa_pars]
    b 9f
1:  mov t0, #1
    adrp t1, sa_on
    str t0, [t1, :lo12:sa_on]
    bl sa_fresh
    adrp t0, tg_tab                 // rbx = a tool of the table, r13 = the end of them
    ldr rbx, [t0, :lo12:tg_tab]
    adrp t0, tg_nt
    ldr r13, [t0, :lo12:tg_nt]
    lsl r13, r13, #5
    add r13, r13, rbx
    mov r14d, #0                    // they are those of the request in their order, without those tg_build left out: what has
    adrp t1, tc_force               // no name, and what is not the function of tool_choice (r14), as it is written there
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, #2
    b.ne 1f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tool_choice
    bl js_get
    mov rsi, rax
    LA rdi, k_function
    bl js_get
    mov rsi, rax
    LA rdi, k_name
    bl js_get
    mov r14, rax
1:  adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    mov r12, rax                    // r12 = one of the request
2:  cbz r12, 9f
    cmp rbx, r13
    b.hs 9f
    adrp t1, sa_at
    ldr t0, [t1, :lo12:sa_at]
    add t0, t0, #1
    adrp t2, sa_at
    str t0, [t2, :lo12:sa_at]
    mov rsi, r12
    LA rdi, k_function
    bl js_get
    mov rbp, rax                    // rbp = the function
    cmp rax, #0
    csel rbp, r12, rbp, eq
    mov rsi, rbp
    LA rdi, k_name
    bl js_get
    cbz rax, 4f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 4f
    cbz r14, 3f
    mov r15, rax
    mov rsi, rax
    bl str_end
    sub rax, rax, r15
    mov ecx, #0
21: ldrb t0w, [r15, rcx]
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    ldrb t1w, [r14, rcx]
    cmp t0w, t1w
    b.ne 4f
    add rcx, rcx, #1
    cmp rcx, rax
    b.lo 21b
3:  bl sa_each
    add rbx, rbx, #32
4:  mov rsi, r12
    bl js_next
    mov r12, rax
    b 2b
9:  bl rq_types
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
sa_none:
    POP x30
    ret

# The parameters of the tool rbx of the table, the function rbp of the request.  Clobbers all caller-saved registers.
sa_each:
    PUSH x30
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rsi, rbp
    LA rdi, k_parameters
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 9f
    mov r14, rax                    // r14 = the schema they are parts of
    mov rsi, rax
    LA rdi, k_properties
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 9f
    mov r13, rax
    mov t0, #-1
    adrp t1, sa_endk
    str t0, [t1, :lo12:sa_endk]
    sub sp, sp, #1024               // for each parameter of the table its schema, and behind those its place in the request, from 1:
    mov rdi, sp                     // no tool in the table has more
    mov ecx, #64
    mov eax, #0
    REP_STOSQ
    mov rsi, r13
    bl js_obj_first
    mov r13, rax                    // r13 = one of the request, r12 = its place there: the same as in the table,
    mov r12d, #0
1:  cbz r13, 5f
    mov r15, r12
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #10
    b.lo 4f
    mov rsi, r13                    // but where jt_once has made one of those with the same name: then the last of them holds,
    LA rdi, sa_key                  // as its types do.  (A name is at most 247 bytes, or tg_nofit was there)
    bl js_str
    LA rdx, sa_key
    sub rdi, rdi, rdx
    mov r8, rdi                     // r8 = its bytes
    ldr r9d, [rbx, #8]
    lsl r9, r9, #4
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add r9, r9, t0
    add r9, r9, #8192
    mov r15d, #0
2:  ldr t0w, [rbx, #12]
    cmp r15d, t0w
    b.hs 4f
    ldr t0w, [r9, #4]
    cmp r8d, t0w
    b.ne 3f
    mov ecx, r8d
    cbz ecx, 4f
    ldr esi, [r9]
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rsi, rsi, t0
    add rsi, rsi, #40960
    LA rdi, sa_key
    REPE_CMPSB
    b.eq 4f
3:  add r9, r9, #16
    add r15, r15, #1
    b 2b
4:  mov rsi, r13
    bl js_obj_val
    ldr t0w, [rbx, #12]
    cmp r15d, t0w
    b.hs 41f
    str rax, [sp, r15, lsl #3]
    add rcx, r12, #1
    add t0, sp, r15, lsl #3
    str rcx, [t0, #(64*8)]
41: mov rsi, rax
    bl js_obj_next
    mov r13, rax
    add r12, r12, #1
    b 1b
5:  mov r12d, #0
6:  ldr t0w, [rbx, #12]
    cmp r12d, t0w
    b.hs 8f
    ldr rsi, [sp, r12, lsl #3]
    cbz rsi, 7f
    add t0, sp, r12, lsl #3
    ldr rax, [t0, #(64*8)]
    adrp t0, sa_atp
    str rax, [t0, :lo12:sa_atp]
    ldr r15d, [rbx, #8]
    add r15, r15, r12
    lsl r15, r15, #4
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add r15, r15, t0
    add r15, r15, #8192
    bl sa_one
7:  add r12, r12, #1
    b 6b
8:  add sp, sp, #1024
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP x30
    ret

# The parameter r15 of the table has the schema rsi, a part of r14.  Is it held to that, its types in the table are those that a
# value of it can have; else they stay as they were.  Clobbers all caller-saved registers.
sa_one:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov rbx, rsi                    // rbx = the schema
    mov r13, r15
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    sub r13, r13, t0
    sub r13, r13, #8192
    lsr r13, r13, #1
    adrp t1, sa_pars                // r13 = the place of its node
    ldr t0, [t1, :lo12:sa_pars]
    add r13, r13, t0
    str xzr, [r13]
    bl sa_simple
    cbnz eax, 9f
    bl sa_mark
    mov rsi, rbx
    mov rdi, r14
    bl sb_part
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 8f
    mov r12, rax                    // r12 = its node
    ldr ecx, [rax, #N_BEG]          // the types: by the bytes that a value begins with
    mov ebx, #0
    LA rsi, sa_kinds
    LA rdx, sb_begins
1:  tbz ecx, #0, 2f
    ldrb eax, [rsi]
    orr ebx, ebx, eax
2:  add rsi, rsi, #1
    lsr ecx, ecx, #1
    cmp ecx, #0
    b.ne 1b
    cbz ebx, 8f
    tbz ebx, #6, 7f
    mov eax, ebx                    // a text, or a text and null
    LA rcx, sa_w1
    ands eax, eax, #0xffffff9f
    b.ne 81f                        // which of the types a text has is not known before its end
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #3
    b.ne 4f
    LA rcx, sa_w2
    adrp t1, mt_kind                // (it may have quotation marks there: dh_type)
    ldr t0, [t1, :lo12:mt_kind]
    cmp t0, #1
    b.eq 81f
4:  adrp t0, sa_endk                // (once for a tool: its schema may be long, and its parameters many)
    ldr rax, [t0, :lo12:sa_endk]
    tbz rax, #63, 5f
    mov rsi, r14
    bl sa_ending
    adrp t0, sa_endk
    str rax, [t0, :lo12:sa_endk]
5:  LA rcx, sa_w3
    cbnz eax, 81f
    mov rax, r12
    mov ecx, #'"'
    bl sa_opens
    cbz eax, 8f
7:  str r12, [r13]
    str ebx, [r15, #8]
    b 9f
8:  bl sa_fall
    b 9f
81: bl sa_fell
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Does the schema rsi say nothing but one or more types of JSON, of which none is a whole number, or nothing at all?  Then the
# reader holds a value to all of it, and faster.  -> eax = 1 or 0.  Clobbers all caller-saved registers.
sa_simple:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov eax, #1
    ldrb t0w, [rsi]                 // (true)
    cmp t0w, #'t'
    b.eq 9f
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 8f
    bl js_obj_first
    mov rbx, rax
1:  mov eax, #1
    cbz rbx, 9f
    LA r12, sa_words
2:  mov rsi, rbx
    mov rdi, r12
    bl js_is_str
    b.eq 4f
3:  add r12, r12, #1                // the next word
    ldrb t0w, [r12, #-1]
    cbnz t0w, 3b
    ldrb t0w, [r12]
    cbnz t0w, 2b
8:  mov eax, #0
    adrp t0, sb_err                 // (sb_type's: sb_part will find it)
    str rax, [t0, :lo12:sb_err]
    b 9f
4:  mov rsi, rbx
    bl js_obj_val
    LA rcx, sa_words
    cmp r12, rcx
    b.ne 6f
    PUSH rax                        // "type"
    mov rsi, rax
    bl js_skip
    mov rdx, rax
    ldr rsi, [sp]
    LA rdi, sa_whole
    bl mem_find
    mov rcx, rax
    POP rax
    cbnz rcx, 8b
    mov rsi, rax
    ldrb t0w, [rax]
    cmp t0w, #'['
    b.eq 5f
    bl sb_type
    cbz eax, 8b
    b 53f
5:  bl js_first                     // a list of them
    cbz rax, 8b
    mov r12, rax
51: mov rsi, r12
    bl sb_type
    cbz eax, 8b
    mov rsi, r12
    bl js_next
    mov r12, rax
    cbnz rax, 51b
53: mov rsi, rbx
    bl js_obj_val
6:  mov rsi, rax
    bl js_obj_next
    mov rbx, rax
    b 1b
9:  POP r12
    POP rbx
    POP x30
    ret

# May a text that the schema rsi asks for have in it what ends a parameter?  Then none could be written that fits.  -> eax = 0: no.
# (An escape could hide it: one of any of these characters is taken for that.)  Clobbers all caller-saved registers.
sa_ending:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rsi
    bl js_skip
    mov rbx, rax
    LA r13, sa_endw
1:  mov rdi, r13
    mov rsi, r12
    mov rdx, rbx
    bl mem_find
    cmp rax, #0
    mov eax, #1
    b.ne 9f
2:  add r13, r13, #1                // the next of them
    ldrb t0w, [r13, #-1]
    cbnz t0w, 2b
    mov eax, #0
    ldrb t0w, [r13]
    cmp t0w, eax
    b.ne 1b
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

sa_kinds:
    .byte 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 64, 2, 4, 16, 16, 32 // for each of sb_begins its type (schema_type)
sa_words:
    .asciz "type"                   // (the first)
    .asciz "description"
    .asciz "title"
    .asciz "default"
    .asciz "examples"
    .asciz "example"
    .asciz "deprecated"
    .asciz "$comment"
    .byte 0
sa_whole:
    .asciz "integer"
sa_endw:
    .asciz "/param"
    .asciz "]]>"                    // (MiniCPM5's, in <![CDATA[)
    .asciz "\\u005"
    .asciz "\\u003"
    .asciz "\\u002f"
    .asciz "\\u002F"
    .asciz "\\u0070"
    .asciz "\\u0061"
    .asciz "\\u0072"
    .asciz "\\u006d"
    .asciz "\\u006D"
    .byte 0

# The value of the parameter rax of the table comes, for the reader r8.  -> r10 = tg_tab.  Keeps rax, rbx, r8, r9, r11, r12.
# Clobbers all other caller-saved registers.
.balign 4
sa_par:
    PUSH x30
    PUSH rax
    str xzr, [r8, #TS_NODE]
    adrp t0, sa_pars
    ldr rcx, [t0, :lo12:sa_pars]
    cbz rcx, 9f
    ldr rdx, [rcx, rax, lsl #3]
    cbz rdx, 9f
    str rdx, [r8, #TS_NODE]
    lsl rax, rax, #4
    adrp t1, tg_tab
    ldr t0, [t1, :lo12:tg_tab]
    add rax, rax, t0
    ldr ecx, [rax, #(TG_POFF+8)]
    tbz ecx, #6, 9f                 // (JSON: its first byte is not there yet)
    mov rax, #-1
    mov esi, #0
    tst ecx, #32
    csel rax, rsi, rax, ne
    str rax, [r8, #TS_NUL]
    mov t0w, #'"'
    bfi rax, t0, #0, #8
    bl sa_byte
9:  POP rax
    adrp t0, tg_tab
    ldr r10, [t0, :lo12:tg_tab]
    POP x30
    ret

# The state rdi takes the byte al, as sb_byte -> rsi, eax; with sa_raw the byte is one of a text.  Keeps rbx, r12 to r15 and
# clobbers all other registers but xmm0 and xmm1, as sb_byte does.
sa_put:
    PUSH x30
    adrp t1, sa_raw
    ldr t0, [t1, :lo12:sa_raw]
    cbz t0, .Lsb_byte_in
    uxtb t0w, eax
    cmp t0w, #'"'
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #'\\'
    b.eq 1f
    uxtb t0w, eax
    cmp t0w, #' '
    b.hs .Lsb_byte_in
1:  PUSH rdi
    PUSH rsi
    LA rdi, sa_seq
    bl esc_put
    LA rcx, sa_seq
    sub rdi, rdi, rcx
    mov rcx, rdi
    POP rsi
    POP rdi
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    mov r14, rsi                    // r14 = where the last state goes,
    mov r13, rcx                    // r13 = how many are left,
    LA r12, sa_seq
    adrp t0, sa_tmp                 // rbx = where this one goes, unless it is the last
    ldr rbx, [t0, :lo12:sa_tmp]
3:  mov rsi, rbx
    cmp r13, #1
    csel rsi, r14, rsi, eq
    ldrb eax, [r12]
    PUSH rsi
    bl sb_byte
    POP rdi                         // the state for the next
    cbz eax, 4f
    add r12, r12, #1
    adrp t0, sa_tmp                 // the other one of the two
    ldr rax, [t0, :lo12:sa_tmp]
    add rcx, rax, #53248
    add rcx, rcx, #64
    cmp rbx, rax
    mov rbx, rax
    csel rbx, rcx, rbx, eq
    subs r13, r13, #1
    b.ne 3b
    mov eax, #1
4:  POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# May the text r8 is in end here?  -> eax = 1 or 0.  Keeps r8, r9, r11.  Clobbers all other caller-saved registers.
sa_ends:
    PUSH x30
    mov eax, #1
    ldr t0, [r8, #TS_NUL]
    cmp t0, #4
    b.eq 9f
    ldr rdi, [r8, #TS_SB]
    mov eax, #0
    cbz rdi, 9f
    PUSH r8
    PUSH r9
    PUSH r11
    adrp t0, sa_tmp
    ldr rsi, [t0, :lo12:sa_tmp]
    add rsi, rsi, #106496
    add rsi, rsi, #128
    mov eax, #'"'
    bl sb_byte
    POP r11
    POP r9
    POP r8
9:  POP x30
    ret

# The reader r8 gets the byte al of a text.  Keeps rbx, r8, r9, r11, r12.  Clobbers all other caller-saved registers.
sa_char:
    PUSH x30
    ldr rcx, [r8, #TS_NUL]
    tbnz rcx, #63, 2f
    cmp ecx, #4                     // one more than "null"
    b.hs 3f
    movz edx, #0x756e               // "null"
    movk edx, #0x6c6c, lsl #16
    add esi, ecx, #1
    lsl ecx, ecx, #3
    lsr edx, edx, ecx               // its byte rcx
    mov ecx, esi
    uxtb t0w, eax
    uxtb t1w, edx
    cmp t0w, t1w
    b.eq 1f
3:  mov rcx, #-1
1:  str rcx, [r8, #TS_NUL]
2:  ldr t0, [r8, #TS_SB]
    cbz t0, 9f
    mov edx, #0
    bl sa_byte
    cbnz eax, 9f
    str xzr, [r8, #TS_SB]           // only "null" is left, or nothing
9:  POP x30
    ret

# May the byte r11 come in the text the reader r8 is in, which rdx ends and of whose end TS_VPOS bytes are there?  -> eax = 1 or 0.
# TS_VPOS stays.  Keeps rbx, r8, r9, r11, r12.  Clobbers all other caller-saved registers.
sa_text:
    PUSH x30
    mov eax, #1
    ldr t0, [r8, #TS_NODE]
    cbnz t0, 1f
    POP x30
    ret
1:  PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov rbx, rdx                    // rbx = what ends it,
    ldr r12, [r8, #TS_VPOS]         // r12 = how much of it is there,
    adrp t0, sa_raw
    str rax, [t0, :lo12:sa_raw]
    uxtb t0w, r11d
    ldrb t1w, [rbx, r12]
    cmp t0w, t1w
    b.ne 2f
    add r13, r12, #1                // r13 = and with this byte
    ldrb t0w, [rbx, r13]
    cbnz t0w, 5f
    bl sa_ends
    b 8f
2:  uxtb t0w, r11d                  // "]]" and one more: the first is text
    cmp t0w, #']'
    b.ne 21f
    cmp r12, #2
    b.ne 21f
    uxtb t0w, r11d
    ldrb t1w, [rbx]
    cmp t0w, t1w
    b.ne 21f
    bfi rax, r11, #0, #8
    bl sa_char
    mov r13, r12
    b 5f
21: mov r14d, #0                    // what was held back is text
3:  cmp r14, r12
    b.hs 4f
    ldrb t0w, [rbx, r14]
    bfi rax, t0, #0, #8
    bl sa_char
    add r14, r14, #1
    b 3b
4:  mov r13d, #1
    uxtb t0w, r11d
    ldrb t1w, [rbx]
    cmp t0w, t1w
    b.eq 5f                         // (of what ends it only "]]" can begin again inside itself: see 21)
    bfi rax, r11, #0, #8
    bl sa_char
    mov eax, #0                     // a text that can go on can come to its end
    ldr t0, [r8, #TS_NUL]
    tbz t0, #63, 45f
    ldr t0, [r8, #TS_SB]
    cbz t0, 8f
45: mov eax, #1
    b 8f

5:  bl sa_ends                      // r13 bytes are held back: it may end here,
    cbnz eax, 8f
    mov ecx, #3                     // or not yet: then "</param" and "]]>" do not come.  A model that writes them wants to
    ldrb t0w, [rbx]                 // end it, and would go on behind them as if it had.  No listed value has them (sa_ending).
    bfi rdx, t0, #0, #8
    uxtb t0w, edx
    cmp t0w, #']'
    b.eq 51f
    mov ecx, #7
    uxtb t0w, edx
    cmp t0w, #'<'
    b.eq 51f
    add ecx, ecx, #1                // (a line feed in front)
51: cmp r13, rcx
    b.hs 8f
    ldr rdi, [r8, #TS_SB]           // or they may be text
    cbz rdi, 8f
    PUSH r8
    PUSH r9
    PUSH r11
    adrp t0, sa_tmp
    ldr r14, [t0, :lo12:sa_tmp]
    add r14, r14, #106496
    add r14, r14, #128
    add r15, r14, #53248
    add r15, r15, #64
6:  ldrb t0w, [rbx]
    bfi rax, t0, #0, #8
    mov rsi, r14
    bl sa_put
    cbz eax, 7f
    mov rdi, r14
    mov r14, r15
    mov r15, rdi
    add rbx, rbx, #1
    subs r13, r13, #1
    b.eq 7f
    cmp r13, #1
    b.ne 6b
    ldrb t0w, [rbx]
    cmp t0w, #']'
    b.ne 6b
    mov eax, #'"'                   // of "]]" the first may be text and the second begin the end: one more ] comes then
    adrp t0, sa_tmp
    ldr rsi, [t0, :lo12:sa_tmp]
    bl sb_byte
    mov rdi, r15
    cbz eax, 6b
7:  POP r11
    POP r9
    POP r8
8:  adrp t0, sa_raw
    str xzr, [t0, :lo12:sa_raw]
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The text r8 is in begins with rax bytes of rdx, which were held back.  Keeps rbx, r8, r9, r11, r12.  Clobbers all other
# caller-saved registers.
sa_late:
    PUSH x30
    ldr t0, [r8, #TS_NODE]
    cbz t0, 9f
    PUSH rbx
    PUSH r12
    mov rbx, rdx
    add r12, rdx, rax
    mov t0, #1
    adrp t1, sa_raw
    str t0, [t1, :lo12:sa_raw]
1:  ldrb t0w, [rbx]
    bfi rax, t0, #0, #8
    bl sa_char
    add rbx, rbx, #1
    cmp rbx, r12
    b.lo 1b
    adrp t0, sa_raw
    str xzr, [t0, :lo12:sa_raw]
    POP r12
    POP rbx
9:  POP x30
    ret

# The same for tg_byte (gen.s) -> carry set: no; rcx = TS_VPOS, rdx = what ends the text.  Keeps what sa_text keeps.
# Clobbers rax, rcx, rdx, rsi, rdi, r10.
sa_gtext:
    PUSH x30
    LA rdx, tg_vend
    bl sa_text
    LA rdx, tg_vend
    ldr rcx, [r8, #TS_VPOS]
    cmp eax, #1
    POP x30
    ret

# In the place of jc_step for a value that is JSON: r8 = the reader's reader of JSON (TS_JS), al = the byte.  -> carry set
# when it cannot come.  Keeps r8, r9, r11, r12, rbx.
sa_step:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r11
    ldr rbx, [r8]                   // rbx = where it was, r12 = how deep,
    ldr r12, [r8, #16]
    uxtb r13d, eax                  // r13 = the byte
    bl jc_step
    mov eax, #0
    b.lo 9f
    mov eax, #1
    sub r8, r8, #88
    ldr rdx, [r8, #TS_NODE]
    cbz rdx, 8f
    mov ecx, #0                     // rcx = how deep the value itself is
    ldr t0, [r8]
    cmp t0, #27
    b.ne 1f
    add ecx, ecx, #1
1:  cmp r12, rcx
    b.lo 8f
    b.hi 5f
    cmp rbx, #1
    b.ne 2f
    uxtb t0w, r13d                  // white space before it is none of the value
    cmp t0w, #' '
    b.ls 8f
    b 6f
2:  cmp rbx, #6                     // nor what is behind it
    b.eq 8f
    cmp rbx, #20
    b.eq 8f
    sub rcx, rbx, #11               // a number: goes it on?
    cmp rcx, #7
    b.hi 5f
    sub ecx, r13d, #48
    cmp ecx, #9
    b.ls 5f
    uxtb t0w, r13d
    cmp t0w, #'.'
    b.eq 5f
    uxtb t0w, r13d
    cmp t0w, #'+'
    b.eq 5f
    uxtb t0w, r13d
    cmp t0w, #'-'
    b.eq 5f
    mov ecx, r13d
    orr ecx, ecx, #0x20
    cmp ecx, #'e'
    b.eq 5f
    bl sa_whole_n
    b 8f
5:  mov edx, #0
6:  bfi rax, r13, #0, #8
    bl sa_byte
8:  add r8, r8, #TS_JS
9:  POP r11
    POP r13
    POP r12
    POP rbx
    cmp eax, #1
    POP x30
    ret

# Is the number the reader r8 has read one that fits?  -> eax = 1 or 0.  Keeps r8, r9, r11.  Clobbers all other caller-saved registers.
sa_whole_n:
    PUSH x30
    PUSH r8
    PUSH r9
    PUSH r11
    ldr rsi, [r8, #TS_SB]
    bl sb_fullat
    POP r11
    POP r9
    POP r8
    POP x30
    ret

# In tg_byte: a number ended before the byte r11 -> r11 as it is, or when the number does not fit a byte that cannot come.  Keeps rbx, r8, r9, r12.
# Clobbers all other caller-saved registers.
sa_gend:
    PUSH x30
    mov t0, #8
    str t0, [r8]
    ldr t0, [r8, #TS_NODE]
    cbz t0, 9f
    bl sa_whole_n
    cbnz eax, 9f
    mov r11d, #1
9:  POP x30
    ret

# tg_tok, tg_take and tg_first for values that are held to a schema (as jt_tok, jt_take and jt_first have it).  They clobber
# all caller-saved registers but xmm0 and xmm1.  sg_tok: -> eax = 1: it may come.
sg_tok:
    PUSH x30
    bl sa_spent
    b.ne 1f
    bl tg_tok
    adrp t1, sb_some
    ldr t0, [t1, :lo12:sb_some]
    orr t0, t0, rax
    adrp t2, sb_some
    str t0, [t2, :lo12:sb_some]
    POP x30
    ret
1:  mov eax, #0
    POP x30
    ret
# tg_take.  Clobbers all caller-saved registers.
sg_take:
    PUSH x30
    PUSH rdi
    bl sa_fresh
    POP rdi
    POP x30
    b tg_take
# tg_first.  Clobbers all caller-saved registers.
sg_first:
    PUSH x30
    bl tg_first
    adrp t1, tg_st+TS_NODE
    ldr t0, [t1, :lo12:tg_st+TS_NODE]
    cbz t0, 9f
    adrp t0, tg_st+TS_ST
    ldr rax, [t0, :lo12:tg_st+TS_ST]
    cmp rax, #6
    b.eq .Lsa_first_in
    cmp rax, #7
    b.eq .Lsa_first_in
9:  POP x30
    ret

# Are the bytes from rsi to rdx UTF-8, as jc_step reads it in a string?  (One it does not take could never be
# written.)  -> eax = 1 or 0.  Clobbers rcx, rsi.
sb_utf8:
1:  cmp rsi, rdx
    b.hs 8f
    ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #0x80
    b.lo 1b
    mov ecx, #0                     // the bytes behind it, less one
    cmp eax, #0xc2
    b.lo 9f
    cmp eax, #0xf4
    b.hi 9f
    cmp eax, #0xe0
    b.lo 2f
    add ecx, ecx, #1
    cmp eax, #0xf0
    b.lo 2f
    add ecx, ecx, #1
2:  ldrb eax, [rsi]                 // (behind the last there is one: the schema is not all of the request)
    and eax, eax, #0xc0
    cmp eax, #0x80
    b.ne 9f
    add rsi, rsi, #1
    subs ecx, ecx, #1
    b.pl 2b
    b 1b
8:  mov eax, #1
    ret
9:  mov eax, #0
    ret

# rdx steps were made: too many of them, by a schema that names the same places again and again, are an error,
# since nobody else is served meanwhile.  Clobbers rcx.
sb_spend:
    adrp t1, sb_work
    ldr t0, [t1, :lo12:sb_work]
    add t0, t0, rdx
    adrp t2, sb_work
    str t0, [t2, :lo12:sb_work]
    adrp t1, sb_work
    ldr t0, [t1, :lo12:sb_work]
    mov t2, #SB_WORK
    cmp t0, t2
    b.ls 1f
    LA rcx, sb_e3
    b sb_wrong
1:  ret

# ---- the nodes ----

# rcx = what is wrong: the first is kept.  Clobbers nothing else.
sb_wrong:
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 1f
    adrp t0, sb_err
    str rcx, [t0, :lo12:sb_err]
1:  ret

# rdi bytes, all 0 -> rax.  Without room rax = 4096 bytes that are nobody's, and sb_err is set.
# Clobbers rcx, rdi.
sb_alloc:
    PUSH x30
    add rdi, rdi, #7
    and rdi, rdi, #0xfffffffffffffff8
    adrp t0, sb_end
    ldr rcx, [t0, :lo12:sb_end]
    adrp t1, sb_ptr
    ldr t0, [t1, :lo12:sb_ptr]
    sub rcx, rcx, t0
    cmp rdi, rcx
    b.hi 2f
    mov rcx, rdi
    adrp t0, sb_ptr
    ldr rdi, [t0, :lo12:sb_ptr]
    PUSH rdi
    adrp t1, sb_ptr
    ldr t0, [t1, :lo12:sb_ptr]
    add t0, t0, rcx
    adrp t2, sb_ptr
    str t0, [t2, :lo12:sb_ptr]
    mov eax, #0
    REP_STOSB
    POP rax
    POP x30
    ret
2:  LA rcx, sb_e3
    bl sb_wrong
    adrp t0, sb_end
    ldr rax, [t0, :lo12:sb_end]
    POP x30
    ret

# Is there room for rdx bytes? -> eax = 1, or 0 and sb_err.  Clobbers rcx.
sb_space:
    PUSH x30
    adrp t0, sb_end
    ldr rcx, [t0, :lo12:sb_end]
    adrp t1, sb_ptr
    ldr t0, [t1, :lo12:sb_ptr]
    sub rcx, rcx, t0
    mov eax, #1
    cmp rdx, rcx
    b.ls 1f
    LA rcx, sb_e3
    bl sb_wrong
    mov eax, #0
1:  POP x30
    ret

# A node that is any value -> rax.  Clobbers rcx, rdx, rdi.
sb_empty:
    PUSH x30
    mov edi, #N_SIZE
    bl sb_alloc
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    adrp t1, sb_nn
    ldr t0w, [t1, :lo12:sb_nn]
    add t0w, t0w, #1
    adrp t2, sb_nn
    str t0w, [t2, :lo12:sb_nn]
    adrp t1, sb_nn
    ldr t0w, [t1, :lo12:sb_nn]
    cmp t0w, #4096
    b.hi 8f
    adrp t0, sb_nodes
    ldr rcx, [t0, :lo12:sb_nodes]
    str rcx, [rax]
    adrp t0, sb_nodes
    str rax, [t0, :lo12:sb_nodes]
    mov t0w, #127
    str t0w, [rax, #N_TYPES]
    mov t0w, #SB_NEVER
    str t0w, [rax, #N_NEED]
    LA t0, sb_ninf
    ldr rcx, [t0]
    str rcx, [rax, #N_MIN]
    LA t0, sb_pinf
    ldr rcx, [t0]
    str rcx, [rax, #N_MAX]
    mov rcx, #-1
    str rcx, [rax, #N_MAXI]
    str rcx, [rax, #N_MAXL]
9:  POP x30
    ret
8:  LA rcx, sb_e3
    POP x30
    b sb_wrong

# The node of the schema at rsi -> rax.  It is filled later (sb_make): what is asked for here is only where it is, so
# definitions that lead to each other are not inside each other here.  Clobbers all caller-saved registers.
sb_node:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov r12, rsi
    mov edx, #0
    adrp t0, sb_nodes
    ldr rbx, [t0, :lo12:sb_nodes]
1:  cbz rbx, 2f
    add rdx, rdx, #2
    ldr t0, [rbx, #N_TEXT]
    cmp t0, r12
    b.eq 7f
    ldr rbx, [rbx]
    b 1b
7:  bl sb_spend
    b 8f
2:  bl sb_spend
    bl sb_empty
    mov rbx, rax
    str r12, [rbx, #N_TEXT]
    bl sb_later
8:  mov rax, rbx
    POP r12
    POP rbx
    POP x30
    ret

# The node rbx is to be filled.  Clobbers rcx.
sb_later:
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 1f
    adrp t0, sb_todo
    ldr rcx, [t0, :lo12:sb_todo]
    str rcx, [rbx, #N_TODO]
    adrp t0, sb_todo
    str rbx, [t0, :lo12:sb_todo]
1:  ret

# The nodes there are, and those they lead to, are filled.  Clobbers all caller-saved registers.
sb_make:
    PUSH x30
    PUSH rbx
    PUSH r12
1:  adrp t0, sb_todo
    ldr rbx, [t0, :lo12:sb_todo]
    cbz rbx, 9f
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    ldr rax, [rbx, #N_TODO]
    adrp t0, sb_todo
    str rax, [t0, :lo12:sb_todo]
    ldr rsi, [rbx, #N_TEXT]
    ldr r12, [rbx, #N_OF]
    cbz r12, 3f
2:  ldr rsi, [r12, #X_TEXT]
    ldr r12, [r12]
3:  bl sb_fill
    cbnz r12, 2b
    bl sb_finish
    b 1b
9:  POP r12
    POP rbx
    POP x30
    ret

# What the schema at rsi says, into the node rbx beside what is there.  Clobbers all caller-saved registers.
sb_fill:
    PUSH x30
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    ldrb t0w, [rsi]
    cmp t0w, #'t'
    b.eq 9f
    ldrb t0w, [rsi]
    cmp t0w, #'f'
    b.ne 1f
    str wzr, [rbx, #N_TYPES]
9:  POP x30
    ret
1:  LA rcx, sb_e1
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.eq 199f
    POP x30
    b sb_wrong
199:
    LA rcx, sb_e3
    adrp t1, sb_deep
    ldr t0w, [t1, :lo12:sb_deep]
    cmp t0w, #SB_DEEP
    b.lo 199f
    POP x30
    b sb_wrong
199:
    adrp t1, sb_nf
    ldr t0w, [t1, :lo12:sb_nf]
    cmp t0w, #16384
    b.lo 199f
    POP x30
    b sb_wrong
199:
    adrp t1, sb_deep
    ldr t0w, [t1, :lo12:sb_deep]
    add t0w, t0w, #1
    adrp t2, sb_deep
    str t0w, [t2, :lo12:sb_deep]
    adrp t1, sb_nf
    ldr t0w, [t1, :lo12:sb_nf]
    add t0w, t0w, #1
    adrp t2, sb_nf
    str t0w, [t2, :lo12:sb_nf]
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    sub sp, sp, #64
    mov t0, #127
    str t0, [sp]
    mov eax, #0
    str rax, [sp, #FF_NULL]
    str rax, [sp, #FF_ITEMS]
    str rax, [sp, #FF_MASK]
    str rax, [sp, #FF_ADDL]
    str rax, [sp, #FF_PAT]
    str rax, [sp, #FF_ONCE]
    str rsi, [sp, #FF_TEXT]
    bl js_skip
    ldr rsi, [sp, #FF_TEXT]
    mov rdx, rax
    sub rdx, rdx, rsi
    lsl rdx, rdx, #3
    bl sb_spend
    bl js_obj_first
.Lf_key:
    cbz rax, .Lf_end
    mov r12, rax
    mov rsi, rax
    bl js_obj_val
    mov r13, rax                    // r13 = the value of the key
    mov edx, #128                   // (it is compared with each of the names)
    bl sb_spend
    LA rdi, sb_keys
    mov ebp, #0
1:  mov rsi, r12
    bl js_is_str
    b.eq 3f
2:  add rdi, rdi, #1                // the next name
    ldrb t0w, [rdi, #-1]
    cbnz t0w, 2b
    add ebp, ebp, #1
    ldrb t0w, [rdi]
    cbnz t0w, 1b
    b .Lf_next                      // what it says is not looked at
3:  mov rsi, r13
    LA rdx, sb_tab
    ldrsw rcx, [rdx, rbp, lsl #2]
    add rcx, rcx, rdx
    br rcx
.Lf_next:
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Lf_end
    mov rsi, r13
    bl js_obj_next
    b .Lf_key
.Lf_form:
    LA rcx, sb_e1
    b .Lf_wrong
.Lf_twice:
    LA rcx, sb_e5
.Lf_wrong:
    bl sb_wrong
.Lf_end:
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 3f
    ldr rdi, [sp, #FF_ADDL]         // what it says of the properties it does not describe
    mov rax, rdi
    ldr t0, [sp, #FF_PAT]
    orr rax, rax, t0
    cmp rax, #0
    b.eq 3f
    ldr t0w, [rbx, #N_FLAGS]
    orr t0w, t0w, #NF_OTHER
    str t0w, [rbx, #N_FLAGS]
    bl sb_says
    b.ne 1f
    str xzr, [sp, #FF_ADDL]         // anything
    ldr t0, [sp, #FF_PAT]
    cbz t0, 3f
1:  mov edi, #R_SIZE
    bl sb_alloc
    ldr rcx, [sp, #FF_MASK]
    str rcx, [rax, #R_MASK]
    ldr rcx, [sp, #FF_ADDL]
    ldr rdx, [sp, #FF_PAT]
    cbz rcx, 11f
    ldrb t0w, [rcx]
    cmp t0w, #'f'
    b.ne 12f
    mov t0w, #2
    str t0w, [rax, #R_FLAGS]
11: cbz rdx, 2f
    ldr t0w, [rax, #R_FLAGS]        // (which names fit a pattern is not looked at)
    orr t0w, t0w, #1
    str t0w, [rax, #R_FLAGS]
    cmp rdx, #1
    b.eq 2f
    PUSH rax
    mov rdi, rdx
    bl sb_says
    POP rax
    b.eq 2f
    str rdx, [rax, #R_PAT]
    b 2f
12: cbz rdx, 13f
    ldr t0w, [rax, #R_FLAGS]        // one or the other: any value
    orr t0w, t0w, #1
    str t0w, [rax, #R_FLAGS]
    b 2f
13: str rcx, [rax, #R_TEXT]
2:  ldr rcx, [rbx, #N_ADDS]
    str rcx, [rax]
    str rax, [rbx, #N_ADDS]
3:  ldr rax, [sp]
    ldr t0, [sp, #FF_NULL]
    orr rax, rax, t0
    ldr t0w, [rbx, #N_TYPES]
    and t0w, t0w, eax
    str t0w, [rbx, #N_TYPES]
    adrp t1, sb_deep
    ldr t0w, [t1, :lo12:sb_deep]
    sub t0w, t0w, #1
    adrp t2, sb_deep
    str t0w, [t2, :lo12:sb_deep]
    add sp, sp, #64
    POP r14
    POP r13
    POP r12
    POP rbp
    POP x30
    ret

.Lk_type:
    mov ebp, #0
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.eq 1f
    bl sb_type
    mov ebp, eax
    b 3f
1:  bl js_first
2:  mov r14, rax
    cbz r14, 3f
    mov rsi, r14
    bl sb_type
    orr ebp, ebp, eax
    mov rsi, r14
    bl js_next
    b 2b
3:  str rbp, [sp]
    b .Lf_next
.Lk_nullable:
    ldrb t0w, [rsi]
    cmp t0w, #'t'
    b.ne .Lf_next
    mov t0, #32
    str t0, [sp, #FF_NULL]
    b .Lf_next
.Lk_props:
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne .Lf_form
    ldr t0w, [rbx, #N_FLAGS]        // (with {} no property may come)
    orr t0w, t0w, #NF_PROP
    str t0w, [rbx, #N_FLAGS]
    bl js_obj_first
1:  mov r14, rax
    cbz r14, .Lf_next
    mov rsi, r14
    bl js_obj_val
    mov rbp, rax
    mov rsi, r14
    mov rdx, rbp
    bl sb_prop
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Lf_end
    mov ecx, eax
    ldr rax, [sp, #FF_MASK]
    mov t0, #1
    lsl t0, t0, rcx
    orr rax, rax, t0
    str rax, [sp, #FF_MASK]
    mov rsi, rbp
    bl js_obj_next
    b 1b
.Lk_req:
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne .Lf_next                   // (draft 3: true in the property itself)
    bl js_first
1:  mov r14, rax
    cbz r14, .Lf_next
    ldrb t0w, [r14]
    cmp t0w, #'"'
    b.ne .Lf_form
    mov rsi, r14
    bl sb_must
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Lf_end
    mov rsi, r14
    bl js_next
    b 1b
.Lk_addl:
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.eq 1f
    ldrb t0w, [rsi]
    cmp t0w, #'t'
    b.eq 1f
    ldrb t0w, [rsi]
    cmp t0w, #'f'
    b.ne .Lf_form
1:  str rsi, [sp, #FF_ADDL]
    b .Lf_next
.Lk_pat:
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne .Lf_form
    bl js_obj_first
1:  cbz rax, .Lf_next
    mov rsi, rax
    bl js_obj_val
    mov r14, rax
    ldrb t0w, [rax]                 // (says nothing of the names that do not fit it)
    cmp t0w, #'f'
    b.eq 3f
    ldr t0, [sp, #FF_PAT]
    cbz t0, 2f
    mov eax, #1
2:  str rax, [sp, #FF_PAT]
3:  mov rsi, r14
    bl js_obj_next
    b 1b
.Lk_aitems:
                                    // beside items as they were written before prefixItems
    ldr t0, [sp, #FF_ONCE]          // (once: the object is looked through)
    tbnz t0, #0, .Lf_next
    ldr t0, [sp, #FF_ONCE]
    orr t0, t0, #1
    str t0, [sp, #FF_ONCE]
    ldr rsi, [sp, #FF_TEXT]
    LA rdi, sb_kitems
    bl js_get
    cbz rax, .Lf_next
    ldrb t0w, [rax]
    cmp t0w, #'['
    b.ne .Lf_next
    mov rsi, r13
    b .Lk_item1
.Lk_items:
    ldrb t0w, [rsi]                 // (as prefixItems was written before)
    cmp t0w, #'['
    b.eq .Lk_pfx
.Lk_item1:
                                    // (all that is said of items holds for each)
    mov rdi, rsi
    bl sb_says
    b.eq .Lf_next
    ldr t0w, [rbx, #N_NPFX]         // (but not for the first ones of the same object)
    cbz t0w, 1f
    ldr t0, [sp, #FF_ONCE]
    tbz t0, #3, .Lf_twice
1:  mov r12, r13
    ldr r14, [rbx, #N_ITEMX]
    mov rdi, rsi
    mov r13, r14
    bl sb_also
    str r13, [rbx, #N_ITEMX]
    ldr t0, [sp, #FF_ITEMS]
    cmp r14, t0
    b.ne 2f
    str r13, [sp, #FF_ITEMS]
2:  mov r13, r12
    b .Lf_next
.Lk_pfx:
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne .Lf_form
    bl js_first
    cbz rax, .Lf_next
    ldr t0w, [rbx, #N_NPFX]
    cbnz t0w, .Lf_twice
    ldr rax, [rbx, #N_ITEMX]
    ldr t0, [sp, #FF_ITEMS]
    cmp rax, t0
    b.ne .Lf_twice
    ldr t0, [sp, #FF_ONCE]
    orr t0, t0, #8
    str t0, [sp, #FF_ONCE]
    mov rsi, r13
    bl sb_list
    b.eq .Lf_next
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Lf_end
    str rax, [rbx, #N_PFX]
    str ecx, [rbx, #N_NPFX]
    mov rbp, rax
    mov rsi, r13
    bl js_first
1:  mov r14, rax
    cbz r14, .Lf_next
    mov rsi, r14
    bl sb_node
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Lf_end
    str rax, [rbp]
    add rbp, rbp, #8
    mov rsi, r14
    bl js_next
    b 1b
.Lk_mini:
    bl sb_count
    ldr t0, [rbx, #N_MINI]
    cmp rax, t0
    b.ls .Lf_next
    str rax, [rbx, #N_MINI]
    b .Lf_next
.Lk_maxi:
    bl sb_count
    ldr t0, [rbx, #N_MAXI]
    cmp rax, t0
    b.hs .Lf_next
    str rax, [rbx, #N_MAXI]
    b .Lf_next
.Lk_minl:
    bl sb_count
    ldr t0, [rbx, #N_MINL]
    cmp rax, t0
    b.ls .Lf_next
    str rax, [rbx, #N_MINL]
    b .Lf_next
.Lk_maxl:
    bl sb_count
    ldr t0, [rbx, #N_MAXL]
    cmp rax, t0
    b.hs .Lf_next
    str rax, [rbx, #N_MAXL]
    b .Lf_next
.Lk_enum:
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne .Lf_form
    ldr t0w, [rbx, #N_FLAGS]
    tbnz t0w, #2, .Lf_twice
    ldr t0w, [rbx, #N_FLAGS]
    orr t0w, t0w, #NF_ENUM
    str t0w, [rbx, #N_FLAGS]
    bl js_first
1:  mov r14, rax
    cbz r14, .Lk_order
    mov rsi, r14
    bl sb_option
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Lf_end
    mov rsi, r14
    bl js_next
    b 1b
.Lk_const:
    ldr t0w, [rbx, #N_FLAGS]
    tbnz t0w, #2, .Lf_twice
    ldr t0w, [rbx, #N_FLAGS]
    orr t0w, t0w, #NF_ENUM
    str t0w, [rbx, #N_FLAGS]
    bl sb_option
.Lk_order:
    bl sb_order
    b .Lf_next
.Lk_any:
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne .Lf_form
    ldr t0, [rbx, #N_ANY]
    cbnz t0, .Lf_twice
    str rsi, [rbx, #N_ANY]
    b .Lf_next
.Lk_all:
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.ne .Lf_form
    bl js_first
1:  mov r14, rax
    cbz r14, .Lf_next
    mov rsi, r14
    bl sb_fill
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Lf_end
    mov rsi, r14
    bl js_next
    b 1b
.Lk_ref:
    bl sb_ref
    LA rcx, sb_e2
    cbz rax, .Lf_wrong
    mov rsi, rax
    bl sb_fill
    b .Lf_next
.Lk_min:
    mov r14d, #0
    b 1f
.Lk_xmin:
    mov r14d, #2
    LA rdi, sb_kmin
    ldrb t0w, [rsi]                 // (draft 4 and OpenAPI 3.0: true, of minimum in the same object)
    cmp t0w, #'f'
    b.eq .Lf_next
    ldrb t0w, [rsi]
    cmp t0w, #'t'
    b.ne 1f
    ldr t0, [sp, #FF_ONCE]
    tbnz t0, #1, .Lf_next
    ldr t0, [sp, #FF_ONCE]
    orr t0, t0, #2
    str t0, [sp, #FF_ONCE]
    ldr rsi, [sp, #FF_TEXT]
    bl js_get
    cbz rax, .Lf_next
    mov rsi, rax
1:  bl sb_number
    b.eq .Lf_next
    cmp r8d, #0                     // it is more than xmm0 is, or less
    b.eq 11f
    mov ecx, #2
    mov r14d, #0
    csel r14d, ecx, r14d, gt
11: ldr t0w, [rbx, #N_BND]
    orr t0w, t0w, #1
    str t0w, [rbx, #N_BND]
    ldr d31, [rbx, #N_MIN]
    fcmp d0, d31
    b.lt .Lf_next
    b.gt 2f
    ldr t0w, [rbx, #N_BND]          // (the same bound: without it, if one of the two says so)
    orr t0w, t0w, r14d
    str t0w, [rbx, #N_BND]
    b .Lf_next
2:  ldr t0w, [rbx, #N_BND]
    mov t1w, #5
    and t0w, t0w, t1w
    str t0w, [rbx, #N_BND]
    ldr t0w, [rbx, #N_BND]
    orr t0w, t0w, r14d
    str t0w, [rbx, #N_BND]
    str d0, [rbx, #N_MIN]
    b .Lf_next
.Lk_max:
    mov r14d, #0
    b 1f
.Lk_xmax:
    mov r14d, #4
    LA rdi, sb_kmax
    ldrb t0w, [rsi]
    cmp t0w, #'f'
    b.eq .Lf_next
    ldrb t0w, [rsi]
    cmp t0w, #'t'
    b.ne 1f
    ldr t0, [sp, #FF_ONCE]
    tbnz t0, #2, .Lf_next
    ldr t0, [sp, #FF_ONCE]
    orr t0, t0, #4
    str t0, [sp, #FF_ONCE]
    ldr rsi, [sp, #FF_TEXT]
    bl js_get
    cbz rax, .Lf_next
    mov rsi, rax
1:  bl sb_number
    b.eq .Lf_next
    cmp r8d, #0
    b.eq 11f
    mov ecx, #4
    mov r14d, #0
    csel r14d, ecx, r14d, mi
11: ldr t0w, [rbx, #N_BND]
    orr t0w, t0w, #1
    str t0w, [rbx, #N_BND]
    ldr d31, [rbx, #N_MAX]
    fcmp d0, d31
    b.gt .Lf_next
    b.lt 2f
    ldr t0w, [rbx, #N_BND]
    orr t0w, t0w, r14d
    str t0w, [rbx, #N_BND]
    b .Lf_next
2:  ldr t0w, [rbx, #N_BND]
    and t0w, t0w, #3
    str t0w, [rbx, #N_BND]
    ldr t0w, [rbx, #N_BND]
    orr t0w, t0w, r14d
    str t0w, [rbx, #N_BND]
    str d0, [rbx, #N_MAX]
    b .Lf_next

# The types the name at rsi stands for -> eax, or 0 and sb_err.  Clobbers rcx, rdi.
sb_type:
    PUSH x30
    LA rdi, sb_types
1:  ldrb t0w, [rdi]
    cbz t0w, 8f
    add rdi, rdi, #1
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 8f
    bl js_is_str
    b.eq 9f
2:  add rdi, rdi, #1
    ldrb t0w, [rdi, #-1]
    cbnz t0w, 2b
    b 1b
9:  ldrb eax, [rdi, #-1]
    POP x30
    ret
8:  LA rcx, sb_e6
    bl sb_wrong
    mov eax, #0
    POP x30
    ret

# The number at rsi -> xmm0, r8d = 1 when it is more than that, -1 when it is less, or 0; ZF set and sb_err when it is
# none.  Of a number with more than 15 digits only those are read: no number of 15 digits is between it and what is
# left.  One with up to 15 digits is the double nearest to it, as in sb_reach, since a power of ten up to 10^22 is one
# itself and one operation rounds once.  Clobbers rax, rcx, rdx, rsi, rdi, r9 to r11, xmm1, xmm3.
sb_number:
    PUSH x30
    mov r9d, #0                     // below 0
    ldrb t0w, [rsi]
    cmp t0w, #'-'
    b.ne 1f
    add rsi, rsi, #1
    mov r9d, #1
1:  mov edx, #0                     // the first 15 digits from the first that is not 0,
    mov ecx, #0                     // their number,
    mov r8d, #0                     // and the power of ten they are multiplied by
    mov r10d, #0                    // 1: behind the point
    mov r11d, #0                    // 1: there is a digit, 2: and one that is left out and not 0
2:  ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'.'
    b.eq 4f
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 5f
    orr r11d, r11d, #1
    cmp ecx, #SB_DIGITS
    b.hs 3f
    add rdx, rdx, rdx, lsl #2
    add rdx, rax, rdx, lsl #1
    sub r8d, r8d, r10d
    cbz rdx, 2b
    add ecx, ecx, #1
    b 2b
3:  cbz eax, 31f
    orr r11d, r11d, #2
31: cbnz r10d, 2b
    add r8d, r8d, #1
    b 2b
4:  mov r10d, #1
    b 2b
5:  cbz r11d, 8f
    orr eax, eax, #0x20             // (e: 0x65 - 0x30 = 0x35)
    cmp eax, #0x35
    b.ne 6f
    mov r10d, #0                    // an exponent
    ldrb eax, [rsi]
    cmp eax, #'+'
    b.eq 51f
    cmp eax, #'-'
    b.ne 52f
    mov r10d, #1
51: add rsi, rsi, #1
52: mov ecx, #0
53: ldrb eax, [rsi]
    add rsi, rsi, #1
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 54f
    mov t0w, #10
    mul ecx, ecx, t0w
    add ecx, ecx, eax
    movz t0w, #0x4240
    movk t0w, #0xf, lsl #16
    cmp ecx, t0w
    b.lo 53b
54: cbz r10d, 55f
    neg ecx, ecx
55: add r8d, r8d, ecx
6:  movi v0.4s, #0
    cbz rdx, 7f
    cmp r8d, #22
    b.gt 65f
    cmn r8d, #60
    b.lt 66f
61: cmn r8d, #22                    // 1.00000e-20
    b.ge 62f
    mov rsi, rdx
    mov rax, rdx
    mov edx, #0
    mov ecx, #10
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    cmp rdx, #0
    mov rdx, rax
    csel rdx, rsi, rdx, ne
    b.ne 62f
    add r8d, r8d, #1
    b 61b
62: scvtf d0, rdx
    mov ecx, r8d
    neg ecx, ecx
    cmp ecx, #22                    // (with more than one operation it is not the nearest one, but next to it: then it is
    b.le 63f                        // none of those that can be written, and far enough from them)
    LA t0, sb_1e22
    ldr d31, [t0]
    fdiv d0, d0, d31
    sub ecx, ecx, #22
    cmp ecx, #22
    b.le 63f
    LA t0, sb_1e22
    ldr d31, [t0]
    fdiv d0, d0, d31
    sub ecx, ecx, #22
63: mov eax, ecx
    negs eax, eax
    csel eax, ecx, eax, mi          // its size
    LA t0, sb_one
    ldr d3, [t0]
64: cbz eax, 641f
    LA t0, sb_ten
    ldr d31, [t0]
    fmul d3, d3, d31
    sub eax, eax, #1
    b 64b
641:
    tbnz ecx, #31, 642f
    fdiv d0, d0, d3
    b 7f
642:
    fmul d0, d0, d3
    b 7f
65: LA t0, sb_1e22                  // beyond all that can be written
    ldr d0, [t0]
    b 7f
66: orr r11d, r11d, #2              // next to 0
7:  mov r8d, r11d
    lsr r8d, r8d, #1
    cbz r9d, 71f
    neg r8d, r8d
    movi v1.4s, #0
    fsub d0, d1, d0
71: mov eax, #1
    b 9f
8:  LA rcx, sb_e1
    bl sb_wrong
    movi v0.4s, #0
    mov r8d, #0
    mov eax, #0
9:  cmp eax, #0
    POP x30
    ret

# The count at rsi -> rax, at most a billion; sb_err when it is none.  Clobbers as sb_number.
sb_count:
    PUSH x30
    ldrb eax, [rsi]
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 8f
    bl sb_number                    // (js_num takes a step for each power of ten)
    LA t0, sb_1e9
    ldr d1, [t0]
    fcmp d0, d1
    fcsel d0, d0, d1, mi
    F2I fcvtzs, rcx, d0, t0, t1
    mov eax, #0
    cmp rcx, #0
    csel rax, rcx, rax, pl
    POP x30
    ret
8:  LA rcx, sb_e1
    bl sb_wrong
    mov eax, #0
    POP x30
    ret

# Room for a pointer to each element of the array at rsi -> rax, ecx = their number, ZF set when it is 0.
# Clobbers all caller-saved registers.
sb_list:
    PUSH x30
    PUSH rbx
    mov ebx, #0
    bl js_first
1:  cbz rax, 2f
    add ebx, ebx, #1
    mov rsi, rax
    bl js_next
    b 1b
2:  lsl rdi, rbx, #3
    bl sb_alloc
    mov ecx, ebx
    POP rbx
    cmp ecx, #0
    POP x30
    ret

# The string at rsi, a name, as this server writes it, at sb_ptr -> rsi = behind its quotation mark, rdx = its
# length with the one that ends it (0: no room).  Clobbers rax, rcx, rdi, r8, r9.
sb_name:
    PUSH x30
    PUSH rsi
    bl js_skip
    POP rsi
    mov rdx, rax
    sub rdx, rdx, rsi
    add rdx, rdx, rdx, lsl #1
    lsl rdx, rdx, #1
    add rdx, rdx, #64
    bl sb_space
    mov edx, #0
    cbz eax, 9f
    adrp t0, sb_ptr
    ldr rdi, [t0, :lo12:sb_ptr]
    bl js_copy
    adrp t0, sb_ptr
    ldr rsi, [t0, :lo12:sb_ptr]
    add rsi, rsi, #1
    mov rdx, rdi
    sub rdx, rdx, rsi
    PUSH rdx
    ldr eax, [rbx, #N_NENT]         // (sb_find compares it with so many)
    add eax, eax, #1
    mul rdx, rdx, rax
    bl sb_spend
    POP rdx
9:  POP x30
    ret

# The property of the node rbx with the name rsi, rdx bytes -> rax (E_*), or 0.  Clobbers rcx, rdi, r8.
sb_find:
    ldr rax, [rbx, #N_PROPS]
1:  cbz rax, 9f
    ldr t0, [rax, #E_LEN]
    cmp t0, rdx
    b.ne 3f
    ldr rdi, [rax, #E_PTR]
    mov ecx, #0
2:  ldrb t0w, [rsi, rcx]
    bfi r8, t0, #0, #8
    uxtb t0w, r8d
    ldrb t1w, [rdi, rcx]
    cmp t0w, t1w
    b.ne 3f
    add rcx, rcx, #1
    cmp rcx, rdx
    b.lo 2b
    ret
3:  ldr rax, [rax]
    b 1b
9:  ret

# A property more of the node rbx, before the others: rsi, rdx = its name, where sb_name put it -> rax.  Clobbers
# rcx, rdx, rsi, rdi.
sb_add:
    PUSH x30
    PUSH r12
    PUSH r13
    mov r12, rsi
    mov r13, rdx
    add rcx, rsi, rdx               // the name stays
    adrp t0, sb_ptr
    str rcx, [t0, :lo12:sb_ptr]
    mov eax, ecx
    neg eax, eax
    and eax, eax, #7
    adrp t1, sb_ptr
    ldr t0, [t1, :lo12:sb_ptr]
    add t0, t0, rax
    adrp t2, sb_ptr
    str t0, [t2, :lo12:sb_ptr]
    mov edi, #E_SIZE
    bl sb_alloc
    str r12, [rax, #E_PTR]
    str r13, [rax, #E_LEN]
    str ebx, [rax, #E_OWN]
    POP r13
    POP r12
    ldr ecx, [rbx, #N_NPROP]
    str ecx, [rax, #E_BIT]
    cmp ecx, #64
    b.hs 8f
    add ecx, ecx, #1
    str ecx, [rbx, #N_NPROP]
    b sb_link
8:  LA rcx, sb_e7
    POP x30
    b sb_wrong

# The property rax before the others of the node rbx.  Without room it is nobody's, and may be there already: a list
# that goes round would be looked through for ever.  Clobbers rcx.
sb_link:
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 1f
    ldr rcx, [rbx, #N_PROPS]
    str rcx, [rax]
    str rax, [rbx, #N_PROPS]
    ldr t0w, [rbx, #N_NENT]
    add t0w, t0w, #1
    str t0w, [rbx, #N_NENT]
    ldr t0w, [rbx, #N_NENT]
    cmp t0w, #SB_ENTS
    b.ls 1f
    LA rcx, sb_e3
    POP x30
    b sb_wrong
1:  POP x30
    ret

# One in the place of the property rax of the node rbx, before it: with its name, its bit and what describes it, but no
# node -> rax.  Other nodes may have the old one (sb_finish).  Clobbers rcx, rdx, rdi.
sb_again:
    PUSH x30
    PUSH rax
    mov edi, #E_SIZE
    bl sb_alloc
    POP rdx
    ldr rcx, [rdx, #E_PTR]
    str rcx, [rax, #E_PTR]
    ldr rcx, [rdx, #E_LEN]
    str rcx, [rax, #E_LEN]
    ldr rcx, [rdx, #E_TEXT]
    str rcx, [rax, #E_TEXT]
    ldr ecx, [rdx, #E_BIT]
    str ecx, [rax, #E_BIT]
    str ebx, [rax, #E_OWN]
    b sb_link

# The list of the node rbx, before a choice adds to it, without the properties that others took the place of, when it is
# long: so it has never many more than there are.  Clobbers rax, rcx, rdx, rdi.
sb_fewer:
    PUSH x30
    ldr edx, [rbx, #N_NENT]
    cmp edx, #64
    b.ls 9f
    bl sb_spend
    PUSH r12
    PUSH r13
    mov r13d, #0                    // r13 = those seen
    ldr r12, [rbx, #N_PROPS]
    str r13, [rbx, #N_PROPS]
    str r13d, [rbx, #N_NENT]
1:  cbz r12, 3f
    ldr ecx, [r12, #E_BIT]
    lsr t0, r13, rcx
    and t0, t0, #1
    cmp xzr, t0
    mov t1, #1
    lsl t1, t1, rcx
    orr r13, r13, t1
    b.lo 2f
    mov rax, r12
    bl sb_again
2:  ldr r12, [r12]
    b 1b
3:  POP r13
    POP r12
9:  POP x30
    ret

# The node rbx has the property rsi (a string) with the schema rdx, beside others that describe it -> eax = its bit.
# Clobbers all caller-saved registers.
sb_prop:
    PUSH x30
    PUSH r12
    PUSH r13
    mov r12, rdx
    bl sb_name
    cbz rdx, 9f
    bl sb_find
    cbnz rax, 1f
    bl sb_add
    b 3f
1:  ldr rcx, [rax, #E_TEXT]
    mov edx, #0
2:  cbz rcx, 21f
    ldr t0, [rcx, #X_TEXT]          // it says so already
    cmp t0, r12
    b.eq 8f
    ldr rcx, [rcx]
    add edx, edx, #1
    b 2b
21: LA rcx, sb_e3
    cmp edx, #SB_ALSO
    b.hs 7f
    ldr t0w, [rax, #E_OWN]          // (that of the node a choice is made from stays as it is)
    cmp t0w, ebx
    b.eq 3f
    bl sb_again
3:  mov rdx, rax
    mov edi, #X_SIZE
    bl sb_alloc
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    str r12, [rax, #X_TEXT]
    ldr rcx, [rdx, #E_TEXT]
    str rcx, [rax]
    str rax, [rdx, #E_TEXT]
    mov rax, rdx
    b 8f
7:  bl sb_wrong
8:  ldr eax, [rax, #E_BIT]
9:  POP r13
    POP r12
    POP x30
    ret

# The property rsi (a string) must be there.  Clobbers all caller-saved registers.
sb_must:
    PUSH x30
    bl sb_name
    cbz rdx, 9f
    bl sb_find
    cbnz rax, 1f
    bl sb_add
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
1:  ldr ecx, [rax, #E_BIT]
    mov eax, #1
    lsl rax, rax, rcx
    ldr t0, [rbx, #N_REQ]
    orr t0, t0, rax
    str t0, [rbx, #N_REQ]
9:  POP x30
    ret

# Does the schema rdi say anything?  -> ZF set: it is 0, true or {}.  Clobbers rax, rdi.
sb_says:
    cmp rdi, #0
    b.eq 9f
    ldrb t0w, [rdi]
    cmp t0w, #'t'
    b.eq 9f
    ldrb t0w, [rdi]
    cmp t0w, #'{'
    b.ne 9f
1:  add rdi, rdi, #1
    ldrb eax, [rdi]
    cmp eax, #' '
    b.eq 1b
    cmp eax, #10
    b.eq 1b
    cmp eax, #13
    b.eq 1b
    cmp eax, #9
    b.eq 1b
    cmp eax, #'}'
9:  ret

# The schema rdi (0: none) holds with those of the list r13 -> r13, unless it is there.  Clobbers rax, rcx, rdx, rdi.
sb_also:
    PUSH x30
    cbz rdi, 9f
    mov rax, r13
    mov edx, #0
1:  cbz rax, 2f
    ldr t0, [rax, #X_TEXT]
    cmp t0, rdi
    b.ne 199f
    POP x30
    b sb_spend
199:
    ldr rax, [rax]
    add edx, edx, #1
    b 1b
2:  bl sb_spend
    LA rcx, sb_e3
    cmp edx, #SB_ALSO
    b.lo 199f
    POP x30
    b sb_wrong
199:
    PUSH rdi
    mov edi, #X_SIZE
    bl sb_alloc
    POP rdi
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    str rdi, [rax, #X_TEXT]
    str r13, [rax]
    mov r13, rax
9:  POP x30
    ret

# The node of the schemas in the list r13, which all hold -> rax.  There is one for the same schemas, whatever list they
# are in: so one that is inside itself has an end.  Clobbers all caller-saved registers.
sb_all:
    PUSH x30
    adrp t0, sb_any
    ldr rax, [t0, :lo12:sb_any]
    cbz r13, 9f
    ldr rax, [r13, #X_NODE]
    cbnz rax, 9f
    ldr t0, [r13]
    cbnz t0, 1f
    ldr rsi, [r13, #X_TEXT]
    bl sb_node
    str rax, [r13, #X_NODE]
9:  POP x30
    ret
1:  PUSH rbx
    PUSH r12
    mov r8d, #0                     // r8 = their sum: it is that of the same ones, or by chance
    mov edx, #0
    mov rax, r13                    // (none is there twice)
2:  ldr t0, [rax, #X_TEXT]
    add r8, r8, t0
    add edx, edx, #1
    ldr rax, [rax]
    cbnz rax, 2b
    adrp t0, sb_sets
    ldr r12, [t0, :lo12:sb_sets]
3:  cbz r12, 6f
    add rdx, rdx, #2
    ldr t0, [r12, #Y_SUM]
    cmp t0, r8
    b.ne 5f
    mov rdi, r13                    // each of these is one of those: there are no others then, or the sum was more
    ldr rsi, [r12, #Y_LIST]
    bl sb_within
    b.ne 5f
    ldr rax, [r12, #Y_LIST]
    ldr rax, [rax, #X_NODE]
    str rax, [r13, #X_NODE]
    PUSH rax
    bl sb_spend
    POP rax
    b 8f
5:  ldr r12, [r12]
    b 3b
6:  PUSH r8
    bl sb_spend
    bl sb_empty
    mov rbx, rax
    str rax, [r13, #X_NODE]
    mov edi, #Y_SIZE
    bl sb_alloc
    POP r8
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 7f
    str r8, [rax, #Y_SUM]
    str r13, [rax, #Y_LIST]
    adrp t0, sb_sets
    ldr rcx, [t0, :lo12:sb_sets]
    str rcx, [rax]
    adrp t0, sb_sets
    str rax, [t0, :lo12:sb_sets]
    str r13, [rbx, #N_OF]
    bl sb_later
7:  mov rax, rbx
8:  POP r12
    POP rbx
    POP x30
    ret

# Is each schema of the list rdi in the list rsi?  -> ZF set: yes, and rdx = itself and the steps.  Clobbers rax, rcx, rdi.
sb_within:
1:  ldr rax, [rdi, #X_TEXT]
    mov rcx, rsi
2:  add rdx, rdx, #1
    ldr t0, [rcx, #X_TEXT]
    cmp t0, rax
    b.eq 3f
    ldr rcx, [rcx]
    cbnz rcx, 2b
    cmp sp, #0                      // ZF clear
    ret
3:  ldr rdi, [rdi]
    cmp rdi, #0
    b.ne 1b
    ret

# The value at rsi is one of those the node rbx can have.  Clobbers all caller-saved registers.
sb_option:
    PUSH x30
    PUSH r12
    PUSH r13
    PUSH rsi
    bl js_skip
    POP rsi
    mov rdx, rax
    sub rdx, rdx, rsi
    add rdx, rdx, rdx, lsl #1
    lsl rdx, rdx, #1
    add rdx, rdx, #128
    bl sb_space
    cbz eax, 9f
    mov r12, rsi
    mov edi, #E_SIZE
    bl sb_alloc
    mov r13, rax
    mov rsi, r12
    adrp t0, sb_ptr
    ldr rdi, [t0, :lo12:sb_ptr]
    str rdi, [r13, #E_PTR]
    bl js_copy
    strb wzr, [rdi]
    mov rax, rdi
    ldr t0, [r13, #E_PTR]
    sub rax, rax, t0
    str rax, [r13, #E_LEN]
    add rdi, rdi, #8
    and rdi, rdi, #0xfffffffffffffff8
    adrp t0, sb_ptr
    str rdi, [t0, :lo12:sb_ptr]
    ldr rcx, [rbx, #N_ENUM]
    str rcx, [r13]
    str r13, [rbx, #N_ENUM]
    ldr r8, [r13, #E_PTR]           // the containers in it
    mov edx, #0
1:  ldrb t0w, [r8]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    cbz t0w, 9f
    uxtb t0w, eax
    cmp t0w, #'"'
    b.ne 2f
    mov rsi, r8
    bl str_end
    mov r8, rax
    b 1b
2:  add r8, r8, #1
    uxtb t0w, eax
    cmp t0w, #'}'
    b.eq 4f
    uxtb t0w, eax
    cmp t0w, #']'
    b.eq 4f
    uxtb t0w, eax
    cmp t0w, #'{'
    b.eq 3f
    uxtb t0w, eax
    cmp t0w, #'['
    b.ne 1b
3:  add edx, edx, #1
    ldr t0w, [r13, #E_BIT]
    cmp edx, t0w
    b.ls 1b
    str edx, [r13, #E_BIT]
    b 1b
4:  sub edx, edx, #1
    b 1b
9:  POP r13
    POP r12
    POP x30
    ret

# The listed values of the node rbx, a list so far, into an array in the order of their bytes: those that begin alike are
# neighbours, and sb_match halves.  Runs of 1, 2, 4 ... are merged from one array into another.  Clobbers all caller-saved
# registers.
sb_order:
    PUSH x30
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    mov ebp, #0                     // rbp = how many
    ldr rax, [rbx, #N_ENUM]
1:  cbz rax, 2f
    add ebp, ebp, #1
    ldr rax, [rax]
    b 1b
2:  str ebp, [rbx, #N_NENUM]
    cbz ebp, 9f
    mov rdi, rbp
    lsl rdi, rdi, #4
    bl sb_alloc
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    mov r12, rax                    // r12 = the array, r13 = the other one
    add r13, rax, rbp, lsl #3
    ldr rcx, [rbx, #N_ENUM]
3:  str rcx, [rax]
    add rax, rax, #8
    ldr rcx, [rcx]
    cbnz rcx, 3b
    mov r14d, #1                    // r14 = the length of a run
4:  cmp r14, rbp
    b.hs 8f
    mov r15d, #0                    // r15 = where two of them begin: r8, r9 = the next of each, r10, r11 = behind them
5:  mov r8, r15
    add r9, r15, r14
    cmp r9, rbp
    csel r9, rbp, r9, hi
    mov r10, r9
    add r11, r9, r14
    cmp r11, rbp
    csel r11, rbp, r11, hi
6:  cmp r15, r11
    b.hs 7f
    cmp r8, r10
    b.hs 62f
    cmp r9, r11
    b.hs 61f
    ldr rsi, [r12, r8, lsl #3]
    ldr rdi, [r12, r9, lsl #3]
    ldr rsi, [rsi, #E_PTR]
    ldr rdi, [rdi, #E_PTR]
    mov edx, #0
60: ldrb eax, [rsi, rdx]            // (each ends with a 0, and has none before)
    ldrb ecx, [rdi, rdx]
    add rdx, rdx, #1
    cmp eax, ecx
    b.ne 601f
    cbnz eax, 60b
601:
    adrp t1, sb_work
    ldr t0, [t1, :lo12:sb_work]
    add t0, t0, rdx
    adrp t2, sb_work
    str t0, [t2, :lo12:sb_work]
    cmp eax, ecx
    b.hi 62f
61: ldr rax, [r12, r8, lsl #3]
    add r8, r8, #1
    b 63f
62: ldr rax, [r12, r9, lsl #3]
    add r9, r9, #1
63: str rax, [r13, r15, lsl #3]
    add r15, r15, #1
    b 6b
7:  cmp r15, rbp
    b.lo 5b
    mov rax, r12
    mov r12, r13
    mov r13, rax
    add r14, r14, r14
    b 4b
8:  str r12, [rbx, #N_ENUM]
    mov edx, #0
    bl sb_spend
9:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP x30
    ret

# The place in the schema the string at rsi names ("#", "#/$defs/a") -> rax, or 0.  Clobbers all caller-saved
# registers.
sb_ref:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne .Lr_none
    PUSH rsi
    bl js_skip
    POP rsi
    mov rdx, rax
    sub rdx, rdx, rsi
    add rdx, rdx, #8
    bl sb_space
    cbz eax, .Lr_none
    adrp t0, sb_ptr
    ldr rdi, [t0, :lo12:sb_ptr]
    mov r12, rdi
    bl js_str
    strb wzr, [rdi]
    add r14, rdi, #1                // r14 = room for the names it is compared with
    mov rsi, r12                    // %xx first: what that gives may be a ~ or a /
    mov rdi, r12
1:  ldrb eax, [rsi]
    add rsi, rsi, #1
    cmp eax, #'%'
    b.ne 2f
    ldrb ecx, [rsi]
    bl sb_hex
    b.mi 2f
    mov edx, ecx
    ldrb ecx, [rsi, #1]
    bl sb_hex
    b.mi 2f
    lsl edx, edx, #4
    adds edx, edx, ecx
    b.eq .Lr_none                   // (a name with a 0 in it: none is looked for)
    mov eax, edx
    add rsi, rsi, #2
    strb eax, [rdi]
    add rdi, rdi, #1
    b 1b
2:  strb eax, [rdi]
    add rdi, rdi, #1
    cbnz eax, 1b
    cmp rsi, r14
    b.ne .Lr_none
    adrp t0, sb_root
    ldr rbx, [t0, :lo12:sb_root]
    ldrb t0w, [r12]
    cmp t0w, #'#'
    b.ne .Lr_none
    add r12, r12, #1
    ldrb eax, [r12]
    cbz eax, .Lr_there
    cmp eax, #'/'
    b.ne .Lr_none
.Lr_part:
    add r12, r12, #1                // r12 = the next name, which is written there without its escapes
    mov rsi, r12
    mov rdi, r12
1:  ldrb eax, [rsi]
    add rsi, rsi, #1
    cbz eax, 5f
    cmp eax, #'/'
    b.eq 5f
    cmp eax, #'~'
    b.eq 2f
11: strb eax, [rdi]
    add rdi, rdi, #1
    b 1b
2:  ldrb t0w, [rsi]                 // ~0 is ~, ~1 is /
    bfi rcx, t0, #0, #8
    uxtb t0w, ecx
    cmp t0w, #'0'
    b.eq 21f
    uxtb t0w, ecx
    cmp t0w, #'1'
    b.ne 11b
    mov eax, #'/'
21: add rsi, rsi, #1
    b 11b
5:  mov r13d, eax                   // r13 = what ended it
    strb wzr, [rdi]
    PUSH rsi
    mov rsi, rbx
    mov rdi, r12
    mov rdx, r14
    bl sb_get
    POP r12
    sub r12, r12, #1
    cbz rax, .Lr_none
    mov rdx, rax
    sub rdx, rdx, rbx
    mov rbx, rax
    bl sb_spend
    cbnz r13d, .Lr_part
.Lr_there:
    mov rax, rbx
    b .Lr_out
.Lr_none:
    mov eax, #0
.Lr_out:
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The digit cl of a number with 16 -> ecx, SF set when it is none.
sb_hex:
    sub ecx, ecx, #'0'
    cmp ecx, #9
    b.ls 1f
    orr ecx, ecx, #0x20             // (a: 0x61 - 0x30 = 0x31)
    sub ecx, ecx, #0x31
    cmp ecx, #5
    b.hi 2f
    add ecx, ecx, #10
1:  cmp ecx, #0
    ret
2:  mov ecx, #-1
    cmp ecx, #0
    ret

# The value in the object or the array rsi with the name or the number rdi (UTF-8, to a 0); rdx = room for a name
# -> rax, or 0.  Clobbers all caller-saved registers.
sb_get:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r12, rdi
    mov r13, rdx
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.eq 5f
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 8f
    bl js_obj_first
1:  mov rbx, rax
    cbz rbx, 8f
    mov rsi, rbx
    bl str_end
    add rdx, rax, #8
    sub rdx, rdx, rbx
    add rdx, rdx, r13
    adrp t1, sb_end
    ldr t0, [t1, :lo12:sb_end]
    cmp rdx, t0
    b.hi 8f
    mov rsi, rbx
    mov rdi, r13
    bl js_str
    strb wzr, [rdi]
    mov ecx, #0
2:  ldrb eax, [r12, rcx]
    ldrb t0w, [r13, rcx]
    cmp eax, t0w
    b.ne 3f
    add rcx, rcx, #1
    cbnz eax, 2b
    add rax, r13, rcx               // (a name may have a 0 in it)
    sub rax, rax, #1
    cmp rax, rdi
    b.ne 3f
    mov rsi, rbx
    bl js_obj_val
    b 9f
3:  mov rsi, rbx
    bl js_obj_val
    mov rsi, rax
    bl js_obj_next
    b 1b
5:  mov ebx, #0                     // an array: the place in it
6:  ldrb eax, [r12]
    add r12, r12, #1
    cbz eax, 7f
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 8f
    mov t0w, #10
    mul ebx, ebx, t0w
    add ebx, ebx, eax
    cmp ebx, #262144
    b.hi 8f
    b 6b
7:  bl js_first
71: cbz rax, 9f
    subs ebx, ebx, #1
    b.mi 9f
    mov rsi, rax
    bl js_next
    b 71b
8:  mov eax, #0
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Behind all that is said of the node rbx: the nodes of its choice, or what it says nothing about.  Clobbers all
# caller-saved registers.
sb_finish:
    PUSH x30
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 9f
    ldr t0, [rbx, #N_ANY]
    cbz t0, .Le_plain
    LA rcx, sb_e3
    adrp t1, sb_deep
    ldr t0w, [t1, :lo12:sb_deep]
    cmp t0w, #SB_DEEP
    b.lo 199f
    POP x30
    b sb_wrong
199:
    adrp t1, sb_deep
    ldr t0w, [t1, :lo12:sb_deep]
    add t0w, t0w, #1
    adrp t2, sb_deep
    str t0w, [t2, :lo12:sb_deep]
    PUSH r12
    PUSH r13
    PUSH r14
    bl sb_fewer
    ldr rsi, [rbx, #N_ANY]
    bl sb_list
    mov r12, rax                    // r12 = where the next one goes
    mov r14d, ecx
    str rax, [rbx, #N_ALTS]
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 8f
    ldr rsi, [rbx, #N_ANY]
    str xzr, [rbx, #N_ANY]
    bl js_first
1:  mov r13, rax
    cbz r13, 2f
    bl sb_empty
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 8f
    str rax, [r12]
    add r12, r12, #8
    ldr rdx, [rax]
    mov rsi, rbx                    // with all that stands beside the choice
    mov rdi, rax
    mov ecx, #(N_SIZE/8)
    REP_MOVSQ
    str rdx, [rax]
    str xzr, [rax, #N_TEXT]
    PUSH rbx
    mov rbx, rax
    mov rsi, r13
    bl sb_fill
    bl sb_finish
    POP rbx
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 8f
    mov rsi, r13
    bl js_next
    b 1b
2:  str r14d, [rbx, #N_NALT]
    mov eax, #0
                                    // a choice of nothing
    cbz r14d, 4f
    ldr rdx, [rbx, #N_ALTS]
3:  ldr rcx, [rdx]
    ldr t0w, [rcx, #N_BEG]
    orr eax, eax, t0w
    add rdx, rdx, #8
    subs r14d, r14d, #1
    b.ne 3b
    str eax, [rbx, #N_BEG]
    b 8f
4:  str eax, [rbx, #N_TYPES]
8:  POP r14
    POP r13
    POP r12
    adrp t1, sb_deep
    ldr t0w, [t1, :lo12:sb_deep]
    sub t0w, t0w, #1
    adrp t2, sb_deep
    str t0w, [t2, :lo12:sb_deep]
9:  POP x30
    ret
.Le_plain:
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH rbp
    ldr t0w, [rbx, #N_FLAGS]
    tbz t0w, #2, .Le_props
    ldr eax, [rbx, #N_NENUM]        // the listed values: a node for each of a choice has them all
    adrp t1, sb_nv
    ldr t0w, [t1, :lo12:sb_nv]
    add eax, eax, t0w
    LA rcx, sb_e3
    cmp eax, #32768
    b.ls 2f
    bl sb_wrong
    b .Le_out
2:  adrp t0, sb_nv
    str eax, [t0, :lo12:sb_nv]
    ldr eax, [rbx, #N_TYPES]        // a fraction is no integer: those are left out
    mov t0w, #9
    and eax, eax, t0w
    cmp eax, #8
    b.ne .Le_props
    ldr r14d, [rbx, #N_NENUM]
    cbz r14d, .Le_props
    lsl rdi, r14, #3                // (the array may be that of other nodes too)
    bl sb_alloc
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Le_out
    ldr r12, [rbx, #N_ENUM]
    str rax, [rbx, #N_ENUM]
    mov r13, rax
3:  ldr rax, [r12]
    ldr rdx, [rax, #E_LEN]
    bl sb_spend
    ldr rax, [r12]
    ldr rcx, [rax, #E_PTR]
    bl sb_whole
    cbz eax, 4f
    ldr rax, [r12]
    str rax, [r13]
    add r13, r13, #8
4:  add r12, r12, #8
    subs r14d, r14d, #1
    b.ne 3b
    ldr t0, [rbx, #N_ENUM]
    sub r13, r13, t0
    lsr r13, r13, #3
    str r13d, [rbx, #N_NENUM]

.Le_props:
                                    // the nodes of its properties: other choices may have the same ones with others
    ldr r13, [rbx, #N_ITEMX]
    bl sb_all
    str rax, [rbx, #N_ITEMS]
    ldr t0w, [rbx, #N_TYPES]
    tbz t0w, #1, .Le_counts
    mov edx, #0                     // (each of these is asked for each property)
    ldr r12, [rbx, #N_ADDS]
21: cbz r12, 22f
    ldr eax, [rbx, #N_NENT]
    add rdx, rdx, rax
    add rdx, rdx, #1
    ldr r12, [r12]
    b 21b
22: bl sb_spend
    mov r13d, #0                    // that of others: all that is said of them holds
    ldr r12, [rbx, #N_ADDS]
    cbnz r12, 3f
    ldr t0w, [rbx, #N_FLAGS]        // as in llama.cpp: where there are "properties" no other comes, unless
    tbnz t0w, #4, 5f                // the schema says so
    ldr t0w, [rbx, #N_FLAGS]
    tbz t0w, #3, 5f
    mov eax, #0
    b 6f
3:  ldr rdi, [r12, #R_PAT]
    ldr t0w, [r12, #R_FLAGS]
    tbnz t0w, #0, 32f
    mov eax, #0
    ldr t0w, [r12, #R_FLAGS]
    tbnz t0w, #1, 6f
    ldr rdi, [r12, #R_TEXT]
32: bl sb_also
    ldr r12, [r12]
    cbnz r12, 3b
5:  bl sb_all
6:  str rax, [rbx, #N_ADDL]
    ldr r12, [rbx, #N_PROPS]
    mov r14d, #0                    // r14 = those seen: of one that is there twice the first holds
.Le_prop:
    cbz r12, .Le_propend
    adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, .Le_propend
    ldr ecx, [r12, #E_BIT]
    lsr t0, r14, rcx
    tbnz t0, #0, .Le_propnext
    mov t0, #1
    lsl t0, t0, rcx
    orr r14, r14, t0
    ldr r13, [r12, #E_TEXT]
    cbnz r13, 1f
    ldr rax, [rbx, #N_ADDL]         // one that only "required" names is one of the others,
    cbnz rax, 4f
    adrp t0, sb_any                 // or any value where nothing is said of those
    ldr rax, [t0, :lo12:sb_any]
    ldr t0, [rbx, #N_ADDS]
    cbz t0, 4f
    b 3f
1:  ldr rbp, [rbx, #N_ADDS]         // an object that does not describe it itself has it among its others
2:  cbz rbp, 23f
    ldr t0w, [rbp, #R_FLAGS]
    tbnz t0w, #0, 22f
    ldr ecx, [r12, #E_BIT]
    ldr rax, [rbp, #R_MASK]
    lsr t0, rax, rcx
    tbnz t0, #0, 22f
    ldr t0w, [rbp, #R_FLAGS]
    tbnz t0w, #1, 3f
    ldr rdi, [rbp, #R_TEXT]
    bl sb_also
22: ldr rbp, [rbp]
    b 2b
23: bl sb_all
    b 4f
3:  LA rsi, sb_never
    bl sb_node
4:  ldr rcx, [r12, #E_NODE]
    cmp rcx, rax
    b.eq .Le_propnext
    cbnz rcx, 5f
    str rax, [r12, #E_NODE]
    b .Le_propnext
5:  PUSH rax                        // it is that of another choice
    mov rax, r12
    bl sb_again
    POP rcx
    str rcx, [rax, #E_NODE]
.Le_propnext:
    ldr r12, [r12]
    b .Le_prop
.Le_propend:

.Le_counts:
    ldr rax, [rbx, #N_MINL]
    ldr t0, [rbx, #N_MAXL]
    cmp rax, t0
    b.ls 5f
    ldr t0w, [rbx, #N_TYPES]
    and t0w, t0w, #0xffffffbf
    str t0w, [rbx, #N_TYPES]
5:  ldr rax, [rbx, #N_MINI]
    ldr t0, [rbx, #N_MAXI]
    cmp rax, t0
    b.ls 6f
    ldr t0w, [rbx, #N_TYPES]
    and t0w, t0w, #0xfffffffb
    str t0w, [rbx, #N_TYPES]
6:  mov r12d, #0
    ldr t0w, [rbx, #N_BND]
    tbz t0w, #0, .Le_begins
    ldr t0w, [rbx, #N_TYPES]
    tbz t0w, #3, .Le_begins
    ldr t0w, [rbx, #N_FLAGS]
    tbnz t0w, #2, .Le_begins
    ldr t0w, [rbx, #N_TYPES]
    tbnz t0w, #0, 68f
    ldr d0, [rbx, #N_MIN]
    ldr d1, [rbx, #N_MAX]
    LA t0, sb_far
    ldr d2, [t0]
    movi v3.4s, #0
    fsub d3, d3, d2
    LA t0, sb_one                   // a number without a fraction: so are its bounds (where one can get to)
    ldr d5, [t0]
    fcmp d0, d3
    b.lt 65f
    fcmp d0, d2
    b.gt 65f
    F2I fcvtzs, rax, d0, t0, t1
    scvtf d4, rax
    fcmp d4, d0
    b.gt 64f
    b.lt 63f
    ldr t0w, [rbx, #N_BND]
    tbz t0w, #1, 64f
63: fadd d4, d4, d5
64: str d4, [rbx, #N_MIN]
65: fcmp d1, d2
    b.gt 67f
    fcmp d1, d3
    b.lt 67f
    F2I fcvtzs, rax, d1, t0, t1
    scvtf d4, rax
    fcmp d4, d1
    b.lt 66f
    b.gt 651f
    ldr t0w, [rbx, #N_BND]
    tbz t0w, #2, 66f
651:
    fsub d4, d4, d5
66: str d4, [rbx, #N_MAX]
67: mov t0w, #1
    str t0w, [rbx, #N_BND]
68: sub sp, sp, #64                 // is there a number, and how does it begin?
    mov r14, sp
    mov r8, rbx
    mov r12d, #0                    // r12 = N_BEG
    str xzr, [r14, #T_FRAC]
    mov t0, #1
    str t0, [r14, #T_NEG]
    bl sb_start
    cbz eax, 69f
    mov r12d, #(1 << 10)
69: str xzr, [r14, #T_NEG]
    mov t0, #1
    str t0, [r14, #T_LEN]
691:
    bl sb_range
    cbz eax, 692f
    ldr rcx, [r14, #T_NUM]
    mov t0, #1
    lsl t0, t0, rcx
    orr r12, r12, t0
692:
    ldr t0, [r14, #T_NUM]
    add t0, t0, #1
    str t0, [r14, #T_NUM]
    ldr t0, [r14, #T_NUM]
    cmp t0, #10
    b.lo 691b
    add sp, sp, #64
    cbnz r12d, .Le_begins
    ldr t0w, [rbx, #N_TYPES]
    mov t1w, #-10
    and t0w, t0w, t1w
    str t0w, [rbx, #N_TYPES]
.Le_begins:
                                    // the bytes a value of it begins with; r12 = those of a number with bounds, or 0
    mov r13d, #0
    LA r14, sb_begins
    mov ebp, #0
1:  ldrb r11d, [r14, rbp]
    bl jt_kind
    ldr t0w, [rbx, #N_TYPES]
    tst edx, t0w
    b.eq 3f
    cmp edx, #8
    b.ne 2f
    cbz r12d, 2f
    lsr t0, r12, rbp
    tbz t0, #0, 3f
2:  mov t0, #1
    lsl t0, t0, rbp
    orr r13, r13, t0
3:  add ebp, ebp, #1
    cmp ebp, #SB_BEGINS
    b.lo 1b
    ldr t0w, [rbx, #N_FLAGS]
    tbz t0w, #2, 7f
    mov r12d, #0                    // as one of the listed values does
    ldr rsi, [rbx, #N_ENUM]
    ldr edi, [rbx, #N_NENUM]
4:  subs edi, edi, #1
    b.mi 6f
    ldr rax, [rsi, rdi, lsl #3]
    ldr rax, [rax, #E_PTR]
    ldrb eax, [rax]
    mov ecx, #SB_BEGINS
5:  subs ecx, ecx, #1
    b.mi 4b
    ldrb t0w, [r14, rcx]
    cmp t0w, eax
    b.ne 5b
    mov t0, #1
    lsl t0, t0, rcx
    orr r12, r12, t0
    b 4b
6:  and r13, r13, r12
7:  str r13d, [rbx, #N_BEG]
.Le_out:
    POP rbp
    POP r14
    POP r13
    POP r12
    POP x30
    ret

# Is the value rcx, as this server writes it, a number with a fraction?  -> eax = 0, or 1: it is not.  (1.0 and 25e-1
# times 10 are integers since draft 6.)  Clobbers rcx, rdx, rdi, r8 to r10.
sb_whole:
    ldrb eax, [rcx]
    cmp eax, #'-'
    b.ne 1f
    add rcx, rcx, #1
    ldrb eax, [rcx]
1:  sub eax, eax, #'0'
    cmp eax, #9
    b.hi 8f
    mov edx, #0                     // behind the point: its digits and 1,
    mov r8d, #0                     // how many of the last digits are 0,
    mov r9d, #0                     // and is there another one?
2:  ldrb eax, [rcx]
    add rcx, rcx, #1
    cmp eax, #'.'
    b.ne 3f
    mov edx, #1
    b 2b
3:  sub eax, eax, #'0'
    cmp eax, #9
    b.hi 5f
    cbz edx, 31f
    add edx, edx, #1
31: add r8d, r8d, #1
    cbz eax, 2b
    mov r8d, #0
    mov r9d, #1
    b 2b
5:  cbz r9d, 8f
    cbz edx, 51f
    sub edx, edx, #1
51: sub edx, edx, r8d               // edx = the digits that must go before the point
    orr eax, eax, #0x20
    cmp eax, #0x35                  // (e, as in sb_number)
    b.ne 7f
    ldrb eax, [rcx]
    mov r10d, #0
    cmp eax, #'-'
    b.ne 52f
    mov r10d, #1
    add rcx, rcx, #1
52: cmp eax, #'+'
    b.ne 53f
    add rcx, rcx, #1
53: mov edi, #0
54: ldrb eax, [rcx]
    add rcx, rcx, #1
    sub eax, eax, #'0'
    cmp eax, #9
    b.hi 55f
    mov t0w, #10
    mul edi, edi, t0w
    add edi, edi, eax
    movz t0w, #0x4240
    movk t0w, #0xf, lsl #16
    cmp edi, t0w
    b.lo 54b
55: cbz r10d, 56f
    neg edi, edi
56: sub edx, edx, edi
7:  cmp edx, #0
    b.le 8f
    mov eax, #0
    ret
8:  mov eax, #1
    ret

# N_NEED of all nodes, from SB_NEVER downwards until none changes.  Clobbers all caller-saved registers.
sb_needs:
    PUSH x30
.Lsb_needs_in:
    PUSH rbx
    PUSH rbp
1:  mov ebp, #0
    adrp t0, sb_nodes
    ldr rbx, [t0, :lo12:sb_nodes]
2:  cbz rbx, 3f
    ldr edx, [rbx, #N_NALT]
    ldr t0w, [rbx, #N_NENT]
    add edx, edx, t0w
    ldr t0w, [rbx, #N_NENUM]
    add edx, edx, t0w
    ldr t0w, [rbx, #N_NPFX]
    add edx, edx, t0w
    add edx, edx, #1
    bl sb_spend
    bl sb_need
    ldr t0w, [rbx, #N_NEED]
    cmp eax, t0w
    b.eq 21f
    str eax, [rbx, #N_NEED]
    mov ebp, #1
21: ldr rbx, [rbx]
    b 2b
3:  adrp t1, sb_err
    ldr t0, [t1, :lo12:sb_err]
    cbnz t0, 5f
    cbnz ebp, 1b
    adrp t0, sb_nodes               // other properties that can have no value: none
    ldr rbx, [t0, :lo12:sb_nodes]
4:  cbz rbx, 5f
    ldr rax, [rbx, #N_ADDL]
    cbz rax, 41f
    ldr t0w, [rax, #N_NEED]
    cmp t0w, #SB_NEVER
    b.ne 41f
    str xzr, [rbx, #N_ADDL]
41: ldr rbx, [rbx]
    b 4b
5:  POP rbp
    POP rbx
    POP x30
    ret

# N_NEED of the node rbx as the others are now -> eax, with N_NEEDO and N_NEEDA.  Clobbers rcx, rdx, rsi, rdi, r8 to
# r11.
sb_need:
    PUSH x30
    ldr r8d, [rbx, #N_NALT]
    cbz r8d, 2f
    mov eax, #SB_NEVER              // of a choice the least
    ldr r9, [rbx, #N_ALTS]
1:  ldr rcx, [r9]
    ldr ecx, [rcx, #N_NEED]
    cmp ecx, eax
    csel eax, ecx, eax, lo
    add r9, r9, #8
    subs r8d, r8d, #1
    b.ne 1b
    POP x30
    ret
2:  ldr t0w, [rbx, #N_FLAGS]
    tbz t0w, #2, 4f
    mov r8d, #-1                    // of the values it can have the most
    ldr r9, [rbx, #N_ENUM]
    ldr r10d, [rbx, #N_NENUM]
3:  cbz r10d, 32f
    ldr rcx, [r9]
    ldr rcx, [rcx, #E_PTR]
    ldrb r11d, [rcx]
    bl jt_kind
    ldr t0w, [rbx, #N_TYPES]
    tst edx, t0w
    b.eq 31f
    ldr rcx, [r9]
    ldr ecx, [rcx, #E_BIT]
    cmp ecx, r8d
    csel r8d, ecx, r8d, gt
31: add r9, r9, #8
    sub r10d, r10d, #1
    b 3b
32: mov eax, #SB_NEVER
    cmp r8d, #JC_DEPTH              // (none: -1)
    csel eax, r8d, eax, ls
    POP x30
    ret
4:  mov r10d, #SB_NEVER             // an object: its properties that must be there
    ldr t0w, [rbx, #N_TYPES]
    tbz t0w, #1, 6f
    mov r10d, #0
    ldr r9, [rbx, #N_PROPS]
    ldr r11, [rbx, #N_REQ]
5:  cbz r9, 52f
    ldr ecx, [r9, #E_BIT]           // (of one that is there twice the first holds)
    lsr t0, r11, rcx
    and t0, t0, #1
    cmp xzr, t0
    mov t1, #1
    lsl t1, t1, rcx
    bic r11, r11, t1
    b.hs 51f
    ldr rcx, [r9, #E_NODE]
    ldr ecx, [rcx, #N_NEED]
    cmp ecx, r10d
    csel r10d, ecx, r10d, hi
51: ldr r9, [r9]
    b 5b
52: add r10d, r10d, #1
    mov ecx, #SB_NEVER
    cmp r10d, #JC_DEPTH
    csel r10d, ecx, r10d, hi
6:  str r10d, [rbx, #N_NEEDO]
    mov r11d, #SB_NEVER             // an array: its first items
    ldr t0w, [rbx, #N_TYPES]
    tbz t0w, #2, 8f
    mov r11d, #0
    mov r8d, #0
    ldr r9, [rbx, #N_PFX]
7:  ldr t0, [rbx, #N_MINI]
    cmp r8, t0
    b.hs 72f
    ldr rcx, [rbx, #N_ITEMS]
    ldr t0w, [rbx, #N_NPFX]
    cmp r8d, t0w
    b.hs 71f
    ldr rcx, [r9, r8, lsl #3]
71: ldr ecx, [rcx, #N_NEED]
    cmp ecx, r11d
    csel r11d, ecx, r11d, hi
    add r8d, r8d, #1
    ldr t0w, [rbx, #N_NPFX]         // (all behind them are the same)
    cmp r8d, t0w
    b.ls 7b
72: add r11d, r11d, #1
    mov ecx, #SB_NEVER
    cmp r11d, #JC_DEPTH
    csel r11d, ecx, r11d, hi
8:  str r11d, [rbx, #N_NEEDA]
    mov eax, #0
    ldr t0w, [rbx, #N_TYPES]
    tst t0w, #0x78
    b.ne 9f
    mov eax, r10d
    cmp r11d, eax
    csel eax, r11d, eax, lo
9:  POP x30
    ret

# ---- one byte ----

# May the byte al come behind the state rdi?  -> eax = 1, rsi = the state behind it, or eax = 0.
# Clobbers all caller-saved registers but xmm0 and xmm1.
sb_byte:
    PUSH x30
.Lsb_byte_in:
    PUSH rbx
    PUSH rbp
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    sub sp, sp, #64
    mov rbp, sp                     // rbp = SV_*, rbx = the byte
    uxtb ebx, eax
    mov r12, rdi                    // r12 = a reading before it, r13 = how many are left,
    mov r15, rsi                    // r14 = the one behind it that is made, r15 = the state it is in
    ldr rax, [r12]
    str rax, [rbp]
    ldr rax, [r12, #(SB_JS+16)]
    str rax, [rbp, #SV_D0]
    ldr rax, [r12, #(SB_JS+32)]
    str rax, [rbp, #SV_KEY]
    ldr rax, [r12, #(SB_JS+8)]
    str rax, [rbp, #SV_CNT]
    mov eax, #0                     // its bit in N_BEG
    mov ecx, #SB_BEGINS
    LA rdx, sb_begins
1:  subs ecx, ecx, #1
    b.mi 12f
    ldrb t0w, [rdx, rcx]
    cmp t0w, ebx
    b.ne 1b
    mov t0, #1
    lsl t0, t0, rcx
    orr rax, rax, t0
12: str rax, [rbp, #SV_BEG]
    ldr r13, [r12, #SB_N]
    mov rsi, r12
    mov rdi, r15
    mov ecx, #7
    REP_MOVSQ
    str xzr, [r15, #SB_N]
    add r12, r12, #SB_TH
    mov r8, r15
    bfi rax, rbx, #0, #8
    bl jc_step
    b.lo .Lb_no
    ldr rax, [r15]
    ldr rdx, [r15, #(SB_JS+16)]
    str rdx, [rbp, #SV_D1]
    ldr t0, [rbp, #SV_D0]           // an answer that is no container ends with its last byte, and one that
    cbnz t0, 2f                     // is a number with the token that ends an answer
    ldr rcx, [rbp]
    cmp rcx, #1
    b.ne 1f
    uxtb t0w, ebx
    cmp t0w, #' '
    b.ls .Lb_no                     // nothing stands before it
    b 2f
1:  sub rcx, rcx, #11
    cmp rcx, #7
    b.hi 11f
    sub rcx, rax, #11
    cmp rcx, #7
    b.hi .Lb_no
    b 2f
11: cmp rax, #6
    b.ne 2f
    mov eax, #20
    str rax, [r15]
2:  str rax, [rbp, #SV_M1]
3:  bl sb_read
    add r12, r12, #T_SIZE
    subs r13, r13, #1
    b.ne 3b
    ldr t0, [r15, #SB_N]
    cbz t0, .Lb_no
    mov eax, #1
    b .Lb_out
.Lb_no:
    mov eax, #0
.Lb_out:
    add sp, sp, #64
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbp
    POP rbx
    POP x30
    ret

# A copy of the reading r12 as the next of the state r15 -> r14, eax = 1; it counts when sb_keep says so.  eax = 0:
# there is no place for one more.  Clobbers rcx, rsi, rdi.
sb_slot:
    ldr rax, [r15, #SB_N]
    ldr rcx, [rbp, #SV_D0]          // (it is copied, and sb_keep compares it with so many)
    add rcx, rcx, #4
    add rdi, rax, #12
    mul rdi, rdi, rcx
    lsr rdi, rdi, #2
    adrp t1, sb_steps
    ldr t0, [t1, :lo12:sb_steps]
    add t0, t0, rdi
    adrp t2, sb_steps
    str t0, [t2, :lo12:sb_steps]
    cmp rax, #SB_MAX
    b.hs 1f
    mov t0, #T_SIZE
    mul rdi, rax, t0
    add rdi, r15, rdi
    add rdi, rdi, #SB_TH
    mov r14, rdi
    mov rsi, r12
    ldr rcx, [rbp, #SV_D0]
    add rcx, rcx, rcx, lsl #1
    add rcx, rcx, #(T_FR/8)
    REP_MOVSQ
    mov eax, #1
    ret
1:  mov eax, #0
    ret

# The reading r14 stays, unless there is one like it.  Clobbers rax, rcx, rdx, rdi, r8.
sb_keep:
    ldr r8, [rbp, #SV_D1]
    add r8, r8, r8, lsl #1
    add r8, r8, #(T_FR/8)
    add rdi, r15, #SB_TH
1:  cmp rdi, r14
    b.hs 4f
    mov ecx, #0
2:  ldr rax, [rdi, rcx, lsl #3]
    ldr t0, [r14, rcx, lsl #3]
    cmp rax, t0
    b.ne 3f
    add rcx, rcx, #1
    cmp rcx, r8
    b.lo 2b
    POP x30
    ret
3:  add rdi, rdi, #T_SIZE
    b 1b
4:  ldr t0, [r15, #SB_N]
    add t0, t0, #1
    str t0, [r15, #SB_N]
    POP x30
    ret

# The value the reading r14 was at is there.  Clobbers rax, rcx, rdi.
sb_clear:
    mov rdi, r14
    mov ecx, #(T_FR/8)
    mov eax, #0
    REP_STOSQ
    ret

# Has a value of the node rsi a place in the open containers?  -> eax = 1 or 0.  Clobbers rcx.
sb_fits:
    mov eax, #0
    ldr ecx, [rsi, #N_NEED]
    ldr t0, [rbp, #SV_D0]
    add rcx, rcx, t0
    adrp t1, sb_lim
    ldr t0, [t1, :lo12:sb_lim]
    cmp rcx, t0
    cset t0w, ls
    bfi rax, t0, #0, #8
    ret

# The innermost open container of the reading r14 -> rdi (F_*), rsi = its node.
sb_frame:
    ldr rdi, [rbp, #SV_D0]
    sub rdi, rdi, #1
    mov t0, #F_SIZE
    mul rdi, rdi, t0
    add rdi, r14, rdi
    add rdi, rdi, #T_FR
    ldr rsi, [rdi]
    ret

# The node of the next item of the array rdi, rsi (sb_frame) -> rax, or 0: none may come.  Clobbers rcx, rdx, rsi.
sb_item:
    PUSH x30
    ldr rcx, [rdi, #F_CNT]
    ldr t0, [rsi, #N_MAXI]
    cmp rcx, t0
    b.hs 8f
    ldr edx, [rsi, #N_NPFX]
    cmp rcx, rdx
    b.hs 1f
    ldr rax, [rsi, #N_PFX]
    ldr rsi, [rax, rcx, lsl #3]
    b 2f
1:  ldr rsi, [rsi, #N_ITEMS]
2:  bl sb_fits
    cbz eax, 9f
    mov rax, rsi
    POP x30
    ret
8:  mov eax, #0
9:  POP x30
    ret

# May the object rdi, rsi (sb_frame) have one more property?  -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, r8 to r10.
sb_more:
    PUSH x30
    ldr ecx, [rsi, #N_NENT]
    adrp t1, sb_steps
    ldr t0, [t1, :lo12:sb_steps]
    add t0, t0, rcx
    adrp t2, sb_steps
    str t0, [t2, :lo12:sb_steps]
    mov r10, rsi
    ldr r9, [rdi, #F_SEEN]
    ldr rsi, [r10, #N_ADDL]
    cbz rsi, 1f
    bl sb_fits
    cbnz eax, 9f
1:  ldr r8, [r10, #N_PROPS]
2:  mov eax, #0
    cbz r8, 9f
    ldr ecx, [r8, #E_BIT]
    lsr t0, r9, rcx
    tbnz t0, #0, 3f
    ldr rsi, [r8, #E_NODE]
    bl sb_fits
    cbnz eax, 9f
    ldr ecx, [r8, #E_BIT]           // (one that is described twice: the later one, which comes first, holds)
    mov t0, #1
    lsl t0, t0, rcx
    orr r9, r9, t0
3:  ldr r8, [r8]
    b 2b
9:  POP x30
    ret

# The names of the object r10 that go on with the byte rbx behind the T_LEN bytes that are there, without those with a bit
# in r9 -> rax = one, or 0; their bits in T_NUM.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
sb_goes:
    mvn r9, r9
    ldr rdx, [r14, #T_LEN]
    cbz rdx, 1f
    ldr t0, [r14, #T_NUM]
    and r9, r9, t0
1:  mov eax, #0
    mov r8d, #0
    ldr rsi, [r10, #N_PROPS]
2:  cbz rsi, 4f
    ldr ecx, [rsi, #E_BIT]
    lsr t0, r9, rcx
    tbz t0, #0, 3f
    ldr rdi, [rsi, #E_PTR]          // (it ends with a quotation mark, behind which no byte is asked for)
    ldrb t0w, [rdi, rdx]
    uxtb t1w, ebx
    cmp t0w, t1w
    b.ne 3f
    mov t0, #1
    lsl t0, t0, rcx
    orr r8, r8, t0
    cmp rax, #0                     // (of one that is there twice the first holds)
    csel rax, rsi, rax, eq
3:  ldr rsi, [rsi]
    b 2b
4:  str r8, [r14, #T_NUM]
    ret

# A value of N_ENUM goes on with the byte rbx -> eax = 1, or 0.  Those that begin as what is there are the ones from T_REF
# to T_NUM; the next byte of them rises.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
sb_match:
    PUSH x30
    ldr rdx, [r14, #T_LEN]
    ldr rsi, [r14, #T_REF]
    ldr rdi, [r14, #T_NUM]
    uxtb ecx, ebx                   // the first with this byte or one behind it,
    bl sb_half
    mov r9, rsi
    ldr rdi, [r14, #T_NUM]
    add ecx, ecx, #1                // and the first behind that
    bl sb_half
    mov eax, #0
    cmp r9, rsi
    b.eq 9f
    str r9, [r14, #T_REF]
    str rsi, [r14, #T_NUM]
    add rdx, rdx, #1
    str rdx, [r14, #T_LEN]
    mov eax, #1
9:  POP x30
    ret

# The first place from rsi to rdi whose value has at rdx a byte of ecx or more -> rsi.  Clobbers rax, rdi, r8.
sb_half:
1:  cmp rsi, rdi
    b.hs 9f
    mov r8, rdi
    sub r8, r8, rsi
    lsr r8, r8, #4
    add r8, rsi, r8, lsl #3
    ldr rax, [r8]
    ldr rax, [rax, #E_PTR]
    ldrb eax, [rax, rdx]
    cmp eax, ecx
    b.hs 2f
    add rsi, r8, #8
    b 1b
2:  mov rdi, r8
    b 1b
9:  ret

# The byte rbx behind the reading r12: none, one or more in the state r15.  Clobbers r14 and all caller-saved registers
# but xmm0 and xmm1.
sb_read:
    PUSH x30
    bl sb_slot
    cbz eax, .Ld_ret
    ldr rax, [rbp]
    ldr t0, [r14, #T_LIT]
    cmp t0, #1
    b.eq 1f
    sub rcx, rax, #11
    cmp rcx, #7
    b.hi 2f
    ldr rcx, [rbp, #SV_M1]          // in a number
    sub rcx, rcx, #11
    cmp rcx, #7
    b.hi 11f
    bl sb_digit
    cbz eax, .Ld_ret
    b sb_keep
11: bl sb_numend                    // it is over, and the byte is what comes behind a value
    cbz eax, .Ld_ret
    bl sb_clear
    b .Ld_after
1:  bl sb_match
    cbz eax, .Ld_ret
    ldr rcx, [r14, #T_REF]          // (no other one begins with a whole one)
    ldr rcx, [rcx]
    ldr rcx, [rcx, #E_LEN]
    ldr t0, [r14, #T_LEN]
    cmp rcx, t0
    b.eq .Ld_done
    b sb_keep
2:  cmp rax, #1
    b.eq .Ld_value
    cmp rax, #2
    b.eq .Ld_value
    cmp rax, #3
    b.eq .Ld_key0
    cmp rax, #4
    b.eq .Ld_key0
    cmp rax, #6
    b.eq .Ld_after
    cmp rax, #19
    b.eq .Ld_lit
    cmp rax, #5
    b.eq sb_keep
    ldr t0, [rbp, #SV_KEY]          // in a string
    cbnz t0, .Ld_key
    cmp rax, #7
    b.ne .Ld_escape                 // (a character is counted with its first byte)
    ldr rsi, [r14]
    ldr rcx, [r14, #T_CNT]
    uxtb t0w, ebx
    cmp t0w, #'"'
    b.eq 3f
    ldr t0, [rsi, #N_MAXL]
    cmp rcx, t0
    b.hs .Ld_ret
    add rcx, rcx, #1
    str rcx, [r14, #T_CNT]
    b sb_keep
3:  ldr t0, [rsi, #N_MINL]
    cmp rcx, t0
    b.lo .Ld_ret
.Ld_done:
    bl sb_clear
    b sb_keep
.Ld_ret:
    POP x30
    ret
.Ld_escape:
                                    // \ud83d\ude00 is one character: where they are counted those come as themselves
    cmp rax, #9
    b.ne sb_keep
    ldr t0, [rbp, #SV_CNT]
    cmp t0, #4
    b.ne sb_keep
    mov eax, ebx
    orr eax, eax, #0x20
    cmp eax, #'d'
    b.ne sb_keep
    ldr rsi, [r14]
    ldr t0, [rsi, #N_MINL]
    cbnz t0, .Ld_ret
    ldr t0, [rsi, #N_MAXL]
    cmn t0, #1
    b.ne .Ld_ret
    b sb_keep
.Ld_lit:
    ldr rcx, [rbp, #SV_M1]
    cmp rcx, #19
    b.eq sb_keep
    b .Ld_done

.Ld_value:
                                    // a value begins
    uxtb t0w, ebx
    cmp t0w, #' '
    b.ls sb_keep
    uxtb t0w, ebx
    cmp t0w, #']'
    b.eq .Ld_shut
    ldr rsi, [r14]
    cbnz rsi, .Lsb_value_in
    bl sb_frame
    bl sb_item
    cbz rax, .Ld_ret
    mov rsi, rax
    b .Lsb_value_in

.Ld_after:
                                    // behind a value
    uxtb t0w, ebx
    cmp t0w, #' '
    b.ls sb_keep
    uxtb t0w, ebx
    cmp t0w, #'}'
    b.eq .Ld_shut
    uxtb t0w, ebx
    cmp t0w, #']'
    b.eq .Ld_shut
    bl sb_frame                     // a comma: only where something may come behind it
    ldr t0, [rbp, #SV_M1]
    cmp t0, #4
    b.eq 1f
    bl sb_item
    cbz rax, .Ld_ret
    b sb_keep
1:  bl sb_more
    cbz eax, .Ld_ret
    b sb_keep

.Ld_shut:
                                    // a container ends
    bl sb_frame
    uxtb t0w, ebx
    cmp t0w, #']'
    b.eq 1f
    ldr rax, [rdi, #F_SEEN]
    ldr rcx, [rsi, #N_REQ]
    and rax, rax, rcx
    cmp rax, rcx
    b.ne .Ld_ret
    b .Ld_done
1:  ldr rax, [rdi, #F_CNT]
    ldr t0, [rsi, #N_MINI]
    cmp rax, t0
    b.lo .Ld_ret
    b .Ld_done

.Ld_key0:
                                    // a name begins, or the object ends
    uxtb t0w, ebx
    cmp t0w, #' '
    b.ls sb_keep
    uxtb t0w, ebx
    cmp t0w, #'}'
    b.eq .Ld_shut
    bl sb_frame
    bl sb_more
    cbz eax, .Ld_ret
    b sb_keep                       // (T_REF and T_LEN are 0)

.Ld_key:
                                    // in a name, or at its end
    ldr t0, [r14, #T_LEN]
    cmn t0, #1
    b.eq .Ld_other
    bl sb_frame
    mov r10, rsi
    mov r11, rdi
    mov r9d, #0                     // where no other names may come those that are there are none, and what a name
    ldr rsi, [r10, #N_ADDL]         // begins with is that of one that may
    cbz rsi, 1f
    bl sb_fits
    cbnz eax, 2f
1:  ldr ecx, [r10, #N_NENT]
    add rcx, rcx, rcx, lsl #1
    adrp t1, sb_steps
    ldr t0, [t1, :lo12:sb_steps]
    add t0, t0, rcx
    adrp t2, sb_steps
    str t0, [t2, :lo12:sb_steps]
    ldr r9, [r11, #F_SEEN]
    ldr r8, [r10, #N_PROPS]
    mov edx, #0                     // (of one that is there twice the first holds)
11: cbz r8, 2f
    ldr ecx, [r8, #E_BIT]
    lsr t0, rdx, rcx
    tbnz t0, #0, 12f
    mov t0, #1
    lsl t0, t0, rcx
    orr rdx, rdx, t0
    ldr rsi, [r8, #E_NODE]
    bl sb_fits
    cbnz eax, 12f
    ldr ecx, [r8, #E_BIT]
    mov t0, #1
    lsl t0, t0, rcx
    orr r9, r9, t0
12: ldr r8, [r8]
    b 11b
2:  ldr ecx, [r10, #N_NENT]
    adrp t1, sb_steps
    ldr t0, [t1, :lo12:sb_steps]
    add t0, t0, rcx
    adrp t2, sb_steps
    str t0, [t2, :lo12:sb_steps]
    bl sb_goes
    cbz rax, 3f
    str rax, [r14, #T_REF]
    ldr rcx, [r14, #T_LEN]
    add rcx, rcx, #1
    str rcx, [r14, #T_LEN]
    ldr t0, [rax, #E_LEN]
    cmp rcx, t0
    b.ne sb_keep
    ldr ecx, [rax, #E_BIT]          // its last byte
    ldr rdx, [r11, #F_SEEN]
    lsr t0, rdx, rcx
    tbnz t0, #0, .Ld_ret
    mov t0, #1
    lsl t0, t0, rcx
    orr rdx, rdx, t0
    str rdx, [r11, #F_SEEN]
    ldr rsi, [rax, #E_NODE]
    b .Ld_named
3:  ldr t0, [rbp]
    cmp t0, #9
    b.eq .Ld_ret
    ldr rsi, [r10, #N_ADDL]         // another one
    cbz rsi, .Ld_ret
    bl sb_fits
    cbz eax, .Ld_ret
    mov t0, #-1
    str t0, [r14, #T_LEN]
    str xzr, [r14, #T_REF]
    str xzr, [r14, #T_NUM]
.Ld_other:
    ldr rax, [rbp]
    cmp rax, #8                     // one of the names must not be written in another way: no letter as \u
    b.ne 1f
    uxtb t0w, ebx
    cmp t0w, #'u'
    b.eq .Ld_ret
    uxtb t0w, ebx
    cmp t0w, #'/'
    b.eq .Ld_ret
1:  cmp rax, #7
    b.ne sb_keep
    uxtb t0w, ebx
    cmp t0w, #'"'
    b.ne sb_keep
    bl sb_frame
    ldr rsi, [rsi, #N_ADDL]
.Ld_named:
                                    // rsi = the node of its value
    bl sb_fits
    cbz eax, .Ld_ret
    bl sb_clear
    str rsi, [r14]
    b sb_keep

# A value of the node rsi begins with the byte rbx: a reading for each node it can be.  Clobbers as sb_read.
sb_value:
    PUSH x30
.Lsb_value_in:
    ldr ecx, [rsi, #N_NALT]
    cbz ecx, 2f
    PUSH rsi
    PUSH xzr
1:  ldr rsi, [sp, #16]
    ldr rcx, [sp]
    ldr t0w, [rsi, #N_NALT]
    cmp ecx, t0w
    b.hs 11f
    ldr t0, [r15, #SB_N]            // (there is no place for one more)
    cmp t0, #SB_MAX
    b.hs 11f
    ldr rsi, [rsi, #N_ALTS]
    ldr rsi, [rsi, rcx, lsl #3]
    ldr t0, [sp]
    add t0, t0, #1
    str t0, [sp]
    adrp t1, sb_steps
    ldr t0, [t1, :lo12:sb_steps]
    add t0, t0, #1
    adrp t2, sb_steps
    str t0, [t2, :lo12:sb_steps]
    ldr eax, [rsi, #N_BEG]          // (there may be thousands, of which few begin so)
    ldr t0w, [rbp, #SV_BEG]
    tst eax, t0w
    b.eq 1b
    bl sb_value
    b 1b
11: add sp, sp, #32
    POP x30
    ret
2:  ldr eax, [rsi, #N_BEG]
    ldr t0w, [rbp, #SV_BEG]
    tst eax, t0w
    b.eq 9f
    mov r11d, ebx
    bl jt_kind
    ldr t0w, [rsi, #N_FLAGS]
    tbz t0w, #2, 21f
    bl sb_fits
    cbz eax, 9f
    b 23f
21: ldr ecx, [rsi, #N_NEEDO]        // a container
    cmp edx, #2
    b.eq 22f
    cmp edx, #4
    b.ne 23f
    ldr ecx, [rsi, #N_NEEDA]
22: ldr t0, [rbp, #SV_D0]
    add rcx, rcx, t0
    adrp t1, sb_lim
    ldr t0, [t1, :lo12:sb_lim]
    cmp rcx, t0
    b.hi 9f
23: mov r10, rsi
    bl sb_slot
    cbz eax, 9f
    mov rsi, r10
    ldr t0, [r14]                   // an item: it counts
    cbnz t0, 3f
    PUSH rsi
    bl sb_frame
    ldr t0, [rdi, #F_CNT]
    add t0, t0, #1
    str t0, [rdi, #F_CNT]
    POP rsi
3:  str rsi, [r14]
    ldr t0w, [rsi, #N_FLAGS]
    tbz t0w, #2, 4f
    mov eax, #1
    mov ecx, #2
    cmp edx, #8
    csel eax, ecx, eax, eq
    str rax, [r14, #T_LIT]
    ldr rax, [rsi, #N_ENUM]
    str rax, [r14, #T_REF]
    ldr ecx, [rsi, #N_NENUM]
    add rax, rax, rcx, lsl #3
    str rax, [r14, #T_NUM]
    bl sb_match
    cbz eax, 9f
    b sb_keep
4:  tst edx, #6
    b.ne 5f
    cmp edx, #8
    b.ne sb_keep
    bl sb_digit
    cbz eax, 9f
    b sb_keep
5:  ldr rdx, [rbp, #SV_D0]
    mov t0, #F_SIZE
    mul rdx, rdx, t0
    add rdx, r14, rdx
    add rdx, rdx, #T_FR
    str rsi, [rdx]
    str xzr, [rdx, #F_SEEN]
    str xzr, [rdx, #F_CNT]
    bl sb_clear
    b sb_keep
9:  POP x30
    ret

# ---- numbers ----
# A number with bounds goes on while one can still be written that is within them: with the digits that are left of the
# SB_DIGITS it has at most.  With n of them left behind the digits p, the numbers from p to p + 1 are those from 10^n p
# to 10^n (p + 1) - 1, divided by 10^n; and so on for the others.

# The number of the reading r14 goes on with the byte rbx -> eax = 1, or 0.  Clobbers rcx, rdx, rsi, rdi, r8 to r11,
# xmm2 to xmm6.
sb_digit:
    ldr t0, [r14, #T_LIT]
    cbnz t0, sb_match
    ldr r8, [r14]
    ldr rcx, [rbp, #SV_M1]
    cmp rcx, #14
    b.eq 2f
    cmp rcx, #16
    b.eq 3f
    ldr t0w, [r8, #N_BND]
    cbz t0w, 8f
    cmp rcx, #11
    b.eq 4f
    ldr rcx, [r14, #T_LEN]
    cmp rcx, #SB_DIGITS
    b.hs 9f
    add rcx, rcx, #1
    str rcx, [r14, #T_LEN]
    ldr rcx, [r14, #T_NUM]
    add rcx, rcx, rcx, lsl #2
    sub rax, rbx, #48
    add rcx, rax, rcx, lsl #1
    str rcx, [r14, #T_NUM]
    ldr t0, [r14, #T_FRAC]
    cbz t0, sb_range
    ldr t0, [r14, #T_FRAC]
    add t0, t0, #1
    str t0, [r14, #T_FRAC]
    b sb_range
2:  ldr t0w, [r8, #N_TYPES]
    tbz t0w, #0, 9f
    ldr t0w, [r8, #N_BND]
    cbz t0w, 8f
    ldr t0, [r14, #T_LEN]
    cmp t0, #SB_DIGITS
    b.hs 9f
    mov t0, #1
    str t0, [r14, #T_FRAC]
    b sb_range
3:  ldr t0w, [r8, #N_TYPES]
    tbz t0w, #0, 9f
    ldr t0w, [r8, #N_BND]
    cbnz t0w, 9f
8:  mov eax, #1
    ret
4:  mov t0, #1
    str t0, [r14, #T_NEG]
    b sb_start
9:  mov eax, #0
    ret

# The bounds of the number r14 without its sign -> xmm4, xmm5, r9d = N_BND.  r8 = its node.  Clobbers ecx, xmm3.
sb_bounds:
    ldr r9d, [r8, #N_BND]
    ldr t0, [r14, #T_NEG]
    cbnz t0, 1f
    ldr d4, [r8, #N_MIN]
    ldr d5, [r8, #N_MAX]
    ret
1:  movi v3.4s, #0
    ldr d31, [r8, #N_MAX]
    fsub d4, d3, d31
    ldr d31, [r8, #N_MIN]
    fsub d5, d3, d31
    mov ecx, r9d                    // 2 and 4 change their places
    and ecx, ecx, #2
    lsr r9d, r9d, #1
    and r9d, r9d, #2
    add r9d, r9d, ecx, lsl #1
    add r9d, r9d, #1
    ret

# Can the number r14 begin, behind its sign?  r8 = its node -> eax = 1 or 0.  Clobbers as sb_range.
sb_start:
    PUSH x30
    str xzr, [r14, #T_NUM]
    mov t0, #1
    str t0, [r14, #T_LEN]
1:  bl sb_range
    cbnz eax, 2f
    ldr t0, [r14, #T_NUM]
    add t0, t0, #1
    str t0, [r14, #T_NUM]
    ldr t0, [r14, #T_NUM]
    cmp t0, #10
    b.lo 1b
2:  str xzr, [r14, #T_NUM]
    str xzr, [r14, #T_LEN]
    POP x30
    ret

# Is one of the integers from rax to rcx, divided by 10 to the rdx, within the bounds xmm4, xmm5, r9d?  -> eax = 1 or 0.
# The double nearest to a number of 15 digits is that of no other, and bounds were read as numbers are here, so
# comparing the doubles compares the numbers.  The smallest one that is not below the lower bound is within one of where
# the bound itself says it is.  Clobbers rsi, rdi, xmm2, xmm3, xmm6.
sb_reach:
    LA rsi, sb_pow
    ldr rdi, [rsi, rdx, lsl #3]
    scvtf d3, rdi
    fmul d2, d4, d3
    mov rdi, rcx
    scvtf d6, rcx
    fcmp d2, d6
    b.ge 1f
    mov rdi, rax
    scvtf d6, rax
    fcmp d2, d6
    b.le 1f
    F2I fcvtzs, rdi, d2, t0, t1
    sub rdi, rdi, #1
1:  mov esi, #4
2:  cmp rdi, rax
    csel rdi, rax, rdi, lt
    cmp rdi, rcx
    csel rdi, rcx, rdi, gt
    scvtf d2, rdi
    fdiv d2, d2, d3
    fcmp d2, d4
    b.gt 3f
    b.lt 4f
    tbnz r9d, #1, 4f
3:  fcmp d2, d5
    b.lt 8f
    b.gt 9f
    tbz r9d, #2, 8f
    b 9f
4:  add rdi, rdi, #1
    subs esi, esi, #1
    b.ne 2b
9:  mov eax, #0
    ret
8:  mov eax, #1
    ret

# Is the number r14 within its bounds as it is?  r8 = its node -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r9,
# xmm2 to xmm6.
sb_exact:
    bl sb_bounds
    ldr rdx, [r14, #T_FRAC]
    cbz rdx, 1f
    sub rdx, rdx, #1
1:  ldr rax, [r14, #T_NUM]
    mov rcx, rax
    POP x30
    b sb_reach

# Can the number r14 still get within its bounds?  r8 = its node -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r9 to
# r11, xmm2 to xmm6.
sb_range:
    PUSH x30
    adrp t1, sb_steps               // (sb_reach, up to SB_DIGITS + 1 times)
    ldr t0, [t1, :lo12:sb_steps]
    add t0, t0, #64
    adrp t2, sb_steps
    str t0, [t2, :lo12:sb_steps]
    bl sb_bounds
    mov r10d, #SB_DIGITS
    ldr t0, [r14, #T_LEN]           // r10 = the digits left
    sub r10, r10, t0
    ldr rax, [r14, #T_NUM]
    ldr t0w, [r8, #N_TYPES]
    tbz t0w, #0, 3f
    LA rsi, sb_pow
    ldr rcx, [rsi, r10, lsl #3]
    mul rax, rax, rcx
    add rcx, rax, rcx
    sub rcx, rcx, #1
    mov rdx, r10
    ldr r11, [r14, #T_FRAC]
    cbz r11, 1f
    add rdx, rdx, r11
    sub rdx, rdx, #1
    POP x30
    b sb_reach
1:  ldr t0, [r14, #T_NUM]           // behind a 0 only a fraction comes
    cbnz t0, 199f
    POP x30
    b sb_reach
199:
    mov r11, rax
2:  mov rax, r11                    // so many of them behind the point, down to none
    bl sb_reach
    cbnz eax, 9f
    subs rdx, rdx, #1
    b.pl 2b
    POP x30
    ret
3:  mov rcx, rax                    // an integer: with none of them, one and so on
    mov edx, #0
4:  mov r11, rax
    bl sb_reach
    cbnz eax, 9f
    cbz r11, 9f
    add rax, r11, r11, lsl #2
    add rax, rax, rax
    add rcx, rcx, rcx, lsl #2
    lsl rcx, rcx, #1
    add rcx, rcx, #9
    subs r10, r10, #1
    b.pl 4b
    mov eax, #0
9:  POP x30
    ret

# The number of the reading r14 is over: may it be?  -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r8, r9, xmm2 to
# xmm6.
sb_numend:
    PUSH x30
    ldr r8, [r14]
    ldr t0, [r14, #T_LIT]
    cbnz t0, 1f
    ldr t0w, [r8, #N_BND]
    cbnz t0w, sb_exact
    mov eax, #1
    POP x30
    ret
1:  ldr rcx, [r14, #T_REF]          // it is one of a list when the first that begins so is no longer
    ldr rcx, [rcx]
    ldr rcx, [rcx, #E_LEN]
    mov eax, #0
    ldr t0, [r14, #T_LEN]
    cmp rcx, t0
    cset t0w, eq
    bfi rax, t0, #0, #8
    POP x30
    ret

# ---- tokens ----

# Before the first token of an answer (jc_reset) the state is made.  Clobbers rax, rcx, rdi.
sb_ready:
    adrp t1, jc_st
    ldr t0, [t1, :lo12:jc_st]
    cbnz t0, 9f
    adrp t1, sb_made
    ldr t0, [t1, :lo12:sb_made]
    cbnz t0, 9f
    mov t0, #1
    adrp t1, sb_made
    str t0, [t1, :lo12:sb_made]
    adrp t0, sb_cur
    ldr rdi, [t0, :lo12:sb_cur]
    mov ecx, #((SB_TH+T_FR)/8)
    mov eax, #0
    REP_STOSQ
    adrp t0, sb_cur
    ldr rdi, [t0, :lo12:sb_cur]
    mov t0, #1
    str t0, [rdi]
    mov t0, #1
    str t0, [rdi, #SB_N]
    adrp t0, sb_top
    ldr rax, [t0, :lo12:sb_top]
    str rax, [rdi, #(SB_TH+T_VAL)]
    adrp t0, sb_dead
    str xzr, [t0, :lo12:sb_dead]
    adrp t0, sb_asks
    str xzr, [t0, :lo12:sb_asks]
    mov t0, #1                      // (see the head of this file)
    adrp t1, tg_on
    str t0, [t1, :lo12:tg_on]
    mov t0, #1
    adrp t1, tg_st+TS_ST
    str t0, [t1, :lo12:tg_st+TS_ST]
9:  ret

# May the answer end here?  -> eax = 1 or 0.  Clobbers all caller-saved registers but xmm0 and xmm1.
sb_full:
    adrp t0, sb_cur
    ldr rsi, [t0, :lo12:sb_cur]
sb_fullat:
                                    // the state rsi
    PUSH x30
    ldr rcx, [rsi]
    mov eax, #1
    cmp rcx, #20
    b.eq 9f
    mov eax, #0
    ldr t0, [rsi, #(SB_JS+16)]
    cbnz t0, 9f
    cmp rcx, #12                    // a number that is whole
    b.eq 1f
    cmp rcx, #13
    b.eq 1f
    cmp rcx, #15
    b.eq 1f
    cmp rcx, #18
    b.ne 9f
1:  PUSH r13
    PUSH r14
    ldr r13, [rsi, #SB_N]
    add r14, rsi, #SB_TH
2:  bl sb_numend
    cbnz eax, 3f
    add r14, r14, #T_SIZE
    subs r13, r13, #1
    b.ne 2b
3:  POP r14
    POP r13
9:  POP x30
    ret

# The bytes rsi, rdx of them, behind the state rdi -> rax = the state behind them (sb_t1 or sb_t2), or 0: they
# cannot come.  Clobbers all caller-saved registers but xmm0 and xmm1.
sb_run:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rsi
    add r13, rsi, rdx
    mov rbx, rdi
    adrp t0, sb_t1
    ldr r14, [t0, :lo12:sb_t1]
    adrp t0, sb_t2
    ldr r15, [t0, :lo12:sb_t2]
1:  ldrb eax, [r12]
    mov rdi, rbx
    mov rsi, r14
    bl sb_byte
    cbz eax, 2f
    mov rbx, r14                    // the state it is in, and the other one for the next
    mov r14, r15
    mov r15, rbx
    add r12, r12, #1
    cmp r12, r13
    b.lo 1b
    mov rax, rbx
2:  POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# In dnc_tok (zzchat.s), in the place of jc_tok: may token edi come next?  -> eax = 1 or 0.  Clobbers all
# caller-saved registers but xmm0 and xmm1.
sb_tok:
    PUSH x30
    adrp t1, sb_on
    ldr t0, [t1, :lo12:sb_on]
    cbnz t0, 199f
    POP x30
    b jc_tok
199:
    PUSH rdi
    bl sb_ready
    POP rdi
    mov eax, edi
    adrp t1, jc_end1
    ldr t0, [t1, :lo12:jc_end1]
    cmp rax, t0
    b.eq 7f
    adrp t1, jc_end2
    ldr t0, [t1, :lo12:jc_end2]
    cmp rax, t0
    b.eq 7f
    adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs 8f
    adrp t0, sb_cur
    ldr rcx, [t0, :lo12:sb_cur]
    ldr t0, [rcx]
    cmp t0, #20
    b.eq 8f
    bl tok_piece
    cbz rdx, 8f
    mov rsi, rax
    adrp t1, sb_asks                // a draft is one token, but else it may be a whole vocabulary: then most of
    ldr t0, [t1, :lo12:sb_asks]
    cmp t0, #SB_ASKS
    b.hs 1f                         // them end here
    adrp t1, sb_asks
    ldr t0, [t1, :lo12:sb_asks]
    add t0, t0, #1
    adrp t2, sb_asks
    str t0, [t2, :lo12:sb_asks]
    b 5f
1:  PUSH rsi
    PUSH rdx
    bl sb_bytes
    POP rdx
    POP rsi
    cmp rdx, #1                     // one byte: that is known
    b.eq 21f
    adrp t1, sb_steps               // too much was done for this one place, while nobody else is served: of the
    ldr t0, [t1, :lo12:sb_steps]
    mov t2, #SB_STEPS
    cmp t0, t2
    b.lo 20f                        // tokens that are left only those are taken, unless nothing may come then
    adrp t1, sb_some
    ldr t0, [t1, :lo12:sb_some]
    cbnz t0, 8f
20: add rdi, rsi, rdx
    mov r8, rsi
2:  ldrb eax, [r8]
    LA t2, sb_fs
    lsr t0, rax, #5
    add t1, t2, t0, lsl #2
    ldr t3w, [t1]
    lsr t4w, t3w, eax
    tbz t4w, #0, 8f
    adrp t1, sb_blank               // what comes behind white space could have come before it
    ldr t0, [t1, :lo12:sb_blank]
    cbz t0, 5f
    cmp eax, #' '
    b.eq 3f
    cmp eax, #10
    b.eq 3f
    cmp eax, #9
    b.eq 3f
    cmp eax, #13
    b.ne 5f
3:  add r8, r8, #1
    cmp r8, rdi
    b.lo 2b
5:  adrp t0, sb_cur
    ldr rdi, [t0, :lo12:sb_cur]
    adrp t1, sb_asks
    ldr t0, [t1, :lo12:sb_asks]
    cmp t0, #SB_ASKS
    b.ls 6f
    PUSH rbx                        // thousands of tokens begin with the same byte: the state behind that one is kept
    PUSH r12
    PUSH r13
    mov r12, rsi
    mov r13, rdx
    ldrb ebx, [rsi]
    LA rcx, sb_slot1
    ldrb eax, [rcx, rbx]
    cbnz eax, 51f
    adrp t0, sb_nslot
    ldr rax, [t0, :lo12:sb_nslot]
    cmp rax, #SB_SLOTS
    b.hs 53f
    mov t0, #SB_SIZE
    mul rsi, rax, t0
    adrp t1, sb_slots
    ldr t0, [t1, :lo12:sb_slots]
    add rsi, rsi, t0
    mov eax, ebx
    bl sb_byte
    cbz eax, 54f                    // (it may come: sb_fs)
    adrp t0, sb_nslot
    ldr rax, [t0, :lo12:sb_nslot]
    add rax, rax, #1
    adrp t0, sb_nslot
    str rax, [t0, :lo12:sb_nslot]
    LA rcx, sb_slot1
    strb eax, [rcx, rbx]
51: sub eax, eax, #1
    mov t0, #SB_SIZE
    mul rdi, rax, t0
    adrp t1, sb_slots
    ldr t0, [t1, :lo12:sb_slots]
    add rdi, rdi, t0
    add r12, r12, #1
    sub r13, r13, #1
53: mov rsi, r12
    mov rdx, r13
    POP r13
    POP r12
    POP rbx
6:  bl sb_run
    cmp rax, #0
    cset eax, ne
    adrp t1, sb_some
    ldr t0, [t1, :lo12:sb_some]
    orr t0, t0, rax
    adrp t2, sb_some
    str t0, [t2, :lo12:sb_some]
    POP x30
    ret
21: ldrb ecx, [rsi]
    LA t2, sb_fs
    lsr t0, rcx, #5
    add t1, t2, t0, lsl #2
    ldr t3w, [t1]
    lsr t4w, t3w, ecx
    tbz t4w, #0, 8f
    mov eax, #1
    POP x30
    ret
54: POP r13
    POP r12
    POP rbx
    POP x30
    ret
7:  adrp t1, sb_dead
    ldr t0, [t1, :lo12:sb_dead]
    cbnz t0, 199f
    POP x30
    b sb_full
199:
    mov eax, #1
    POP x30
    ret
8:  mov eax, #0
    POP x30
    ret

# In dnc_take, in the place of tg_take: token edi was chosen.  jc_st goes with it: src/zzwith.s asks it whether the
# answer is complete.  Clobbers all caller-saved registers.
sb_take:
    PUSH x30
    mov eax, edi
    adrp t1, jc_end1
    ldr t0, [t1, :lo12:jc_end1]
    cmp rax, t0
    b.eq 9f
    adrp t1, jc_end2
    ldr t0, [t1, :lo12:jc_end2]
    cmp rax, t0
    b.eq 9f
    adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    cmp rax, t0
    b.hs 9f
    bl tok_piece
    cbz rdx, 9f
    mov rsi, rax
    adrp t0, sb_cur
    ldr rdi, [t0, :lo12:sb_cur]
    bl sb_run
    cbz rax, 9f
    adrp t0, sb_made                // (the next time there is none it is another answer)
    str xzr, [t0, :lo12:sb_made]
    adrp t0, sb_asks
    str xzr, [t0, :lo12:sb_asks]
    adrp t0, sb_dead
    str xzr, [t0, :lo12:sb_dead]
    adrp t0, sb_cur                 // the two change their places
    ldr rcx, [t0, :lo12:sb_cur]
    adrp t0, sb_cur
    str rax, [t0, :lo12:sb_cur]
    adrp t1, sb_t1
    ldr t0, [t1, :lo12:sb_t1]
    cmp rax, t0
    b.ne 1f
    adrp t0, sb_t1
    str rcx, [t0, :lo12:sb_t1]
    b 2f
1:  adrp t0, sb_t2
    str rcx, [t0, :lo12:sb_t2]
2:  mov rsi, rax
    LA rdi, jc_st
    mov ecx, #7
    REP_MOVSQ
9:  POP x30
    ret

# In dnc_first, in the place of tg_first and jt_first: the bytes that may come next into tg_fs.  Clobbers all
# caller-saved registers.
sb_first:
    PUSH x30
    LA t1, tok_fb
    ldr t0, [t1]
    cbnz t0, 1f
    adrp t0, tg_st+TS_ST            // the table of the first bytes is made there
    str xzr, [t0, :lo12:tg_st+TS_ST]
    bl tg_first
    mov t0, #1
    adrp t1, tg_st+TS_ST
    str t0, [t1, :lo12:tg_st+TS_ST]
1:  bl sb_ready
    bl sb_bytes
    LA rsi, sb_fs
    LA rdi, tg_fs
    mov ecx, #4
    REP_MOVSQ
    POP x30
    ret

# The bytes that are tokens, among those before jc_spec that are no marks (dnc_tok), into sb_lone: of a vocabulary that
# is once.  Clobbers all caller-saved registers but xmm0 and xmm1.
sb_alone:
    PUSH x30
    adrp t1, sb_known
    ldr t0, [t1, :lo12:sb_known]
    cbnz t0, 9f
    PUSH rbx
    PUSH r12
    adrp t0, n_vocab
    ldr r12, [t0, :lo12:n_vocab]
    adrp t0, jc_spec
    ldr rax, [t0, :lo12:jc_spec]
    cmp r12, rax
    csel r12, rax, r12, hi
    mov ebx, #0
1:  cmp rbx, r12
    b.hs 3f
    mov edi, ebx
    bl tok_piece
    cmp rdx, #1
    b.ne 2f
    ldrb eax, [rax]
    adrp t0, dnc_types
    ldr rcx, [t0, :lo12:dnc_types]
    cbz rcx, 11f
    ldr ecx, [rcx, rbx, lsl #2]
    cmp ecx, #1
    b.eq 11f
    cmp ecx, #6
    b.ne 2f
11: LA t2, sb_lone
    lsr t0, rax, #5
    add t1, t2, t0, lsl #2
    ldr t3w, [t1]
    mov t4w, #1
    lsl t4w, t4w, eax
    orr t3w, t3w, t4w
    str t3w, [t1]
    mov t0, #1
    adrp t1, sb_known
    str t0, [t1, :lo12:sb_known]
2:  add ebx, ebx, #1
    b 1b
3:  POP r12
    POP rbx
9:  POP x30
    ret

# The bytes that may come behind the tokens so far into sb_fs, unless they are there; sb_dead when there is none.
# Clobbers all caller-saved registers but xmm0 and xmm1.
sb_bytes:
    PUSH x30
    adrp t1, sb_asks
    ldr t0, [t1, :lo12:sb_asks]
    cmp t0, #(SB_ASKS + 1)
    b.eq 9f
    mov t0, #(SB_ASKS + 1)
    adrp t1, sb_asks
    str t0, [t1, :lo12:sb_asks]
    bl sb_alone
    adrp t0, sb_nslot
    str xzr, [t0, :lo12:sb_nslot]
    LA rdi, sb_slot1
    mov ecx, #32
    mov eax, #0
    REP_STOSQ
    PUSH rbx
    PUSH r12
    PUSH r13
    LA r12, sb_fs
    mov eax, #0
    str rax, [r12]
    str rax, [r12, #8]
    str rax, [r12, #16]
    str rax, [r12, #24]
    mov r13d, #1                    // r13 = 1: none yet
    mov ebx, #0
2:  adrp t0, sb_cur
    ldr rdi, [t0, :lo12:sb_cur]
    adrp t0, sb_t1
    ldr rsi, [t0, :lo12:sb_t1]
    mov eax, ebx
    bl sb_byte
    cbz eax, 3f
    mov r13d, #0
    lsr t0, rbx, #5
    add t1, r12, t0, lsl #2
    ldr t2w, [t1]
    mov t3w, #1
    lsl t3w, t3w, ebx
    orr t2w, t2w, t3w
    str t2w, [t1]
3:  add ebx, ebx, #1
    cmp ebx, #256
    b.lo 2b
    adrp t0, sb_dead
    str r13, [t0, :lo12:sb_dead]
    adrp t0, sb_cur                 // white space is text in a string and in a listed value, which is written as it was
    ldr rsi, [t0, :lo12:sb_cur]
    mov eax, #0                     // listed
    ldr t0, [rsi]
    cmp t0, #7
    b.eq 5f
    ldr rcx, [rsi, #SB_N]
    add rdx, rsi, #SB_TH
4:  ldr t0, [rdx, #T_LIT]
    cbnz t0, 5f
    add rdx, rdx, #T_SIZE
    subs rcx, rcx, #1
    b.ne 4b
    mov eax, #1
5:  adrp t0, sb_blank
    str rax, [t0, :lo12:sb_blank]
    adrp t0, sb_steps
    str xzr, [t0, :lo12:sb_steps]
    LA rcx, sb_lone                 // one that may come and is a token?
    mov eax, #0
    mov edx, #4
6:  add t0, r12, rdx, lsl #3
    ldr rsi, [t0, #-8]
    add t1, rcx, rdx, lsl #3
    ldr t0, [t1, #-8]
    and rsi, rsi, t0
    orr rax, rax, rsi
    subs edx, edx, #1
    b.ne 6b
    adrp t0, sb_some
    str rax, [t0, :lo12:sb_some]
    POP r13
    POP r12
    POP rbx
9:  POP x30
    ret
