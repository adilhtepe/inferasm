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
#   sb_msgs     for sy_msgs (zzsys.s): the schema of the request, or status 400
#   sb_tok, sb_take, sb_first   in the place of jc_tok, jc_take and tg_first, which they go to when
#               the answer has no schema (dnc_* in zzchat.s, through which the sampler comes here)
#   sb_open     the schema at rsi, for sb_msgs and tests/schema_driver.s
#   sa_begin, sa_tool   for jt_begin (zzcall.s): the tools of a request, whose arguments are held to their schemas in
#               the same way, and sa_byte for jt_one: one byte of them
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

.equ SB_MAX, 64                     # readings at a time
.equ SB_SLOTS, 24                   # states behind the first byte of a token that are kept
.equ SB_ROOM, (4 << 20) + SB_SLOTS*SB_SIZE      # bytes for the states and the nodes
.equ SB_TEXT, 256 << 10             # bytes the schema may have
.equ SB_NODES, 4096
.equ SB_FILLS, 16384                # texts put into nodes ($ref: the same one again and again)
.equ SB_DEEP, 256                   # of them, and of choices, one in the other without a value between
.equ SB_VALUES, 32768               # listed values, those of a choice once for each of its members
.equ SB_WORK, 64 << 20              # steps for the nodes: bytes looked at, those of an object put into one eightfold,
                                    # and entries of lists gone through
.equ SB_ENTS, 256                   # properties in the list of a node, those counted that a choice has changed: never so
                                    # many, since sb_fewer leaves one of each
.equ SB_ALSO, 64                    # schemas that hold together for one value
.equ SB_STEPS, 24 << 20             # steps for the tokens asked about before one is chosen
.equ SB_ASKS, 8                     # questions before the bytes that may come next are looked for
.equ SB_DIGITS, 15                  # of a number with bounds: a double has them all

.equ N_NEXT, 0                      # a node: the one made before it,
.equ N_TEXT, 8                      # the text it was made of (0: put together of several),
.equ N_PROPS, 16                    # its properties, the last first (E_*),
.equ N_REQ, 24                      # which of them must be there (bits),
.equ N_ADDL, 32                     # the node of a property that is none of them, 0 = there is none,
.equ N_ITEMS, 40                    # of an item,
.equ N_PFX, 48                      # and those of the first items (an array of N_NPFX),
.equ N_ENUM, 56                     # the values it can have (an array of N_NENUM E_*, in the order of their bytes),
.equ N_ALTS, 64                     # N_NALT nodes, of which it is one,
.equ N_ANY, 72                      # and before they are made the text of anyOf,
.equ N_MIN, 80                      # the bounds of a number (doubles),
.equ N_MAX, 88
.equ N_MINI, 96                     # of the number of items,
.equ N_MAXI, 104
.equ N_MINL, 112                    # and of the characters of a text
.equ N_MAXL, 120
.equ N_NPFX, 128
.equ N_NALT, 132
.equ N_NPROP, 136
.equ N_TYPES, 140                   # the types as jt_kind has them, and 1: a number may have a fraction
.equ N_BND, 144                     # 1: a number has bounds, 2: more than N_MIN, 4: less than N_MAX
.equ N_FLAGS, 148                   # NF_*
.equ N_NEED, 152                    # containers inside each other a value has at least (SB_NEVER: there is no value),
.equ N_NEEDO, 156                   # an object,
.equ N_NEEDA, 160                   # an array
.equ N_NENUM, 164
.equ N_ADDS, 168                    # what its objects say of other properties (R_*)
.equ N_NENT, 176                    # entries in N_PROPS
.equ N_BEG, 180                     # the bytes a value can begin with (bits as sb_begins has them)
.equ N_ITEMX, 184                   # what describes an item (X_*, as E_TEXT), of which N_ITEMS is made
.equ N_TODO, 192                    # while it is not filled: the next of those,
.equ N_OF, 200                      # and the schemas it is made of (X_*, 0: N_TEXT)
.equ N_SIZE, 208
.equ NF_ENUM, 4                     # N_ENUM is given
.equ NF_PROP, 8                     # there are "properties", if only none
.equ NF_OTHER, 16                   # something is said of others, if only that they may be anything
.equ SB_NEVER, 99

.equ E_NEXT, 0                      # a property or a value of enum: the next (of values: until they are in order),
.equ E_PTR, 8                       # the name behind its quotation mark, with the one that ends it; or the value;
.equ E_LEN, 16                      # both as this server writes JSON (js_copy)
.equ E_NODE, 24
.equ E_TEXT, 32                     # what describes it (X_*, the last first; 0: only "required" names it),
.equ E_BIT, 40                      # its bit; of a value: the containers inside each other
.equ E_OWN, 44                      # the node it was made for (the low half of its address)
.equ E_SIZE, 48

.equ X_NEXT, 0                      # a schema and those behind it, which hold together: they stay as they are, so
.equ X_TEXT, 8                      # several properties may have the end of a list in common
.equ X_NODE, 16                     # the node of all from here on, or 0: not made yet
.equ X_SIZE, 24

.equ Y_NEXT, 0                      # a node of several schemas that hold together:
.equ Y_SUM, 8                       # the sum of their addresses,
.equ Y_LIST, 16                     # and they (X_*)
.equ Y_SIZE, 24

.equ R_NEXT, 0                      # an object of the schema with additionalProperties or patternProperties:
.equ R_MASK, 8                      # the properties it describes itself (bits); of all others
.equ R_TEXT, 16                     # this schema holds (0: none),
.equ R_PAT, 24                      # and that of its pattern, when it has one
.equ R_FLAGS, 32                    # 1: it has patterns, 2: false
.equ R_SIZE, 40

.equ FF_TYPES, 0                    # of one object while it is put into a node: the types it names,
.equ FF_NULL, 8                     # and null with them,
.equ FF_ITEMS, 16                   # N_ITEMX when all of it is of this object: another part has added to it when it is
                                    # not this any more,
.equ FF_TEXT, 24                    # its text,
.equ FF_MASK, 32                    # the properties it describes (bits),
.equ FF_ADDL, 40                    # what it says of others (a text, or 0),
.equ FF_PAT, 48                     # and its patternProperties: the schema of the one there is, 1: several, 0: none
.equ FF_ONCE, 56                    # 1: additionalItems was seen, 2: exclusiveMinimum: true, 4: exclusiveMaximum: true,
                                    # 8: the first items (N_PFX) are of this object
.equ FF_SIZE, 64

.equ T_VAL, 0                       # a reading: the node of the value that comes or is read (0: an item comes),
.equ T_LIT, 8                       # 1: it is one of N_ENUM, 2: and a number,
.equ T_REF, 16                      # a name (E_*) that begins as what is there, or the place of the first such value in
                                    # N_ENUM,
.equ T_LEN, 24                      # of which so many bytes are there (-1: a name that is none of them); or digits,
.equ T_CNT, 32                      # the characters of a text,
.equ T_NUM, 40                      # the digits of a number; in a name: all that begin so (bits); in a listed value: the
                                    # place behind the last one that does
.equ T_FRAC, 48                     # those behind the point and 1, or 0,
.equ T_NEG, 56
.equ T_FR, 64                       # and for each open container:
.equ F_NODE, 0
.equ F_SEEN, 8                      # the properties given,
.equ F_CNT, 16                      # the items begun
.equ F_SIZE, 24
.equ T_SIZE, T_FR + JC_DEPTH*F_SIZE

.equ SB_JS, 0                       # a state: that of jc_step,
.equ SB_N, 56                       # the number of readings,
.equ SB_TH, 64                      # the readings
.equ SB_SIZE, SB_TH + SB_MAX*T_SIZE

.equ SV_M0, 0                       # of one byte: the mode of jc_step before it and behind it,
.equ SV_M1, 8
.equ SV_D0, 16                      # the open containers,
.equ SV_D1, 24
.equ SV_KEY, 32                     # whether the string is a name,
.equ SV_CNT, 40                     # and the digits of \u that are still to come
.equ SV_BEG, 48                     # where a value may begin: the bit of the byte in N_BEG, or 0
.equ SV_SIZE, 56

.section fbss,"aw",@nobits          # per request that runs, see fiber.s: each has a room of its own
.balign 8
sb_on:      .skip 8                 # the answer has a schema
sb_cur:     .skip 8                 # the state behind the tokens so far, and two others
sb_t1:      .skip 8
sb_t2:      .skip 8
sb_ptr:     .skip 8                 # where the next node goes,
sb_end:     .skip 8                 # and the end of the room
sb_root:    .skip 8                 # the text of the schema
sb_top:     .skip 8                 # its node
sb_nodes:   .skip 8                 # the node made last
sb_sets:    .skip 8                 # the last one made of several schemas (Y_*)
sb_any:     .skip 8                 # the one of any value
sb_err:     .skip 8                 # what is wrong with the schema, or 0
sb_nn:      .skip 4                 # nodes,
sb_nf:      .skip 4                 # texts put into them,
sb_deep:    .skip 4                 # and how many of them are open
sb_nv:      .skip 4                 # listed values
sb_work:    .skip 8                 # steps (SB_WORK)
sb_todo:    .skip 8                 # the nodes that are not filled (N_TODO)
sb_made:    .skip 8                 # the state before the first token is there
sb_dead:    .skip 8                 # no byte may come (there is no such state: a guard): then the answer may end
sb_asks:    .skip 8                 # tokens asked about since the last one was taken; SB_ASKS + 1: the bytes that
sb_fs:      .skip 32                # may come next are here,
sb_blank:   .skip 8                 # and 1: white space changes no reading,
sb_slots:   .skip 8                 # the states that are kept behind one of them,
sb_nslot:   .skip 8                 # how many there are,
sb_slot1:   .skip 256               # and for each byte the number of its own, from 1, or 0
sb_steps:   .skip 8                 # steps for the tokens since then (SB_STEPS),
sb_some:    .skip 8                 # and whether there is one that may come: one asked about, or one of these:
sb_lone:    .skip 32                # the bytes that are a token by themselves,
sb_known:   .skip 8                 # once they have been looked for
sb_lim:     .skip 8                 # containers inside each other that an answer may have (JC_DEPTH), or arguments
sa_on:      .skip 8                 # calls are held to schemas: one of these two is there
sa_tops:    .skip 8                 # for each tool of the grammar of calls the node of its arguments, or 0; 0: none has one
sa_pars:    .skip 8                 # and for each parameter, where the calls are XML
sa_back:    .skip 32                # what sa_undo gives back
sa_raw:     .skip 8                 # 1: the bytes for sa_byte are those of a text, not of JSON
sa_seq:     .skip 8                 # one of them, as JSON writes it (esc_put: the listed values are written so, too)
sa_tmp:     .skip 8                 # four states: two for sa_seq, two for sa_text
sa_at:      .skip 8                 # the tool of the request that is looked at, from 1
sa_atp:     .skip 8                 # its parameter, from 1; 0: all of them (JSON)
sa_down:    .skip 8                 # how many tools (parameters) are held to their types only, for rq_types (zreq.s)
sa_dwhy:    .skip 8                 # why the first of them is, and
sa_dat:     .skip 8                 # its two numbers
sa_datp:    .skip 8
sa_key:     .skip 256               # the name of a parameter of the request, decoded
sa_endk:    .skip 8                 # what sa_ending says of the parameters of this tool, or -1: not asked yet

.section zcode,"ax",@progbits
.balign 32
.globl sb_on, sb_msgs, sb_tok, sb_take, sb_first, sb_open, sb_given, sa_begin, sa_tool, sa_at, sa_down, sa_dwhy, sa_dat, sa_datp, sa_tops, sa_byte, sa_held, sa_fresh, sa_first, sa_spent
.globl sa_on, sa_build, sa_params, sa_pars, sa_par, sa_text, sa_late, sa_step, sa_gtext, sa_gend, sg_tok, sg_take, sg_first
.globl sb_byte, sb_cur, sb_t1, sb_asks, sb_made, sb_ready, sb_full, sb_steps, sb_known    # tests/schema_driver.s
.globl sb_some                          # zzcall.s

.balign 4
sb_tab:                             # what the names of sb_keys go to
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
sb_kfmt:    .asciz "response_format"
sb_kjs:     .asciz "json_schema"
sb_kschema: .asciz "schema"
sb_j1:      .asciz "{\"error\":{\"message\":\"response_format: "
sb_j0:      .asciz "{\"error\":{\"message\":\""
sb_j2:      .asciz "\",\"type\":\"invalid_request_error\"}}"
sb_e1:      .asciz "a schema is an object, true or false, and what it describes a value with has the form JSON Schema gives it"
sb_e2:      .asciz "a $ref of the schema leads nowhere (it begins with # and names a place in the schema)"
sb_e3:      .asciz "the schema is too large, or refers to itself without an end"
sb_e4:      .asciz "nothing fits the schema (a number with bounds has at most 15 digits here, and no exponent)"
sb_e5:      .asciz "the schema describes one value twice in a way that is not put together here (two of anyOf and oneOf, of enum and const, or of items)"
sb_e6:      .asciz "the schema names a type that JSON does not have"
sb_e7:      .asciz "an object of the schema has more than 64 properties"
sb_e8:      .asciz "the schema is not UTF-8"
sa_w1:      .asciz "a value that may be a text and something else than null is not told apart before its end"
sa_w2:      .asciz "the template writes the texts of a call in quotation marks"
sa_w4:      .asciz "the schema is too large, refers to itself without an end, or finds no room behind those before it"
sa_w5:      .asciz "nothing that may stand there fits the schema (a number with bounds has at most 15 digits here, and no exponent)"
sa_w3:      .asciz "the schema has /param, ]]> or an escape of one of their characters in it, so a text could not be ended"
sb_never:   .asciz "false"          # a schema
.balign 8
sb_pow:     .quad 1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000, 1000000000
            .quad 10000000000, 100000000000, 1000000000000, 10000000000000, 100000000000000, 1000000000000000
sb_ninf:    .quad 0xfff0000000000000
sb_pinf:    .quad 0x7ff0000000000000
sb_far:     .double 1e15            # bounds beyond it: more digits than are followed
sb_1e9:     .double 1e9
sb_ten:     .double 10.0
sb_one:     .double 1.0
sb_1e22:    .double 1e22
sb_begins:  .ascii "0123456789-\"{[tfn"     # bytes a value begins with
.equ SB_BEGINS, . - sb_begins
.balign 8

# ---- the request ----

# From sy_msgs, in the place of js_get for "messages" (rsi = the request, rdi = the key), with the
# return address of its call on the stack: the schema of the answer first.  One that cannot be
# kept to is status 400, and chat_complete, whose five registers are on the stack, ends.
# -> rax as js_get.  Clobbers rcx, rdx, rsi, r8, r9, r10, r11.
sb_msgs:
    push rsi
    push rdi
    call lp_begin                   # (and what the request says of logprobs: zzlogp.s)
    test rax, rax
    jnz 1f
    mov rdi, [rsp]
    mov rsi, [rsp+8]
    call sb_begin
1:
    pop rdi
    pop rsi
    test rax, rax
    jz js_get
    add rsp, 8
    push rax
    call rb_reset
    lea rsi, [rip+sb_j1]
    cmp qword ptr [rip+lp_bad], 0
    je 2f
    lea rsi, [rip+sb_j0]
2:  call rb_cstr
    pop rsi
    call rb_cstr
    lea rsi, [rip+sb_j2]
    call rb_cstr
    lea rdi, [rip+st_400]
    call http_reply
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The schema of the request rsi: "json_schema": {"schema": ...} in "response_format", or "schema" in it.
# -> rax = its text, or 0.  Clobbers all caller-saved registers.
sb_given:
    lea rdi, [rip+sb_kfmt]
    call js_get
    test rax, rax
    jz 8f
    push rax
    mov rsi, rax
    lea rdi, [rip+sb_kjs]
    call js_get
    mov rsi, rax
    test rax, rax
    jz 1f
    cmp byte ptr [rsi], '{'
    jne 1f
    lea rdi, [rip+sb_kschema]
    call js_get
    test rax, rax
    jnz 2f
1:  mov rsi, [rsp]
    lea rdi, [rip+sb_kschema]
    call js_get
2:  add rsp, 8
    test rax, rax
    jz 8f
    cmp byte ptr [rax], 'n'         # null: none
    je 8f
    ret
8:  xor eax, eax
    ret

# It is made ready for the answer, when that is to be JSON.  -> rax = 0, or what is wrong.  Clobbers all caller-saved
# registers.
sb_begin:
    cmp qword ptr [rip+jc_on], 0
    je 8f
    call sb_given
    mov rsi, rax
    test rax, rax
    jnz sb_open
8:  xor eax, eax
    ret

# The schema rsi for the answers from now on -> rax = 0, or what is wrong with it.  Clobbers all caller-saved
# registers.
sb_open:
    push rbx
    push rsi
    mov eax, JC_DEPTH
    call sb_clean
    mov rsi, [rsp]
    call sb_schema
    mov rcx, [rip+sb_err]
    test rcx, rcx
    jnz 1f
    mov [rip+sb_top], rax
    mov qword ptr [rip+sb_on], 1
1:  mov rax, rcx
    pop rsi
    pop rbx
    ret

# Room for nodes, and none yet; a value may have eax containers inside each other.  Clobbers all caller-saved registers.
sb_clean:
    mov [rip+sb_lim], rax
    cmp qword ptr [rip+sb_cur], 0
    jne 1f
    mov edi, SB_ROOM
    call alloc
    mov [rip+sb_slots], rax
    lea rcx, [rax+SB_ROOM-4096]     # (behind the end: for what found no room)
    mov [rip+sb_end], rcx
    add rax, SB_SLOTS*SB_SIZE
    mov [rip+sb_cur], rax
    lea rcx, [rax+SB_SIZE]
    mov [rip+sb_t1], rcx
    lea rcx, [rcx+SB_SIZE]
    mov [rip+sb_t2], rcx
1:  mov rax, [rip+sb_cur]           # the nodes begin behind the last of the three
    mov rcx, [rip+sb_t1]
    cmp rcx, rax
    cmova rax, rcx
    mov rcx, [rip+sb_t2]
    cmp rcx, rax
    cmova rax, rcx
    add rax, SB_SIZE
    mov [rip+sb_ptr], rax
    xor eax, eax
    mov [rip+sb_on], rax
    mov [rip+sa_on], rax
    mov [rip+sa_tops], rax
    mov [rip+sa_pars], rax
    mov [rip+sa_at], rax
    mov [rip+sa_atp], rax
    mov [rip+sa_down], rax
    mov [rip+sb_err], rax
    mov [rip+sb_nodes], rax
    mov [rip+sb_made], rax
    mov [rip+sb_nn], eax
    mov [rip+sb_nf], eax
    mov [rip+sb_deep], eax
    mov [rip+sb_nv], eax
    mov [rip+sb_work], rax
    call sb_empty                   # any value: its items and its properties are any value
    mov [rip+sb_any], rax
    mov [rax+N_ITEMS], rax
    mov [rax+N_ADDL], rax
    mov dword ptr [rax+N_BEG], (1 << SB_BEGINS) - 1
    jmp sb_needs

# The schema rsi -> rax = its node, unless sb_err says what is wrong with it.  It has no nodes in common with one before
# it but sb_any.  sb_part: it is a part of the schema rdi, which "$ref" speaks of.  Clobbers all caller-saved registers.
sb_schema:
    mov rdi, rsi
sb_part:
    push rbx
    push rsi
    xor eax, eax
    mov [rip+sb_nodes], rax
    mov [rip+sb_sets], rax
    mov [rip+sb_todo], rax
    mov [rip+sb_deep], eax
    mov [rip+sb_root], rdi
    call js_skip
    mov rdx, rax
    mov rsi, [rsp]
    sub rax, rsi
    cmp rax, SB_TEXT
    ja 7f
    call sb_utf8
    lea rcx, [rip+sb_e8]
    test eax, eax
    jz 6f
    mov rsi, [rsp]
    call sb_node
    mov rbx, rax
    call sb_make
    cmp qword ptr [rip+sb_err], 0
    jne 8f
    call sb_needs
    cmp qword ptr [rip+sb_err], 0
    jne 8f
    lea rcx, [rip+sb_e4]
    mov eax, [rbx+N_NEED]
    cmp rax, [rip+sb_lim]
    ja 6f
    jmp 8f
7:  lea rcx, [rip+sb_e3]
6:  mov [rip+sb_err], rcx
8:  mov rax, rbx
    pop rsi
    pop rbx
    ret

# ---- the arguments of a call ----

# From jt_begin, for the rdi tools of the grammar of calls, before sa_tool for each.  Clobbers all caller-saved registers.
sa_begin:
    cmp qword ptr [rip+sb_on], 0    # (the answer has a schema of its own: then there are no calls)
    jne 9f
    push rdi
    mov eax, JC_DEPTH-1             # an object stands around them (jt_one)
    call sb_clean
    pop rdi
    shl rdi, 3
    call sb_alloc
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    mov [rip+sa_tops], rax
    mov qword ptr [rip+sa_on], 1
    jmp sa_fresh
9:  ret

# The nodes made from here on may be given back (sa_undo): what they took is free then, but not the steps.  Both clobber rax.
sa_mark:
    mov rax, [rip+sb_ptr]
    mov [rip+sa_back], rax
    mov eax, [rip+sb_nn]
    mov [rip+sa_back+8], rax
    mov eax, [rip+sb_nf]
    mov [rip+sa_back+16], rax
    mov eax, [rip+sb_nv]
    mov [rip+sa_back+24], rax
    ret
sa_undo:
    mov qword ptr [rip+sb_err], 0
    mov rax, [rip+sa_back]
    mov [rip+sb_ptr], rax
    mov rax, [rip+sa_back+8]
    mov [rip+sb_nn], eax
    mov rax, [rip+sa_back+16]
    mov [rip+sb_nf], eax
    mov rax, [rip+sa_back+24]
    mov [rip+sb_nv], eax
    ret

# May a value of the node rax begin with the byte cl?  -> eax = 1 or 0.  No answer has begun: the states are free.
# Clobbers all caller-saved registers.
sa_opens:
    push rcx
    mov rdi, [rip+sb_cur]
    call sa_start
    mov rdi, [rip+sb_cur]
    mov rsi, [rip+sb_t1]
    pop rax
    jmp sb_byte

# The arguments of the tool rdi are to fit the schema rsi (its "parameters").  One that cannot be kept to, or that no object
# fits, is no error: the grammar of calls then holds them to the names and the types, as it did before there was this.
# Clobbers all caller-saved registers.
sa_tool:
    cmp qword ptr [rip+sa_tops], 0
    jne 0f
    ret
0:
    push rbx
    mov rbx, rdi
    call sa_mark
    call sb_schema
    cmp qword ptr [rip+sb_err], 0
    jne 1f
    push rax
    mov ecx, '{'
    call sa_opens
    pop rcx
    test eax, eax
    jz 1f
    mov rax, [rip+sa_tops]
    mov [rax+rbx*8], rcx
    pop rbx
    ret
1:  pop rbx
# The tool (parameter) at hand is held to its types only: for what is in sb_err, or since nothing fits (sa_fell: for the
# text rcx).  What it took is given back.  Clobbers rax, rcx.
sa_fall:
    mov rcx, [rip+sb_err]
    lea rax, [rip+sb_e3]
    cmp rcx, rax
    je 1f
    test rcx, rcx
    jnz sa_fell
    lea rcx, [rip+sa_w5]
    jmp sa_fell
1:  lea rcx, [rip+sa_w4]            # (all of a request share the room)
sa_fell:
    mov rax, [rip+sa_down]
    inc qword ptr [rip+sa_down]
    test rax, rax
    jnz sa_undo
    mov [rip+sa_dwhy], rcx
    mov rax, [rip+sa_at]
    mov [rip+sa_dat], rax
    mov rax, [rip+sa_atp]
    mov [rip+sa_datp], rax
    jmp sa_undo

# The state rdi before a value of the node rax.  Clobbers rcx.
sa_start:
    push rdi
    push rax
    mov ecx, (SB_TH+T_FR)/8
    xor eax, eax
    rep stosq
    pop rax
    pop rdi
    mov qword ptr [rdi+SB_JS], JM_VALUE
    mov qword ptr [rdi+SB_N], 1
    mov [rdi+SB_TH+T_VAL], rax
    ret

# A state that is neither rdi nor that of tg_st -> rsi.  Clobbers rcx.
sa_place:
    mov rcx, [rip+tg_st+TS_SB]
    mov rsi, [rip+sb_cur]
    cmp rsi, rdi
    je 1f
    cmp rsi, rcx
    jne 9f
1:  mov rsi, [rip+sb_t1]
    cmp rsi, rdi
    je 2f
    cmp rsi, rcx
    jne 9f
2:  mov rsi, [rip+sb_t2]
9:  ret

# May the byte al come in the arguments, for the reader of calls r8 (tg_st, or a copy of it)?  rdx = their node: it is the first, else 0.
# -> eax = 1 or 0.  The state behind it never takes the place of the one of tg_st, so a copy that is thrown away leaves
# nothing.  Thousands of tokens begin with the same byte: the state behind that one is kept (sb_slots), as in sb_tok.
# Keeps rbx, r8, r9, r11, r12.  Clobbers all other caller-saved registers but xmm0 and xmm1.
sa_byte:
    push r8
    push r9
    push r11
    push rax
    test rdx, rdx
    jz 1f
    xor edi, edi
    call sa_place
    mov [r8+TS_SB], rsi
    mov rdi, rsi
    mov rax, rdx
    call sa_start
1:  mov rdi, [r8+TS_SB]
    lea rcx, [rip+tg_tmp]           # the first byte of a token that is asked about?
    cmp r8, rcx
    jne 3f
    cmp rdi, [rip+tg_st+TS_SB]
    jne 3f
    movzx eax, byte ptr [rsp]
    lea rcx, [rip+sb_slot1]
    movzx ecx, byte ptr [rcx+rax]
    mov eax, 1
    test ecx, ecx
    jnz 2f
    mov rsi, [rip+sb_nslot]
    cmp rsi, SB_SLOTS
    jae 3f
    imul rsi, rsi, SB_SIZE
    add rsi, [rip+sb_slots]
    mov [r8+TS_SB], rsi
    mov rax, [rsp]
    call sa_put
    test eax, eax
    jz 4f
    mov rdx, [rip+sb_nslot]
    inc rdx
    mov [rip+sb_nslot], rdx
    movzx esi, byte ptr [rsp]
    lea rcx, [rip+sb_slot1]
    mov [rcx+rsi], dl
    jmp 4f
2:  dec ecx
    imul rcx, rcx, SB_SIZE
    add rcx, [rip+sb_slots]
    mov [r8+TS_SB], rcx
    jmp 4f
3:  call sa_place
    mov [r8+TS_SB], rsi
    mov rax, [rsp]
    call sa_put
4:  add rsp, 8
    pop r11
    pop r9
    pop r8
    ret

# A token was chosen, or a request begins: nothing is known of the place behind it.  Clobbers rax, rcx, rdi.
sa_fresh:
    lea rdi, [rip+sb_slot1]
    mov ecx, 32
    xor eax, eax
    rep stosq
    mov [rip+sb_nslot], rax
    mov [rip+sb_steps], rax
    mov [rip+sb_some], rax
    ret

# Is what the tool of the reader r8 gets held to its schema?  -> ZF clear: yes, rcx = its node.  Clobbers rax.
sa_held:
    mov rcx, [rip+sa_tops]
    test rcx, rcx
    jz 9f
    mov rax, [r8+TS_TOOL]
    mov rcx, [rcx+rax*8]
9:  test rcx, rcx
    ret

# Behind jt_first: tg_fs has the bytes that may come next, and nobody has asked about a token yet.  Clobbers all
# caller-saved registers.
sa_first:
    cmp qword ptr [rip+sa_on], 0
    je 9f
    call sb_alone
    call sa_fresh
    lea rsi, [rip+sb_lone]
    lea rdi, [rip+tg_fs]
    xor eax, eax
    mov edx, 4
1:  mov rcx, [rsi+rdx*8-8]
    and rcx, [rdi+rdx*8-8]
    or rax, rcx
    dec edx
    jnz 1b
    mov [rip+sb_some], rax
9:  ret

# Before jt_tok or tg_tok looks at the token edi: was too much done for this place, and is it one that is passed over then
# (sb_tok)?  -> ZF clear: yes.  Keeps rdi.  Clobbers all other caller-saved registers but xmm0 and xmm1.
sa_spent:
    xor eax, eax
    cmp qword ptr [rip+sa_on], 0
    je 9f
    cmp qword ptr [rip+sb_steps], SB_STEPS
    jb 9f
    cmp qword ptr [rip+sb_some], 0
    je 9f
    mov ecx, edi
    cmp rcx, [rip+jc_spec]
    jae 9f
    push rdi
    call tok_piece
    pop rdi
    xor eax, eax
    cmp rdx, 1
    jbe 9f
    inc eax
9:  test eax, eax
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
    mov qword ptr [rip+sa_on], 0
    mov qword ptr [rip+sa_tops], 0
    mov qword ptr [rip+sa_pars], 0
    mov qword ptr [rip+sb_on], 0    # (that of the request before: sy_msgs comes behind this)
    call tg_build
    cmp qword ptr [rip+dnc_on], 0
    jne sa_none
# The parameters of the tools in the table of the grammar: which are held to their schemas.  Clobbers all caller-saved registers.
sa_params:
    cmp qword ptr [rip+tg_on], 0
    je sa_none
    cmp qword ptr [rip+sb_on], 0
    jne sa_none
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov eax, JC_DEPTH-1             # (xc_one has an object around the value)
    call sb_clean
    mov rdi, [rip+tg_np]
    shl rdi, 3
    call sb_alloc
    mov [rip+sa_pars], rax
    mov edi, 4*SB_SIZE
    call sb_alloc
    mov [rip+sa_tmp], rax
    cmp qword ptr [rip+sb_err], 0
    je 1f
    mov qword ptr [rip+sa_pars], 0
    jmp 9f
1:  mov qword ptr [rip+sa_on], 1
    call sa_fresh
    mov rbx, [rip+tg_tab]           # rbx = a tool of the table, r13 = the end of them
    mov r13, [rip+tg_nt]
    shl r13, 5
    add r13, rbx
    xor r14d, r14d                  # they are those of the request in their order, without those tg_build left out: what has
    cmp qword ptr [rip+tc_force], 2 # no name, and what is not the function of tool_choice (r14), as it is written there
    jne 1f
    mov rsi, [rip+body]
    lea rdi, [rip+k_tool_choice]
    call js_get
    mov rsi, rax
    lea rdi, [rip+k_function]
    call js_get
    mov rsi, rax
    lea rdi, [rip+k_name]
    call js_get
    mov r14, rax
1:  mov rsi, [rip+body]
    lea rdi, [rip+k_tools]
    call js_get
    mov rsi, rax
    call js_first
    mov r12, rax                    # r12 = one of the request
2:  test r12, r12
    jz 9f
    cmp rbx, r13
    jae 9f
    inc qword ptr [rip+sa_at]
    mov rsi, r12
    lea rdi, [rip+k_function]
    call js_get
    mov rbp, rax                    # rbp = the function
    test rax, rax
    cmovz rbp, r12
    mov rsi, rbp
    lea rdi, [rip+k_name]
    call js_get
    test rax, rax
    jz 4f
    cmp byte ptr [rax], '"'
    jne 4f
    test r14, r14
    jz 3f
    mov r15, rax
    mov rsi, rax
    call str_end
    sub rax, r15
    xor ecx, ecx
21: mov dl, [r15+rcx]
    cmp dl, [r14+rcx]
    jne 4f
    inc rcx
    cmp rcx, rax
    jb 21b
3:  call sa_each
    add rbx, 32
4:  mov rsi, r12
    call js_next
    mov r12, rax
    jmp 2b
9:  call rq_types
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
sa_none:
    ret

# The parameters of the tool rbx of the table, the function rbp of the request.  Clobbers all caller-saved registers.
sa_each:
    push r12
    push r13
    push r14
    push r15
    mov rsi, rbp
    lea rdi, [rip+k_parameters]
    call js_get
    test rax, rax
    jz 9f
    cmp byte ptr [rax], '{'
    jne 9f
    mov r14, rax                    # r14 = the schema they are parts of
    mov rsi, rax
    lea rdi, [rip+k_properties]
    call js_get
    test rax, rax
    jz 9f
    cmp byte ptr [rax], '{'
    jne 9f
    mov r13, rax
    mov qword ptr [rip+sa_endk], -1
    sub rsp, 2*64*8                 # for each parameter of the table its schema, and behind those its place in the request, from 1:
    mov rdi, rsp                    # no tool in the table has more
    mov ecx, 64
    xor eax, eax
    rep stosq
    mov rsi, r13
    call js_obj_first
    mov r13, rax                    # r13 = one of the request, r12 = its place there: the same as in the table,
    xor r12d, r12d
1:  test r13, r13
    jz 5f
    mov r15, r12
    cmp qword ptr [rip+dh_form], 10
    jb 4f
    mov rsi, r13                    # but where jt_once has made one of those with the same name: then the last of them holds,
    lea rdi, [rip+sa_key]           # as its types do.  (A name is at most 247 bytes, or tg_nofit was there)
    call js_str
    lea rdx, [rip+sa_key]
    sub rdi, rdx
    mov r8, rdi                     # r8 = its bytes
    mov r9d, [rbx+8]
    shl r9, 4
    add r9, [rip+tg_tab]
    add r9, TG_POFF
    xor r15d, r15d
2:  cmp r15d, [rbx+12]
    jae 4f
    cmp r8d, [r9+4]
    jne 3f
    mov ecx, r8d
    test ecx, ecx
    jz 4f
    mov esi, [r9]
    add rsi, [rip+tg_tab]
    add rsi, TG_NOFF
    lea rdi, [rip+sa_key]
    repe cmpsb
    je 4f
3:  add r9, 16
    inc r15
    jmp 2b
4:  mov rsi, r13
    call js_obj_val
    cmp r15d, [rbx+12]
    jae 41f
    mov [rsp+r15*8], rax
    lea rcx, [r12+1]
    mov [rsp+r15*8+64*8], rcx
41: mov rsi, rax
    call js_obj_next
    mov r13, rax
    inc r12
    jmp 1b
5:  xor r12d, r12d
6:  cmp r12d, [rbx+12]
    jae 8f
    mov rsi, [rsp+r12*8]
    test rsi, rsi
    jz 7f
    mov rax, [rsp+r12*8+64*8]
    mov [rip+sa_atp], rax
    mov r15d, [rbx+8]
    add r15, r12
    shl r15, 4
    add r15, [rip+tg_tab]
    add r15, TG_POFF
    call sa_one
7:  inc r12
    jmp 6b
8:  add rsp, 2*64*8
9:  pop r15
    pop r14
    pop r13
    pop r12
    ret

# The parameter r15 of the table has the schema rsi, a part of r14.  Is it held to that, its types in the table are those that a
# value of it can have; else they stay as they were.  Clobbers all caller-saved registers.
sa_one:
    push rbx
    push r12
    push r13
    mov rbx, rsi                    # rbx = the schema
    mov r13, r15
    sub r13, [rip+tg_tab]
    sub r13, TG_POFF
    shr r13, 1
    add r13, [rip+sa_pars]          # r13 = the place of its node
    mov qword ptr [r13], 0
    call sa_simple
    test eax, eax
    jnz 9f
    call sa_mark
    mov rsi, rbx
    mov rdi, r14
    call sb_part
    cmp qword ptr [rip+sb_err], 0
    jne 8f
    mov r12, rax                    # r12 = its node
    mov ecx, [rax+N_BEG]            # the types: by the bytes that a value begins with
    xor ebx, ebx
    lea rsi, [rip+sa_kinds]
    lea rdx, [rip+sb_begins]
1:  test ecx, 1
    jz 2f
    movzx eax, byte ptr [rsi]
    or ebx, eax
2:  inc rsi
    shr ecx, 1
    jnz 1b
    test ebx, ebx
    jz 8f
    test ebx, 64
    jz 7f
    mov eax, ebx                    # a text, or a text and null
    lea rcx, [rip+sa_w1]
    and eax, ~(64+32)
    jnz 81f                         # which of the types a text has is not known before its end
    cmp qword ptr [rip+dh_form], 3
    jne 4f
    lea rcx, [rip+sa_w2]
    cmp qword ptr [rip+mt_kind], 1  # (it may have quotation marks there: dh_type)
    je 81f
4:  mov rax, [rip+sa_endk]          # (once for a tool: its schema may be long, and its parameters many)
    test rax, rax
    jns 5f
    mov rsi, r14
    call sa_ending
    mov [rip+sa_endk], rax
5:  lea rcx, [rip+sa_w3]
    test eax, eax
    jnz 81f
    mov rax, r12
    mov ecx, '"'
    call sa_opens
    test eax, eax
    jz 8f
7:  mov [r13], r12
    mov [r15+8], ebx
    jmp 9f
8:  call sa_fall
    jmp 9f
81: call sa_fell
9:  pop r13
    pop r12
    pop rbx
    ret

# Does the schema rsi say nothing but one or more types of JSON, of which none is a whole number, or nothing at all?  Then the
# reader holds a value to all of it, and faster.  -> eax = 1 or 0.  Clobbers all caller-saved registers.
sa_simple:
    push rbx
    push r12
    mov eax, 1
    cmp byte ptr [rsi], 't'         # (true)
    je 9f
    cmp byte ptr [rsi], '{'
    jne 8f
    call js_obj_first
    mov rbx, rax
1:  mov eax, 1
    test rbx, rbx
    jz 9f
    lea r12, [rip+sa_words]
2:  mov rsi, rbx
    mov rdi, r12
    call js_is_str
    je 4f
3:  inc r12                         # the next word
    cmp byte ptr [r12-1], 0
    jne 3b
    cmp byte ptr [r12], 0
    jne 2b
8:  xor eax, eax
    mov [rip+sb_err], rax           # (sb_type's: sb_part will find it)
    jmp 9f
4:  mov rsi, rbx
    call js_obj_val
    lea rcx, [rip+sa_words]
    cmp r12, rcx
    jne 6f
    push rax                        # "type"
    mov rsi, rax
    call js_skip
    mov rdx, rax
    mov rsi, [rsp]
    lea rdi, [rip+sa_whole]
    call mem_find
    mov rcx, rax
    pop rax
    test rcx, rcx
    jnz 8b
    mov rsi, rax
    cmp byte ptr [rax], '['
    je 5f
    call sb_type
    test eax, eax
    jz 8b
    jmp 53f
5:  call js_first                   # a list of them
    test rax, rax
    jz 8b
    mov r12, rax
51: mov rsi, r12
    call sb_type
    test eax, eax
    jz 8b
    mov rsi, r12
    call js_next
    mov r12, rax
    test rax, rax
    jnz 51b
53: mov rsi, rbx
    call js_obj_val
6:  mov rsi, rax
    call js_obj_next
    mov rbx, rax
    jmp 1b
9:  pop r12
    pop rbx
    ret

# May a text that the schema rsi asks for have in it what ends a parameter?  Then none could be written that fits.  -> eax = 0: no.
# (An escape could hide it: one of any of these characters is taken for that.)  Clobbers all caller-saved registers.
sa_ending:
    push rbx
    push r12
    push r13
    mov r12, rsi
    call js_skip
    mov rbx, rax
    lea r13, [rip+sa_endw]
1:  mov rdi, r13
    mov rsi, r12
    mov rdx, rbx
    call mem_find
    test rax, rax
    mov eax, 1
    jnz 9f
2:  inc r13                         # the next of them
    cmp byte ptr [r13-1], 0
    jne 2b
    xor eax, eax
    cmp [r13], al
    jne 1b
9:  pop r13
    pop r12
    pop rbx
    ret

sa_kinds:   .byte 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 64, 2, 4, 16, 16, 32     # for each of sb_begins its type (schema_type)
sa_words:   .asciz "type"           # (the first)
    .asciz "description"
    .asciz "title"
    .asciz "default"
    .asciz "examples"
    .asciz "example"
    .asciz "deprecated"
    .asciz "$comment"
    .byte 0
sa_whole:   .asciz "integer"
sa_endw:    .asciz "/param"
    .asciz "]]>"                    # (MiniCPM5's, in <![CDATA[)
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
sa_par:
    push rax
    mov qword ptr [r8+TS_NODE], 0
    mov rcx, [rip+sa_pars]
    test rcx, rcx
    jz 9f
    mov rdx, [rcx+rax*8]
    test rdx, rdx
    jz 9f
    mov [r8+TS_NODE], rdx
    shl rax, 4
    add rax, [rip+tg_tab]
    mov ecx, [rax+TG_POFF+8]
    test ecx, 64
    jz 9f                           # (JSON: its first byte is not there yet)
    mov rax, -1
    xor esi, esi
    test ecx, 32
    cmovnz rax, rsi
    mov [r8+TS_NUL], rax
    mov al, '"'
    call sa_byte
9:  pop rax
    mov r10, [rip+tg_tab]
    ret

# The state rdi takes the byte al, as sb_byte -> rsi, eax; with sa_raw the byte is one of a text.  Keeps rbx, r12 to r15 and
# clobbers all other registers but xmm0 and xmm1, as sb_byte does.
sa_put:
    cmp qword ptr [rip+sa_raw], 0
    je sb_byte
    cmp al, '"'
    je 1f
    cmp al, '\\'
    je 1f
    cmp al, ' '
    jae sb_byte
1:  push rdi
    push rsi
    lea rdi, [rip+sa_seq]
    call esc_put
    lea rcx, [rip+sa_seq]
    sub rdi, rcx
    mov rcx, rdi
    pop rsi
    pop rdi
    push rbx
    push r12
    push r13
    push r14
    mov r14, rsi                    # r14 = where the last state goes,
    mov r13, rcx                    # r13 = how many are left,
    lea r12, [rip+sa_seq]
    mov rbx, [rip+sa_tmp]           # rbx = where this one goes, unless it is the last
3:  mov rsi, rbx
    cmp r13, 1
    cmove rsi, r14
    mov al, [r12]
    push rsi
    call sb_byte
    pop rdi                         # the state for the next
    test eax, eax
    jz 4f
    inc r12
    mov rax, [rip+sa_tmp]           # the other one of the two
    lea rcx, [rax+SB_SIZE]
    cmp rbx, rax
    mov rbx, rax
    cmove rbx, rcx
    dec r13
    jnz 3b
    mov eax, 1
4:  pop r14
    pop r13
    pop r12
    pop rbx
    ret

# May the text r8 is in end here?  -> eax = 1 or 0.  Keeps r8, r9, r11.  Clobbers all other caller-saved registers.
sa_ends:
    mov eax, 1
    cmp qword ptr [r8+TS_NUL], 4
    je 9f
    mov rdi, [r8+TS_SB]
    xor eax, eax
    test rdi, rdi
    jz 9f
    push r8
    push r9
    push r11
    mov rsi, [rip+sa_tmp]
    add rsi, 2*SB_SIZE
    mov al, '"'
    call sb_byte
    pop r11
    pop r9
    pop r8
9:  ret

# The reader r8 gets the byte al of a text.  Keeps rbx, r8, r9, r11, r12.  Clobbers all other caller-saved registers.
sa_char:
    mov rcx, [r8+TS_NUL]
    test rcx, rcx
    js 2f
    cmp ecx, 4                      # one more than "null"
    jae 3f
    mov edx, 0x6c6c756e             # "null"
    lea esi, [rcx+1]
    shl ecx, 3
    shr edx, cl                     # its byte rcx
    mov ecx, esi
    cmp al, dl
    je 1f
3:  mov rcx, -1
1:  mov [r8+TS_NUL], rcx
2:  cmp qword ptr [r8+TS_SB], 0
    je 9f
    xor edx, edx
    call sa_byte
    test eax, eax
    jnz 9f
    mov qword ptr [r8+TS_SB], 0     # only "null" is left, or nothing
9:  ret

# May the byte r11 come in the text the reader r8 is in, which rdx ends and of whose end TS_VPOS bytes are there?  -> eax = 1 or 0.
# TS_VPOS stays.  Keeps rbx, r8, r9, r11, r12.  Clobbers all other caller-saved registers.
sa_text:
    mov eax, 1
    cmp qword ptr [r8+TS_NODE], 0
    jne 1f
    ret
1:  push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdx                    # rbx = what ends it,
    mov r12, [r8+TS_VPOS]           # r12 = how much of it is there,
    mov [rip+sa_raw], rax
    cmp r11b, [rbx+r12]
    jne 2f
    lea r13, [r12+1]                # r13 = and with this byte
    cmp byte ptr [rbx+r13], 0
    jne 5f
    call sa_ends
    jmp 8f
2:  cmp r11b, ']'                   # "]]" and one more: the first is text
    jne 21f
    cmp r12, 2
    jne 21f
    cmp r11b, [rbx]
    jne 21f
    mov al, r11b
    call sa_char
    mov r13, r12
    jmp 5f
21: xor r14d, r14d                  # what was held back is text
3:  cmp r14, r12
    jae 4f
    mov al, [rbx+r14]
    call sa_char
    inc r14
    jmp 3b
4:  mov r13d, 1
    cmp r11b, [rbx]
    je 5f                           # (of what ends it only "]]" can begin again inside itself: see 21)
    mov al, r11b
    call sa_char
    xor eax, eax                    # a text that can go on can come to its end
    cmp qword ptr [r8+TS_NUL], 0
    jge 45f
    cmp qword ptr [r8+TS_SB], 0
    je 8f
45: mov eax, 1
    jmp 8f

5:  call sa_ends                    # r13 bytes are held back: it may end here,
    test eax, eax
    jnz 8f
    mov ecx, 3                      # or not yet: then "</param" and "]]>" do not come.  A model that writes them wants to
    mov dl, [rbx]                   # end it, and would go on behind them as if it had.  No listed value has them (sa_ending).
    cmp dl, ']'
    je 51f
    mov ecx, 7
    cmp dl, '<'
    je 51f
    inc ecx                         # (a line feed in front)
51: cmp r13, rcx
    jae 8f
    mov rdi, [r8+TS_SB]             # or they may be text
    test rdi, rdi
    jz 8f
    push r8
    push r9
    push r11
    mov r14, [rip+sa_tmp]
    add r14, 2*SB_SIZE
    lea r15, [r14+SB_SIZE]
6:  mov al, [rbx]
    mov rsi, r14
    call sa_put
    test eax, eax
    jz 7f
    mov rdi, r14
    mov r14, r15
    mov r15, rdi
    inc rbx
    dec r13
    jz 7f
    cmp r13, 1
    jne 6b
    cmp byte ptr [rbx], ']'
    jne 6b
    mov al, '"'                     # of "]]" the first may be text and the second begin the end: one more ] comes then
    mov rsi, [rip+sa_tmp]
    call sb_byte
    mov rdi, r15
    test eax, eax
    jz 6b
7:  pop r11
    pop r9
    pop r8
8:  mov qword ptr [rip+sa_raw], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The text r8 is in begins with rax bytes of rdx, which were held back.  Keeps rbx, r8, r9, r11, r12.  Clobbers all other
# caller-saved registers.
sa_late:
    cmp qword ptr [r8+TS_NODE], 0
    je 9f
    push rbx
    push r12
    mov rbx, rdx
    lea r12, [rdx+rax]
    mov qword ptr [rip+sa_raw], 1
1:  mov al, [rbx]
    call sa_char
    inc rbx
    cmp rbx, r12
    jb 1b
    mov qword ptr [rip+sa_raw], 0
    pop r12
    pop rbx
9:  ret

# The same for tg_byte (gen.s) -> carry set: no; rcx = TS_VPOS, rdx = what ends the text.  Keeps what sa_text keeps.
# Clobbers rax, rcx, rdx, rsi, rdi, r10.
sa_gtext:
    lea rdx, [rip+tg_vend]
    call sa_text
    lea rdx, [rip+tg_vend]
    mov rcx, [r8+TS_VPOS]
    cmp eax, 1
    ret

# In the place of jc_step for a value that is JSON: r8 = the reader's reader of JSON (TS_JS), al = the byte.  -> carry set
# when it cannot come.  Keeps r8, r9, r11, r12, rbx.
sa_step:
    push rbx
    push r12
    push r13
    push r11
    mov rbx, [r8]                   # rbx = where it was, r12 = how deep,
    mov r12, [r8+16]
    movzx r13d, al                  # r13 = the byte
    call jc_step
    mov eax, 0
    jc 9f
    mov eax, 1
    lea r8, [r8-TS_JS]
    mov rdx, [r8+TS_NODE]
    test rdx, rdx
    jz 8f
    xor ecx, ecx                    # rcx = how deep the value itself is
    cmp qword ptr [r8+TS_ST], XC_JSON
    jne 1f
    inc ecx
1:  cmp r12, rcx
    jb 8f
    ja 5f
    cmp rbx, JM_VALUE
    jne 2f
    cmp r13b, ' '                   # white space before it is none of the value
    jbe 8f
    jmp 6f
2:  cmp rbx, JM_AFTER               # nor what is behind it
    je 8f
    cmp rbx, JM_DONE
    je 8f
    lea rcx, [rbx-JM_MINUS]         # a number: goes it on?
    cmp rcx, JM_EXP-JM_MINUS
    ja 5f
    lea ecx, [r13-'0']
    cmp ecx, 9
    jbe 5f
    cmp r13b, '.'
    je 5f
    cmp r13b, '+'
    je 5f
    cmp r13b, '-'
    je 5f
    mov ecx, r13d
    or ecx, 0x20
    cmp ecx, 'e'
    je 5f
    call sa_whole_n
    jmp 8f
5:  xor edx, edx
6:  mov al, r13b
    call sa_byte
8:  lea r8, [r8+TS_JS]
9:  pop r11
    pop r13
    pop r12
    pop rbx
    cmp eax, 1
    ret

# Is the number the reader r8 has read one that fits?  -> eax = 1 or 0.  Keeps r8, r9, r11.  Clobbers all other caller-saved registers.
sa_whole_n:
    push r8
    push r9
    push r11
    mov rsi, [r8+TS_SB]
    call sb_fullat
    pop r11
    pop r9
    pop r8
    ret

# In tg_byte: a number ended before the byte r11 -> r11 as it is, or when the number does not fit a byte that cannot come.  Keeps rbx, r8, r9, r12.
# Clobbers all other caller-saved registers.
sa_gend:
    mov qword ptr [r8+TS_ST], TG_VTAIL
    cmp qword ptr [r8+TS_NODE], 0
    je 9f
    call sa_whole_n
    test eax, eax
    jnz 9f
    mov r11d, 1
9:  ret

# tg_tok, tg_take and tg_first for values that are held to a schema (as jt_tok, jt_take and jt_first have it).  They clobber
# all caller-saved registers but xmm0 and xmm1.  sg_tok: -> eax = 1: it may come.
sg_tok:
    call sa_spent
    jnz 1f
    call tg_tok
    or [rip+sb_some], rax
    ret
1:  xor eax, eax
    ret
# tg_take.  Clobbers all caller-saved registers.
sg_take:
    push rdi
    call sa_fresh
    pop rdi
    jmp tg_take
# tg_first.  Clobbers all caller-saved registers.
sg_first:
    call tg_first
    cmp qword ptr [rip+tg_st+TS_NODE], 0
    je 9f
    mov rax, [rip+tg_st+TS_ST]
    cmp rax, TG_VSTR
    je sa_first
    cmp rax, TG_VJSON
    je sa_first
9:  ret

# Are the bytes from rsi to rdx UTF-8, as jc_step reads it in a string?  (One it does not take could never be
# written.)  -> eax = 1 or 0.  Clobbers rcx, rsi.
sb_utf8:
1:  cmp rsi, rdx
    jae 8f
    movzx eax, byte ptr [rsi]
    inc rsi
    cmp eax, 0x80
    jb 1b
    xor ecx, ecx                    # the bytes behind it, less one
    cmp eax, 0xc2
    jb 9f
    cmp eax, 0xf4
    ja 9f
    cmp eax, 0xe0
    jb 2f
    inc ecx
    cmp eax, 0xf0
    jb 2f
    inc ecx
2:  movzx eax, byte ptr [rsi]       # (behind the last there is one: the schema is not all of the request)
    and eax, 0xc0
    cmp eax, 0x80
    jne 9f
    inc rsi
    dec ecx
    jns 2b
    jmp 1b
8:  mov eax, 1
    ret
9:  xor eax, eax
    ret

# rdx steps were made: too many of them, by a schema that names the same places again and again, are an error,
# since nobody else is served meanwhile.  Clobbers rcx.
sb_spend:
    add [rip+sb_work], rdx
    cmp qword ptr [rip+sb_work], SB_WORK
    jbe 1f
    lea rcx, [rip+sb_e3]
    jmp sb_wrong
1:  ret

# ---- the nodes ----

# rcx = what is wrong: the first is kept.  Clobbers nothing else.
sb_wrong:
    cmp qword ptr [rip+sb_err], 0
    jne 1f
    mov [rip+sb_err], rcx
1:  ret

# rdi bytes, all 0 -> rax.  Without room rax = 4096 bytes that are nobody's, and sb_err is set.
# Clobbers rcx, rdi.
sb_alloc:
    add rdi, 7
    and rdi, -8
    mov rcx, [rip+sb_end]
    sub rcx, [rip+sb_ptr]
    cmp rdi, rcx
    ja 2f
    mov rcx, rdi
    mov rdi, [rip+sb_ptr]
    push rdi
    add [rip+sb_ptr], rcx
    xor eax, eax
    rep stosb
    pop rax
    ret
2:  lea rcx, [rip+sb_e3]
    call sb_wrong
    mov rax, [rip+sb_end]
    ret

# Is there room for rdx bytes? -> eax = 1, or 0 and sb_err.  Clobbers rcx.
sb_space:
    mov rcx, [rip+sb_end]
    sub rcx, [rip+sb_ptr]
    mov eax, 1
    cmp rdx, rcx
    jbe 1f
    lea rcx, [rip+sb_e3]
    call sb_wrong
    xor eax, eax
1:  ret

# A node that is any value -> rax.  Clobbers rcx, rdx, rdi.
sb_empty:
    mov edi, N_SIZE
    call sb_alloc
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    inc dword ptr [rip+sb_nn]
    cmp dword ptr [rip+sb_nn], SB_NODES
    ja 8f
    mov rcx, [rip+sb_nodes]
    mov [rax+N_NEXT], rcx
    mov [rip+sb_nodes], rax
    mov dword ptr [rax+N_TYPES], 127
    mov dword ptr [rax+N_NEED], SB_NEVER
    mov rcx, [rip+sb_ninf]
    mov [rax+N_MIN], rcx
    mov rcx, [rip+sb_pinf]
    mov [rax+N_MAX], rcx
    mov rcx, -1
    mov [rax+N_MAXI], rcx
    mov [rax+N_MAXL], rcx
9:  ret
8:  lea rcx, [rip+sb_e3]
    jmp sb_wrong

# The node of the schema at rsi -> rax.  It is filled later (sb_make): what is asked for here is only where it is, so
# definitions that lead to each other are not inside each other here.  Clobbers all caller-saved registers.
sb_node:
    push rbx
    push r12
    mov r12, rsi
    xor edx, edx
    mov rbx, [rip+sb_nodes]
1:  test rbx, rbx
    jz 2f
    add rdx, 2
    cmp [rbx+N_TEXT], r12
    je 7f
    mov rbx, [rbx+N_NEXT]
    jmp 1b
7:  call sb_spend
    jmp 8f
2:  call sb_spend
    call sb_empty
    mov rbx, rax
    mov [rbx+N_TEXT], r12
    call sb_later
8:  mov rax, rbx
    pop r12
    pop rbx
    ret

# The node rbx is to be filled.  Clobbers rcx.
sb_later:
    cmp qword ptr [rip+sb_err], 0
    jne 1f
    mov rcx, [rip+sb_todo]
    mov [rbx+N_TODO], rcx
    mov [rip+sb_todo], rbx
1:  ret

# The nodes there are, and those they lead to, are filled.  Clobbers all caller-saved registers.
sb_make:
    push rbx
    push r12
1:  mov rbx, [rip+sb_todo]
    test rbx, rbx
    jz 9f
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    mov rax, [rbx+N_TODO]
    mov [rip+sb_todo], rax
    mov rsi, [rbx+N_TEXT]
    mov r12, [rbx+N_OF]
    test r12, r12
    jz 3f
2:  mov rsi, [r12+X_TEXT]
    mov r12, [r12+X_NEXT]
3:  call sb_fill
    test r12, r12
    jnz 2b
    call sb_finish
    jmp 1b
9:  pop r12
    pop rbx
    ret

# What the schema at rsi says, into the node rbx beside what is there.  Clobbers all caller-saved registers.
sb_fill:
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    cmp byte ptr [rsi], 't'
    je 9f
    cmp byte ptr [rsi], 'f'
    jne 1f
    mov dword ptr [rbx+N_TYPES], 0
9:  ret
1:  lea rcx, [rip+sb_e1]
    cmp byte ptr [rsi], '{'
    jne sb_wrong
    lea rcx, [rip+sb_e3]
    cmp dword ptr [rip+sb_deep], SB_DEEP
    jae sb_wrong
    cmp dword ptr [rip+sb_nf], SB_FILLS
    jae sb_wrong
    inc dword ptr [rip+sb_deep]
    inc dword ptr [rip+sb_nf]
    push rbp
    push r12
    push r13
    push r14
    sub rsp, FF_SIZE
    mov qword ptr [rsp+FF_TYPES], 127
    xor eax, eax
    mov [rsp+FF_NULL], rax
    mov [rsp+FF_ITEMS], rax
    mov [rsp+FF_MASK], rax
    mov [rsp+FF_ADDL], rax
    mov [rsp+FF_PAT], rax
    mov [rsp+FF_ONCE], rax
    mov [rsp+FF_TEXT], rsi
    call js_skip
    mov rsi, [rsp+FF_TEXT]
    mov rdx, rax
    sub rdx, rsi
    shl rdx, 3
    call sb_spend
    call js_obj_first
.Lf_key:
    test rax, rax
    jz .Lf_end
    mov r12, rax
    mov rsi, rax
    call js_obj_val
    mov r13, rax                    # r13 = the value of the key
    mov edx, 128                    # (it is compared with each of the names)
    call sb_spend
    lea rdi, [rip+sb_keys]
    xor ebp, ebp
1:  mov rsi, r12
    call js_is_str
    je 3f
2:  inc rdi                         # the next name
    cmp byte ptr [rdi-1], 0
    jne 2b
    inc ebp
    cmp byte ptr [rdi], 0
    jne 1b
    jmp .Lf_next                    # what it says is not looked at
3:  mov rsi, r13
    lea rdx, [rip+sb_tab]
    movsxd rcx, dword ptr [rdx+rbp*4]
    add rcx, rdx
    jmp rcx
.Lf_next:
    cmp qword ptr [rip+sb_err], 0
    jne .Lf_end
    mov rsi, r13
    call js_obj_next
    jmp .Lf_key
.Lf_form:
    lea rcx, [rip+sb_e1]
    jmp .Lf_wrong
.Lf_twice:
    lea rcx, [rip+sb_e5]
.Lf_wrong:
    call sb_wrong
.Lf_end:
    cmp qword ptr [rip+sb_err], 0
    jne 3f
    mov rdi, [rsp+FF_ADDL]          # what it says of the properties it does not describe
    mov rax, rdi
    or rax, [rsp+FF_PAT]
    jz 3f
    or dword ptr [rbx+N_FLAGS], NF_OTHER
    call sb_says
    jnz 1f
    mov qword ptr [rsp+FF_ADDL], 0  # anything
    cmp qword ptr [rsp+FF_PAT], 0
    je 3f
1:  mov edi, R_SIZE
    call sb_alloc
    mov rcx, [rsp+FF_MASK]
    mov [rax+R_MASK], rcx
    mov rcx, [rsp+FF_ADDL]
    mov rdx, [rsp+FF_PAT]
    test rcx, rcx
    jz 11f
    cmp byte ptr [rcx], 'f'
    jne 12f
    mov dword ptr [rax+R_FLAGS], 2
11: test rdx, rdx
    jz 2f
    or dword ptr [rax+R_FLAGS], 1   # (which names fit a pattern is not looked at)
    cmp rdx, 1
    je 2f
    push rax
    mov rdi, rdx
    call sb_says
    pop rax
    jz 2f
    mov [rax+R_PAT], rdx
    jmp 2f
12: test rdx, rdx
    jz 13f
    or dword ptr [rax+R_FLAGS], 1   # one or the other: any value
    jmp 2f
13: mov [rax+R_TEXT], rcx
2:  mov rcx, [rbx+N_ADDS]
    mov [rax+R_NEXT], rcx
    mov [rbx+N_ADDS], rax
3:  mov rax, [rsp+FF_TYPES]
    or rax, [rsp+FF_NULL]
    and [rbx+N_TYPES], eax
    dec dword ptr [rip+sb_deep]
    add rsp, FF_SIZE
    pop r14
    pop r13
    pop r12
    pop rbp
    ret

.Lk_type:
    xor ebp, ebp
    cmp byte ptr [rsi], '['
    je 1f
    call sb_type
    mov ebp, eax
    jmp 3f
1:  call js_first
2:  mov r14, rax
    test r14, r14
    jz 3f
    mov rsi, r14
    call sb_type
    or ebp, eax
    mov rsi, r14
    call js_next
    jmp 2b
3:  mov [rsp+FF_TYPES], rbp
    jmp .Lf_next
.Lk_nullable:
    cmp byte ptr [rsi], 't'
    jne .Lf_next
    mov qword ptr [rsp+FF_NULL], 32
    jmp .Lf_next
.Lk_props:
    cmp byte ptr [rsi], '{'
    jne .Lf_form
    or dword ptr [rbx+N_FLAGS], NF_PROP     # (with {} no property may come)
    call js_obj_first
1:  mov r14, rax
    test r14, r14
    jz .Lf_next
    mov rsi, r14
    call js_obj_val
    mov rbp, rax
    mov rsi, r14
    mov rdx, rbp
    call sb_prop
    cmp qword ptr [rip+sb_err], 0
    jne .Lf_end
    mov ecx, eax
    mov rax, [rsp+FF_MASK]
    bts rax, rcx
    mov [rsp+FF_MASK], rax
    mov rsi, rbp
    call js_obj_next
    jmp 1b
.Lk_req:
    cmp byte ptr [rsi], '['
    jne .Lf_next                    # (draft 3: true in the property itself)
    call js_first
1:  mov r14, rax
    test r14, r14
    jz .Lf_next
    cmp byte ptr [r14], '"'
    jne .Lf_form
    mov rsi, r14
    call sb_must
    cmp qword ptr [rip+sb_err], 0
    jne .Lf_end
    mov rsi, r14
    call js_next
    jmp 1b
.Lk_addl:
    cmp byte ptr [rsi], '{'
    je 1f
    cmp byte ptr [rsi], 't'
    je 1f
    cmp byte ptr [rsi], 'f'
    jne .Lf_form
1:  mov [rsp+FF_ADDL], rsi
    jmp .Lf_next
.Lk_pat:
    cmp byte ptr [rsi], '{'
    jne .Lf_form
    call js_obj_first
1:  test rax, rax
    jz .Lf_next
    mov rsi, rax
    call js_obj_val
    mov r14, rax
    cmp byte ptr [rax], 'f'         # (says nothing of the names that do not fit it)
    je 3f
    cmp qword ptr [rsp+FF_PAT], 0
    je 2f
    mov eax, 1
2:  mov [rsp+FF_PAT], rax
3:  mov rsi, r14
    call js_obj_next
    jmp 1b
.Lk_aitems:                         # beside items as they were written before prefixItems
    test qword ptr [rsp+FF_ONCE], 1 # (once: the object is looked through)
    jnz .Lf_next
    or qword ptr [rsp+FF_ONCE], 1
    mov rsi, [rsp+FF_TEXT]
    lea rdi, [rip+sb_kitems]
    call js_get
    test rax, rax
    jz .Lf_next
    cmp byte ptr [rax], '['
    jne .Lf_next
    mov rsi, r13
    jmp .Lk_item1
.Lk_items:
    cmp byte ptr [rsi], '['         # (as prefixItems was written before)
    je .Lk_pfx
.Lk_item1:                          # (all that is said of items holds for each)
    mov rdi, rsi
    call sb_says
    jz .Lf_next
    cmp dword ptr [rbx+N_NPFX], 0   # (but not for the first ones of the same object)
    je 1f
    test qword ptr [rsp+FF_ONCE], 8
    jz .Lf_twice
1:  mov r12, r13
    mov r14, [rbx+N_ITEMX]
    mov rdi, rsi
    mov r13, r14
    call sb_also
    mov [rbx+N_ITEMX], r13
    cmp r14, [rsp+FF_ITEMS]
    jne 2f
    mov [rsp+FF_ITEMS], r13
2:  mov r13, r12
    jmp .Lf_next
.Lk_pfx:
    cmp byte ptr [rsi], '['
    jne .Lf_form
    call js_first
    test rax, rax
    jz .Lf_next
    cmp dword ptr [rbx+N_NPFX], 0
    jne .Lf_twice
    mov rax, [rbx+N_ITEMX]
    cmp rax, [rsp+FF_ITEMS]
    jne .Lf_twice
    or qword ptr [rsp+FF_ONCE], 8
    mov rsi, r13
    call sb_list
    jz .Lf_next
    cmp qword ptr [rip+sb_err], 0
    jne .Lf_end
    mov [rbx+N_PFX], rax
    mov [rbx+N_NPFX], ecx
    mov rbp, rax
    mov rsi, r13
    call js_first
1:  mov r14, rax
    test r14, r14
    jz .Lf_next
    mov rsi, r14
    call sb_node
    cmp qword ptr [rip+sb_err], 0
    jne .Lf_end
    mov [rbp], rax
    add rbp, 8
    mov rsi, r14
    call js_next
    jmp 1b
.Lk_mini:
    call sb_count
    cmp rax, [rbx+N_MINI]
    jbe .Lf_next
    mov [rbx+N_MINI], rax
    jmp .Lf_next
.Lk_maxi:
    call sb_count
    cmp rax, [rbx+N_MAXI]
    jae .Lf_next
    mov [rbx+N_MAXI], rax
    jmp .Lf_next
.Lk_minl:
    call sb_count
    cmp rax, [rbx+N_MINL]
    jbe .Lf_next
    mov [rbx+N_MINL], rax
    jmp .Lf_next
.Lk_maxl:
    call sb_count
    cmp rax, [rbx+N_MAXL]
    jae .Lf_next
    mov [rbx+N_MAXL], rax
    jmp .Lf_next
.Lk_enum:
    cmp byte ptr [rsi], '['
    jne .Lf_form
    test dword ptr [rbx+N_FLAGS], NF_ENUM
    jnz .Lf_twice
    or dword ptr [rbx+N_FLAGS], NF_ENUM
    call js_first
1:  mov r14, rax
    test r14, r14
    jz .Lk_order
    mov rsi, r14
    call sb_option
    cmp qword ptr [rip+sb_err], 0
    jne .Lf_end
    mov rsi, r14
    call js_next
    jmp 1b
.Lk_const:
    test dword ptr [rbx+N_FLAGS], NF_ENUM
    jnz .Lf_twice
    or dword ptr [rbx+N_FLAGS], NF_ENUM
    call sb_option
.Lk_order:
    call sb_order
    jmp .Lf_next
.Lk_any:
    cmp byte ptr [rsi], '['
    jne .Lf_form
    cmp qword ptr [rbx+N_ANY], 0
    jne .Lf_twice
    mov [rbx+N_ANY], rsi
    jmp .Lf_next
.Lk_all:
    cmp byte ptr [rsi], '['
    jne .Lf_form
    call js_first
1:  mov r14, rax
    test r14, r14
    jz .Lf_next
    mov rsi, r14
    call sb_fill
    cmp qword ptr [rip+sb_err], 0
    jne .Lf_end
    mov rsi, r14
    call js_next
    jmp 1b
.Lk_ref:
    call sb_ref
    lea rcx, [rip+sb_e2]
    test rax, rax
    jz .Lf_wrong
    mov rsi, rax
    call sb_fill
    jmp .Lf_next
.Lk_min:
    xor r14d, r14d
    jmp 1f
.Lk_xmin:
    mov r14d, 2
    lea rdi, [rip+sb_kmin]
    cmp byte ptr [rsi], 'f'         # (draft 4 and OpenAPI 3.0: true, of minimum in the same object)
    je .Lf_next
    cmp byte ptr [rsi], 't'
    jne 1f
    test qword ptr [rsp+FF_ONCE], 2
    jnz .Lf_next
    or qword ptr [rsp+FF_ONCE], 2
    mov rsi, [rsp+FF_TEXT]
    call js_get
    test rax, rax
    jz .Lf_next
    mov rsi, rax
1:  call sb_number
    jz .Lf_next
    test r8d, r8d                   # it is more than xmm0 is, or less
    jz 11f
    mov ecx, 2
    mov r14d, 0
    cmovg r14d, ecx
11: or dword ptr [rbx+N_BND], 1
    vucomisd xmm0, [rbx+N_MIN]
    jb .Lf_next
    ja 2f
    or [rbx+N_BND], r14d            # (the same bound: without it, if one of the two says so)
    jmp .Lf_next
2:  and dword ptr [rbx+N_BND], 5
    or [rbx+N_BND], r14d
    vmovsd [rbx+N_MIN], xmm0
    jmp .Lf_next
.Lk_max:
    xor r14d, r14d
    jmp 1f
.Lk_xmax:
    mov r14d, 4
    lea rdi, [rip+sb_kmax]
    cmp byte ptr [rsi], 'f'
    je .Lf_next
    cmp byte ptr [rsi], 't'
    jne 1f
    test qword ptr [rsp+FF_ONCE], 4
    jnz .Lf_next
    or qword ptr [rsp+FF_ONCE], 4
    mov rsi, [rsp+FF_TEXT]
    call js_get
    test rax, rax
    jz .Lf_next
    mov rsi, rax
1:  call sb_number
    jz .Lf_next
    test r8d, r8d
    jz 11f
    mov ecx, 4
    mov r14d, 0
    cmovs r14d, ecx
11: or dword ptr [rbx+N_BND], 1
    vucomisd xmm0, [rbx+N_MAX]
    ja .Lf_next
    jb 2f
    or [rbx+N_BND], r14d
    jmp .Lf_next
2:  and dword ptr [rbx+N_BND], 3
    or [rbx+N_BND], r14d
    vmovsd [rbx+N_MAX], xmm0
    jmp .Lf_next

# The types the name at rsi stands for -> eax, or 0 and sb_err.  Clobbers rcx, rdi.
sb_type:
    lea rdi, [rip+sb_types]
1:  cmp byte ptr [rdi], 0
    je 8f
    inc rdi
    cmp byte ptr [rsi], '"'
    jne 8f
    call js_is_str
    je 9f
2:  inc rdi
    cmp byte ptr [rdi-1], 0
    jne 2b
    jmp 1b
9:  movzx eax, byte ptr [rdi-1]
    ret
8:  lea rcx, [rip+sb_e6]
    call sb_wrong
    xor eax, eax
    ret

# The number at rsi -> xmm0, r8d = 1 when it is more than that, -1 when it is less, or 0; ZF set and sb_err when it is
# none.  Of a number with more than 15 digits only those are read: no number of 15 digits is between it and what is
# left.  One with up to 15 digits is the double nearest to it, as in sb_reach, since a power of ten up to 10^22 is one
# itself and one operation rounds once.  Clobbers rax, rcx, rdx, rsi, rdi, r9 to r11, xmm1, xmm3.
sb_number:
    xor r9d, r9d                    # below 0
    cmp byte ptr [rsi], '-'
    jne 1f
    inc rsi
    mov r9d, 1
1:  xor edx, edx                    # the first 15 digits from the first that is not 0,
    xor ecx, ecx                    # their number,
    xor r8d, r8d                    # and the power of ten they are multiplied by
    xor r10d, r10d                  # 1: behind the point
    xor r11d, r11d                  # 1: there is a digit, 2: and one that is left out and not 0
2:  movzx eax, byte ptr [rsi]
    inc rsi
    cmp eax, '.'
    je 4f
    sub eax, '0'
    cmp eax, 9
    ja 5f
    or r11d, 1
    cmp ecx, SB_DIGITS
    jae 3f
    lea rdx, [rdx+rdx*4]
    lea rdx, [rax+rdx*2]
    sub r8d, r10d
    test rdx, rdx
    jz 2b
    inc ecx
    jmp 2b
3:  test eax, eax
    jz 31f
    or r11d, 2
31: test r10d, r10d
    jnz 2b
    inc r8d
    jmp 2b
4:  mov r10d, 1
    jmp 2b
5:  test r11d, r11d
    jz 8f
    or eax, 0x20                    # (e: 0x65 - 0x30 = 0x35)
    cmp eax, 0x35
    jne 6f
    xor r10d, r10d                  # an exponent
    movzx eax, byte ptr [rsi]
    cmp eax, '+'
    je 51f
    cmp eax, '-'
    jne 52f
    mov r10d, 1
51: inc rsi
52: xor ecx, ecx
53: movzx eax, byte ptr [rsi]
    inc rsi
    sub eax, '0'
    cmp eax, 9
    ja 54f
    imul ecx, ecx, 10
    add ecx, eax
    cmp ecx, 1000000
    jb 53b
54: test r10d, r10d
    jz 55f
    neg ecx
55: add r8d, ecx
6:  vxorpd xmm0, xmm0, xmm0
    test rdx, rdx
    jz 7f
    cmp r8d, 22
    jg 65f
    cmp r8d, -60
    jl 66f
61: cmp r8d, -22                    # 1.00000e-20
    jge 62f
    mov rsi, rdx
    mov rax, rdx
    xor edx, edx
    mov ecx, 10
    div rcx
    test rdx, rdx
    mov rdx, rax
    cmovnz rdx, rsi
    jnz 62f
    inc r8d
    jmp 61b
62: vcvtsi2sd xmm0, xmm0, rdx
    mov ecx, r8d
    neg ecx
    cmp ecx, 22                     # (with more than one operation it is not the nearest one, but next to it: then it is
    jle 63f                         # none of those that can be written, and far enough from them)
    vdivsd xmm0, xmm0, [rip+sb_1e22]
    sub ecx, 22
    cmp ecx, 22
    jle 63f
    vdivsd xmm0, xmm0, [rip+sb_1e22]
    sub ecx, 22
63: mov eax, ecx
    neg eax
    cmovs eax, ecx                  # its size
    vmovsd xmm3, [rip+sb_one]
64: test eax, eax
    jz 641f
    vmulsd xmm3, xmm3, [rip+sb_ten]
    dec eax
    jmp 64b
641:
    test ecx, ecx
    js 642f
    vdivsd xmm0, xmm0, xmm3
    jmp 7f
642:
    vmulsd xmm0, xmm0, xmm3
    jmp 7f
65: vmovsd xmm0, [rip+sb_1e22]      # beyond all that can be written
    jmp 7f
66: or r11d, 2                      # next to 0
7:  mov r8d, r11d
    shr r8d, 1
    test r9d, r9d
    jz 71f
    neg r8d
    vxorpd xmm1, xmm1, xmm1
    vsubsd xmm0, xmm1, xmm0
71: mov eax, 1
    jmp 9f
8:  lea rcx, [rip+sb_e1]
    call sb_wrong
    vxorpd xmm0, xmm0, xmm0
    xor r8d, r8d
    xor eax, eax
9:  test eax, eax
    ret

# The count at rsi -> rax, at most a billion; sb_err when it is none.  Clobbers as sb_number.
sb_count:
    movzx eax, byte ptr [rsi]
    sub eax, '0'
    cmp eax, 9
    ja 8f
    call sb_number                  # (js_num takes a step for each power of ten)
    vmovsd xmm1, [rip+sb_1e9]
    vminsd xmm0, xmm0, xmm1
    vcvttsd2si rcx, xmm0
    xor eax, eax
    test rcx, rcx
    cmovns rax, rcx
    ret
8:  lea rcx, [rip+sb_e1]
    call sb_wrong
    xor eax, eax
    ret

# Room for a pointer to each element of the array at rsi -> rax, ecx = their number, ZF set when it is 0.
# Clobbers all caller-saved registers.
sb_list:
    push rbx
    xor ebx, ebx
    call js_first
1:  test rax, rax
    jz 2f
    inc ebx
    mov rsi, rax
    call js_next
    jmp 1b
2:  lea rdi, [rbx*8]
    call sb_alloc
    mov ecx, ebx
    pop rbx
    test ecx, ecx
    ret

# The string at rsi, a name, as this server writes it, at sb_ptr -> rsi = behind its quotation mark, rdx = its
# length with the one that ends it (0: no room).  Clobbers rax, rcx, rdi, r8, r9.
sb_name:
    push rsi
    call js_skip
    pop rsi
    mov rdx, rax
    sub rdx, rsi
    lea rdx, [rdx+rdx*2]
    lea rdx, [rdx*2+64]
    call sb_space
    xor edx, edx
    test eax, eax
    jz 9f
    mov rdi, [rip+sb_ptr]
    call js_copy
    mov rsi, [rip+sb_ptr]
    inc rsi
    mov rdx, rdi
    sub rdx, rsi
    push rdx
    mov eax, [rbx+N_NENT]           # (sb_find compares it with so many)
    inc eax
    imul rdx, rax
    call sb_spend
    pop rdx
9:  ret

# The property of the node rbx with the name rsi, rdx bytes -> rax (E_*), or 0.  Clobbers rcx, rdi, r8.
sb_find:
    mov rax, [rbx+N_PROPS]
1:  test rax, rax
    jz 9f
    cmp [rax+E_LEN], rdx
    jne 3f
    mov rdi, [rax+E_PTR]
    xor ecx, ecx
2:  mov r8b, [rsi+rcx]
    cmp r8b, [rdi+rcx]
    jne 3f
    inc rcx
    cmp rcx, rdx
    jb 2b
    ret
3:  mov rax, [rax+E_NEXT]
    jmp 1b
9:  ret

# A property more of the node rbx, before the others: rsi, rdx = its name, where sb_name put it -> rax.  Clobbers
# rcx, rdx, rsi, rdi.
sb_add:
    push r12
    push r13
    mov r12, rsi
    mov r13, rdx
    lea rcx, [rsi+rdx]              # the name stays
    mov [rip+sb_ptr], rcx
    mov eax, ecx
    neg eax
    and eax, 7
    add [rip+sb_ptr], rax
    mov edi, E_SIZE
    call sb_alloc
    mov [rax+E_PTR], r12
    mov [rax+E_LEN], r13
    mov [rax+E_OWN], ebx
    pop r13
    pop r12
    mov ecx, [rbx+N_NPROP]
    mov [rax+E_BIT], ecx
    cmp ecx, 64
    jae 8f
    inc ecx
    mov [rbx+N_NPROP], ecx
    jmp sb_link
8:  lea rcx, [rip+sb_e7]
    jmp sb_wrong

# The property rax before the others of the node rbx.  Without room it is nobody's, and may be there already: a list
# that goes round would be looked through for ever.  Clobbers rcx.
sb_link:
    cmp qword ptr [rip+sb_err], 0
    jne 1f
    mov rcx, [rbx+N_PROPS]
    mov [rax+E_NEXT], rcx
    mov [rbx+N_PROPS], rax
    inc dword ptr [rbx+N_NENT]
    cmp dword ptr [rbx+N_NENT], SB_ENTS
    jbe 1f
    lea rcx, [rip+sb_e3]
    jmp sb_wrong
1:  ret

# One in the place of the property rax of the node rbx, before it: with its name, its bit and what describes it, but no
# node -> rax.  Other nodes may have the old one (sb_finish).  Clobbers rcx, rdx, rdi.
sb_again:
    push rax
    mov edi, E_SIZE
    call sb_alloc
    pop rdx
    mov rcx, [rdx+E_PTR]
    mov [rax+E_PTR], rcx
    mov rcx, [rdx+E_LEN]
    mov [rax+E_LEN], rcx
    mov rcx, [rdx+E_TEXT]
    mov [rax+E_TEXT], rcx
    mov ecx, [rdx+E_BIT]
    mov [rax+E_BIT], ecx
    mov [rax+E_OWN], ebx
    jmp sb_link

# The list of the node rbx, before a choice adds to it, without the properties that others took the place of, when it is
# long: so it has never many more than there are.  Clobbers rax, rcx, rdx, rdi.
sb_fewer:
    mov edx, [rbx+N_NENT]
    cmp edx, 64
    jbe 9f
    call sb_spend
    push r12
    push r13
    xor r13d, r13d                  # r13 = those seen
    mov r12, [rbx+N_PROPS]
    mov [rbx+N_PROPS], r13
    mov [rbx+N_NENT], r13d
1:  test r12, r12
    jz 3f
    mov ecx, [r12+E_BIT]
    bts r13, rcx
    jc 2f
    mov rax, r12
    call sb_again
2:  mov r12, [r12+E_NEXT]
    jmp 1b
3:  pop r13
    pop r12
9:  ret

# The node rbx has the property rsi (a string) with the schema rdx, beside others that describe it -> eax = its bit.
# Clobbers all caller-saved registers.
sb_prop:
    push r12
    push r13
    mov r12, rdx
    call sb_name
    test rdx, rdx
    jz 9f
    call sb_find
    test rax, rax
    jnz 1f
    call sb_add
    jmp 3f
1:  mov rcx, [rax+E_TEXT]
    xor edx, edx
2:  test rcx, rcx
    jz 21f
    cmp [rcx+X_TEXT], r12           # it says so already
    je 8f
    mov rcx, [rcx+X_NEXT]
    inc edx
    jmp 2b
21: lea rcx, [rip+sb_e3]
    cmp edx, SB_ALSO
    jae 7f
    cmp [rax+E_OWN], ebx            # (that of the node a choice is made from stays as it is)
    je 3f
    call sb_again
3:  mov rdx, rax
    mov edi, X_SIZE
    call sb_alloc
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    mov [rax+X_TEXT], r12
    mov rcx, [rdx+E_TEXT]
    mov [rax+X_NEXT], rcx
    mov [rdx+E_TEXT], rax
    mov rax, rdx
    jmp 8f
7:  call sb_wrong
8:  mov eax, [rax+E_BIT]
9:  pop r13
    pop r12
    ret

# The property rsi (a string) must be there.  Clobbers all caller-saved registers.
sb_must:
    call sb_name
    test rdx, rdx
    jz 9f
    call sb_find
    test rax, rax
    jnz 1f
    call sb_add
    cmp qword ptr [rip+sb_err], 0
    jne 9f
1:  mov ecx, [rax+E_BIT]
    mov eax, 1
    shl rax, cl
    or [rbx+N_REQ], rax
9:  ret

# Does the schema rdi say anything?  -> ZF set: it is 0, true or {}.  Clobbers rax, rdi.
sb_says:
    test rdi, rdi
    jz 9f
    cmp byte ptr [rdi], 't'
    je 9f
    cmp byte ptr [rdi], '{'
    jne 9f
1:  inc rdi
    movzx eax, byte ptr [rdi]
    cmp eax, ' '
    je 1b
    cmp eax, 10
    je 1b
    cmp eax, 13
    je 1b
    cmp eax, 9
    je 1b
    cmp eax, '}'
9:  ret

# The schema rdi (0: none) holds with those of the list r13 -> r13, unless it is there.  Clobbers rax, rcx, rdx, rdi.
sb_also:
    test rdi, rdi
    jz 9f
    mov rax, r13
    xor edx, edx
1:  test rax, rax
    jz 2f
    cmp [rax+X_TEXT], rdi
    je sb_spend
    mov rax, [rax+X_NEXT]
    inc edx
    jmp 1b
2:  call sb_spend
    lea rcx, [rip+sb_e3]
    cmp edx, SB_ALSO
    jae sb_wrong
    push rdi
    mov edi, X_SIZE
    call sb_alloc
    pop rdi
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    mov [rax+X_TEXT], rdi
    mov [rax+X_NEXT], r13
    mov r13, rax
9:  ret

# The node of the schemas in the list r13, which all hold -> rax.  There is one for the same schemas, whatever list they
# are in: so one that is inside itself has an end.  Clobbers all caller-saved registers.
sb_all:
    mov rax, [rip+sb_any]
    test r13, r13
    jz 9f
    mov rax, [r13+X_NODE]
    test rax, rax
    jnz 9f
    cmp qword ptr [r13+X_NEXT], 0
    jne 1f
    mov rsi, [r13+X_TEXT]
    call sb_node
    mov [r13+X_NODE], rax
9:  ret
1:  push rbx
    push r12
    xor r8d, r8d                    # r8 = their sum: it is that of the same ones, or by chance
    xor edx, edx
    mov rax, r13                    # (none is there twice)
2:  add r8, [rax+X_TEXT]
    inc edx
    mov rax, [rax+X_NEXT]
    test rax, rax
    jnz 2b
    mov r12, [rip+sb_sets]
3:  test r12, r12
    jz 6f
    add rdx, 2
    cmp [r12+Y_SUM], r8
    jne 5f
    mov rdi, r13                    # each of these is one of those: there are no others then, or the sum was more
    mov rsi, [r12+Y_LIST]
    call sb_within
    jnz 5f
    mov rax, [r12+Y_LIST]
    mov rax, [rax+X_NODE]
    mov [r13+X_NODE], rax
    push rax
    call sb_spend
    pop rax
    jmp 8f
5:  mov r12, [r12+Y_NEXT]
    jmp 3b
6:  push r8
    call sb_spend
    call sb_empty
    mov rbx, rax
    mov [r13+X_NODE], rax
    mov edi, Y_SIZE
    call sb_alloc
    pop r8
    cmp qword ptr [rip+sb_err], 0
    jne 7f
    mov [rax+Y_SUM], r8
    mov [rax+Y_LIST], r13
    mov rcx, [rip+sb_sets]
    mov [rax+Y_NEXT], rcx
    mov [rip+sb_sets], rax
    mov [rbx+N_OF], r13
    call sb_later
7:  mov rax, rbx
8:  pop r12
    pop rbx
    ret

# Is each schema of the list rdi in the list rsi?  -> ZF set: yes, and rdx = itself and the steps.  Clobbers rax, rcx, rdi.
sb_within:
1:  mov rax, [rdi+X_TEXT]
    mov rcx, rsi
2:  inc rdx
    cmp [rcx+X_TEXT], rax
    je 3f
    mov rcx, [rcx+X_NEXT]
    test rcx, rcx
    jnz 2b
    cmp rsp, 0                      # ZF clear
    ret
3:  mov rdi, [rdi+X_NEXT]
    test rdi, rdi
    jnz 1b
    ret

# The value at rsi is one of those the node rbx can have.  Clobbers all caller-saved registers.
sb_option:
    push r12
    push r13
    push rsi
    call js_skip
    pop rsi
    mov rdx, rax
    sub rdx, rsi
    lea rdx, [rdx+rdx*2]
    lea rdx, [rdx*2+128]
    call sb_space
    test eax, eax
    jz 9f
    mov r12, rsi
    mov edi, E_SIZE
    call sb_alloc
    mov r13, rax
    mov rsi, r12
    mov rdi, [rip+sb_ptr]
    mov [r13+E_PTR], rdi
    call js_copy
    mov byte ptr [rdi], 0
    mov rax, rdi
    sub rax, [r13+E_PTR]
    mov [r13+E_LEN], rax
    add rdi, 8
    and rdi, -8
    mov [rip+sb_ptr], rdi
    mov rcx, [rbx+N_ENUM]
    mov [r13+E_NEXT], rcx
    mov [rbx+N_ENUM], r13
    mov r8, [r13+E_PTR]             # the containers in it
    xor edx, edx
1:  mov al, [r8]
    test al, al
    jz 9f
    cmp al, '"'
    jne 2f
    mov rsi, r8
    call str_end
    mov r8, rax
    jmp 1b
2:  inc r8
    cmp al, '}'
    je 4f
    cmp al, ']'
    je 4f
    cmp al, '{'
    je 3f
    cmp al, '['
    jne 1b
3:  inc edx
    cmp edx, [r13+E_BIT]
    jbe 1b
    mov [r13+E_BIT], edx
    jmp 1b
4:  dec edx
    jmp 1b
9:  pop r13
    pop r12
    ret

# The listed values of the node rbx, a list so far, into an array in the order of their bytes: those that begin alike are
# neighbours, and sb_match halves.  Runs of 1, 2, 4 ... are merged from one array into another.  Clobbers all caller-saved
# registers.
sb_order:
    push rbp
    push r12
    push r13
    push r14
    push r15
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    xor ebp, ebp                    # rbp = how many
    mov rax, [rbx+N_ENUM]
1:  test rax, rax
    jz 2f
    inc ebp
    mov rax, [rax+E_NEXT]
    jmp 1b
2:  mov [rbx+N_NENUM], ebp
    test ebp, ebp
    jz 9f
    mov rdi, rbp
    shl rdi, 4
    call sb_alloc
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    mov r12, rax                    # r12 = the array, r13 = the other one
    lea r13, [rax+rbp*8]
    mov rcx, [rbx+N_ENUM]
3:  mov [rax], rcx
    add rax, 8
    mov rcx, [rcx+E_NEXT]
    test rcx, rcx
    jnz 3b
    mov r14d, 1                     # r14 = the length of a run
4:  cmp r14, rbp
    jae 8f
    xor r15d, r15d                  # r15 = where two of them begin: r8, r9 = the next of each, r10, r11 = behind them
5:  mov r8, r15
    lea r9, [r15+r14]
    cmp r9, rbp
    cmova r9, rbp
    mov r10, r9
    lea r11, [r9+r14]
    cmp r11, rbp
    cmova r11, rbp
6:  cmp r15, r11
    jae 7f
    cmp r8, r10
    jae 62f
    cmp r9, r11
    jae 61f
    mov rsi, [r12+r8*8]
    mov rdi, [r12+r9*8]
    mov rsi, [rsi+E_PTR]
    mov rdi, [rdi+E_PTR]
    xor edx, edx
60: movzx eax, byte ptr [rsi+rdx]   # (each ends with a 0, and has none before)
    movzx ecx, byte ptr [rdi+rdx]
    inc rdx
    cmp eax, ecx
    jne 601f
    test eax, eax
    jnz 60b
601:
    add [rip+sb_work], rdx
    cmp eax, ecx
    ja 62f
61: mov rax, [r12+r8*8]
    inc r8
    jmp 63f
62: mov rax, [r12+r9*8]
    inc r9
63: mov [r13+r15*8], rax
    inc r15
    jmp 6b
7:  cmp r15, rbp
    jb 5b
    mov rax, r12
    mov r12, r13
    mov r13, rax
    add r14, r14
    jmp 4b
8:  mov [rbx+N_ENUM], r12
    xor edx, edx
    call sb_spend
9:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret

# The place in the schema the string at rsi names ("#", "#/$defs/a") -> rax, or 0.  Clobbers all caller-saved
# registers.
sb_ref:
    push rbx
    push r12
    push r13
    push r14
    cmp byte ptr [rsi], '"'
    jne .Lr_none
    push rsi
    call js_skip
    pop rsi
    mov rdx, rax
    sub rdx, rsi
    add rdx, 8
    call sb_space
    test eax, eax
    jz .Lr_none
    mov rdi, [rip+sb_ptr]
    mov r12, rdi
    call js_str
    mov byte ptr [rdi], 0
    lea r14, [rdi+1]                # r14 = room for the names it is compared with
    mov rsi, r12                    # %xx first: what that gives may be a ~ or a /
    mov rdi, r12
1:  movzx eax, byte ptr [rsi]
    inc rsi
    cmp eax, '%'
    jne 2f
    movzx ecx, byte ptr [rsi]
    call sb_hex
    js 2f
    mov edx, ecx
    movzx ecx, byte ptr [rsi+1]
    call sb_hex
    js 2f
    shl edx, 4
    add edx, ecx
    jz .Lr_none                     # (a name with a 0 in it: none is looked for)
    mov eax, edx
    add rsi, 2
    mov [rdi], al
    inc rdi
    jmp 1b
2:  mov [rdi], al
    inc rdi
    test eax, eax
    jnz 1b
    cmp rsi, r14
    jne .Lr_none
    mov rbx, [rip+sb_root]
    cmp byte ptr [r12], '#'
    jne .Lr_none
    inc r12
    mov al, [r12]
    test al, al
    jz .Lr_there
    cmp al, '/'
    jne .Lr_none
.Lr_part:
    inc r12                         # r12 = the next name, which is written there without its escapes
    mov rsi, r12
    mov rdi, r12
1:  movzx eax, byte ptr [rsi]
    inc rsi
    test al, al
    jz 5f
    cmp al, '/'
    je 5f
    cmp al, '~'
    je 2f
11: mov [rdi], al
    inc rdi
    jmp 1b
2:  mov cl, [rsi]                   # ~0 is ~, ~1 is /
    cmp cl, '0'
    je 21f
    cmp cl, '1'
    jne 11b
    mov al, '/'
21: inc rsi
    jmp 11b
5:  mov r13d, eax                   # r13 = what ended it
    mov byte ptr [rdi], 0
    push rsi
    mov rsi, rbx
    mov rdi, r12
    mov rdx, r14
    call sb_get
    pop r12
    dec r12
    test rax, rax
    jz .Lr_none
    mov rdx, rax
    sub rdx, rbx
    mov rbx, rax
    call sb_spend
    test r13d, r13d
    jnz .Lr_part
.Lr_there:
    mov rax, rbx
    jmp .Lr_out
.Lr_none:
    xor eax, eax
.Lr_out:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The digit cl of a number with 16 -> ecx, SF set when it is none.
sb_hex:
    sub ecx, '0'
    cmp ecx, 9
    jbe 1f
    or ecx, 0x20                    # (a: 0x61 - 0x30 = 0x31)
    sub ecx, 0x31
    cmp ecx, 5
    ja 2f
    add ecx, 10
1:  test ecx, ecx
    ret
2:  mov ecx, -1
    test ecx, ecx
    ret

# The value in the object or the array rsi with the name or the number rdi (UTF-8, to a 0); rdx = room for a name
# -> rax, or 0.  Clobbers all caller-saved registers.
sb_get:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rdx
    cmp byte ptr [rsi], '['
    je 5f
    cmp byte ptr [rsi], '{'
    jne 8f
    call js_obj_first
1:  mov rbx, rax
    test rbx, rbx
    jz 8f
    mov rsi, rbx
    call str_end
    lea rdx, [rax+8]
    sub rdx, rbx
    add rdx, r13
    cmp rdx, [rip+sb_end]
    ja 8f
    mov rsi, rbx
    mov rdi, r13
    call js_str
    mov byte ptr [rdi], 0
    xor ecx, ecx
2:  mov al, [r12+rcx]
    cmp al, [r13+rcx]
    jne 3f
    inc rcx
    test al, al
    jnz 2b
    lea rax, [r13+rcx-1]            # (a name may have a 0 in it)
    cmp rax, rdi
    jne 3f
    mov rsi, rbx
    call js_obj_val
    jmp 9f
3:  mov rsi, rbx
    call js_obj_val
    mov rsi, rax
    call js_obj_next
    jmp 1b
5:  xor ebx, ebx                    # an array: the place in it
6:  movzx eax, byte ptr [r12]
    inc r12
    test eax, eax
    jz 7f
    sub eax, '0'
    cmp eax, 9
    ja 8f
    imul ebx, ebx, 10
    add ebx, eax
    cmp ebx, SB_TEXT
    ja 8f
    jmp 6b
7:  call js_first
71: test rax, rax
    jz 9f
    dec ebx
    js 9f
    mov rsi, rax
    call js_next
    jmp 71b
8:  xor eax, eax
9:  pop r13
    pop r12
    pop rbx
    ret

# Behind all that is said of the node rbx: the nodes of its choice, or what it says nothing about.  Clobbers all
# caller-saved registers.
sb_finish:
    cmp qword ptr [rip+sb_err], 0
    jne 9f
    cmp qword ptr [rbx+N_ANY], 0
    je .Le_plain
    lea rcx, [rip+sb_e3]
    cmp dword ptr [rip+sb_deep], SB_DEEP
    jae sb_wrong
    inc dword ptr [rip+sb_deep]
    push r12
    push r13
    push r14
    call sb_fewer
    mov rsi, [rbx+N_ANY]
    call sb_list
    mov r12, rax                    # r12 = where the next one goes
    mov r14d, ecx
    mov [rbx+N_ALTS], rax
    cmp qword ptr [rip+sb_err], 0
    jne 8f
    mov rsi, [rbx+N_ANY]
    mov qword ptr [rbx+N_ANY], 0
    call js_first
1:  mov r13, rax
    test r13, r13
    jz 2f
    call sb_empty
    cmp qword ptr [rip+sb_err], 0
    jne 8f
    mov [r12], rax
    add r12, 8
    mov rdx, [rax+N_NEXT]
    mov rsi, rbx                    # with all that stands beside the choice
    mov rdi, rax
    mov ecx, N_SIZE/8
    rep movsq
    mov [rax+N_NEXT], rdx
    mov qword ptr [rax+N_TEXT], 0
    push rbx
    mov rbx, rax
    mov rsi, r13
    call sb_fill
    call sb_finish
    pop rbx
    cmp qword ptr [rip+sb_err], 0
    jne 8f
    mov rsi, r13
    call js_next
    jmp 1b
2:  mov [rbx+N_NALT], r14d
    xor eax, eax
    test r14d, r14d                 # a choice of nothing
    jz 4f
    mov rdx, [rbx+N_ALTS]
3:  mov rcx, [rdx]
    or eax, [rcx+N_BEG]
    add rdx, 8
    dec r14d
    jnz 3b
    mov [rbx+N_BEG], eax
    jmp 8f
4:  mov [rbx+N_TYPES], eax
8:  pop r14
    pop r13
    pop r12
    dec dword ptr [rip+sb_deep]
9:  ret
.Le_plain:
    push r12
    push r13
    push r14
    push rbp
    test dword ptr [rbx+N_FLAGS], NF_ENUM
    jz .Le_props
    mov eax, [rbx+N_NENUM]          # the listed values: a node for each of a choice has them all
    add eax, [rip+sb_nv]
    lea rcx, [rip+sb_e3]
    cmp eax, SB_VALUES
    jbe 2f
    call sb_wrong
    jmp .Le_out
2:  mov [rip+sb_nv], eax
    mov eax, [rbx+N_TYPES]          # a fraction is no integer: those are left out
    and eax, 9
    cmp eax, 8
    jne .Le_props
    mov r14d, [rbx+N_NENUM]
    test r14d, r14d
    jz .Le_props
    lea rdi, [r14*8]                # (the array may be that of other nodes too)
    call sb_alloc
    cmp qword ptr [rip+sb_err], 0
    jne .Le_out
    mov r12, [rbx+N_ENUM]
    mov [rbx+N_ENUM], rax
    mov r13, rax
3:  mov rax, [r12]
    mov rdx, [rax+E_LEN]
    call sb_spend
    mov rax, [r12]
    mov rcx, [rax+E_PTR]
    call sb_whole
    test eax, eax
    jz 4f
    mov rax, [r12]
    mov [r13], rax
    add r13, 8
4:  add r12, 8
    dec r14d
    jnz 3b
    sub r13, [rbx+N_ENUM]
    shr r13, 3
    mov [rbx+N_NENUM], r13d

.Le_props:                          # the nodes of its properties: other choices may have the same ones with others
    mov r13, [rbx+N_ITEMX]
    call sb_all
    mov [rbx+N_ITEMS], rax
    test dword ptr [rbx+N_TYPES], 2
    jz .Le_counts
    xor edx, edx                    # (each of these is asked for each property)
    mov r12, [rbx+N_ADDS]
21: test r12, r12
    jz 22f
    mov eax, [rbx+N_NENT]
    lea rdx, [rdx+rax+1]
    mov r12, [r12+R_NEXT]
    jmp 21b
22: call sb_spend
    xor r13d, r13d                  # that of others: all that is said of them holds
    mov r12, [rbx+N_ADDS]
    test r12, r12
    jnz 3f
    test dword ptr [rbx+N_FLAGS], NF_OTHER  # as in llama.cpp: where there are "properties" no other comes, unless
    jnz 5f                          # the schema says so
    test dword ptr [rbx+N_FLAGS], NF_PROP
    jz 5f
    xor eax, eax
    jmp 6f
3:  mov rdi, [r12+R_PAT]
    test dword ptr [r12+R_FLAGS], 1
    jnz 32f
    xor eax, eax
    test dword ptr [r12+R_FLAGS], 2
    jnz 6f
    mov rdi, [r12+R_TEXT]
32: call sb_also
    mov r12, [r12+R_NEXT]
    test r12, r12
    jnz 3b
5:  call sb_all
6:  mov [rbx+N_ADDL], rax
    mov r12, [rbx+N_PROPS]
    xor r14d, r14d                  # r14 = those seen: of one that is there twice the first holds
.Le_prop:
    test r12, r12
    jz .Le_propend
    cmp qword ptr [rip+sb_err], 0
    jne .Le_propend
    mov ecx, [r12+E_BIT]
    bt r14, rcx
    jc .Le_propnext
    bts r14, rcx
    mov r13, [r12+E_TEXT]
    test r13, r13
    jnz 1f
    mov rax, [rbx+N_ADDL]           # one that only "required" names is one of the others,
    test rax, rax
    jnz 4f
    mov rax, [rip+sb_any]           # or any value where nothing is said of those
    cmp qword ptr [rbx+N_ADDS], 0
    je 4f
    jmp 3f
1:  mov rbp, [rbx+N_ADDS]           # an object that does not describe it itself has it among its others
2:  test rbp, rbp
    jz 23f
    test dword ptr [rbp+R_FLAGS], 1
    jnz 22f
    mov ecx, [r12+E_BIT]
    mov rax, [rbp+R_MASK]
    bt rax, rcx
    jc 22f
    test dword ptr [rbp+R_FLAGS], 2
    jnz 3f
    mov rdi, [rbp+R_TEXT]
    call sb_also
22: mov rbp, [rbp+R_NEXT]
    jmp 2b
23: call sb_all
    jmp 4f
3:  lea rsi, [rip+sb_never]
    call sb_node
4:  mov rcx, [r12+E_NODE]
    cmp rcx, rax
    je .Le_propnext
    test rcx, rcx
    jnz 5f
    mov [r12+E_NODE], rax
    jmp .Le_propnext
5:  push rax                        # it is that of another choice
    mov rax, r12
    call sb_again
    pop rcx
    mov [rax+E_NODE], rcx
.Le_propnext:
    mov r12, [r12+E_NEXT]
    jmp .Le_prop
.Le_propend:

.Le_counts:
    mov rax, [rbx+N_MINL]
    cmp rax, [rbx+N_MAXL]
    jbe 5f
    and dword ptr [rbx+N_TYPES], ~64
5:  mov rax, [rbx+N_MINI]
    cmp rax, [rbx+N_MAXI]
    jbe 6f
    and dword ptr [rbx+N_TYPES], ~4
6:  xor r12d, r12d
    test dword ptr [rbx+N_BND], 1
    jz .Le_begins
    test dword ptr [rbx+N_TYPES], 8
    jz .Le_begins
    test dword ptr [rbx+N_FLAGS], NF_ENUM
    jnz .Le_begins
    test dword ptr [rbx+N_TYPES], 1
    jnz 68f
    vmovsd xmm0, [rbx+N_MIN]
    vmovsd xmm1, [rbx+N_MAX]
    vmovsd xmm2, [rip+sb_far]
    vxorpd xmm3, xmm3, xmm3
    vsubsd xmm3, xmm3, xmm2
    vmovsd xmm5, [rip+sb_one]       # a number without a fraction: so are its bounds (where one can get to)
    vucomisd xmm0, xmm3
    jb 65f
    vucomisd xmm0, xmm2
    ja 65f
    vcvttsd2si rax, xmm0
    vcvtsi2sd xmm4, xmm4, rax
    vucomisd xmm4, xmm0
    ja 64f
    jb 63f
    test dword ptr [rbx+N_BND], 2
    jz 64f
63: vaddsd xmm4, xmm4, xmm5
64: vmovsd [rbx+N_MIN], xmm4
65: vucomisd xmm1, xmm2
    ja 67f
    vucomisd xmm1, xmm3
    jb 67f
    vcvttsd2si rax, xmm1
    vcvtsi2sd xmm4, xmm4, rax
    vucomisd xmm4, xmm1
    jb 66f
    ja 651f
    test dword ptr [rbx+N_BND], 4
    jz 66f
651:
    vsubsd xmm4, xmm4, xmm5
66: vmovsd [rbx+N_MAX], xmm4
67: mov dword ptr [rbx+N_BND], 1
68: sub rsp, T_FR                   # is there a number, and how does it begin?
    mov r14, rsp
    mov r8, rbx
    xor r12d, r12d                  # r12 = N_BEG
    mov qword ptr [r14+T_FRAC], 0
    mov qword ptr [r14+T_NEG], 1
    call sb_start
    test eax, eax
    jz 69f
    mov r12d, 1 << 10
69: mov qword ptr [r14+T_NEG], 0
    mov qword ptr [r14+T_LEN], 1
691:
    call sb_range
    test eax, eax
    jz 692f
    mov rcx, [r14+T_NUM]
    bts r12, rcx
692:
    inc qword ptr [r14+T_NUM]
    cmp qword ptr [r14+T_NUM], 10
    jb 691b
    add rsp, T_FR
    test r12d, r12d
    jnz .Le_begins
    and dword ptr [rbx+N_TYPES], ~9
.Le_begins:                         # the bytes a value of it begins with; r12 = those of a number with bounds, or 0
    xor r13d, r13d
    lea r14, [rip+sb_begins]
    xor ebp, ebp
1:  movzx r11d, byte ptr [r14+rbp]
    call jt_kind
    test edx, [rbx+N_TYPES]
    jz 3f
    cmp edx, 8
    jne 2f
    test r12d, r12d
    jz 2f
    bt r12, rbp
    jnc 3f
2:  bts r13, rbp
3:  inc ebp
    cmp ebp, SB_BEGINS
    jb 1b
    test dword ptr [rbx+N_FLAGS], NF_ENUM
    jz 7f
    xor r12d, r12d                  # as one of the listed values does
    mov rsi, [rbx+N_ENUM]
    mov edi, [rbx+N_NENUM]
4:  dec edi
    js 6f
    mov rax, [rsi+rdi*8]
    mov rax, [rax+E_PTR]
    movzx eax, byte ptr [rax]
    mov ecx, SB_BEGINS
5:  dec ecx
    js 4b
    cmp [r14+rcx], al
    jne 5b
    bts r12, rcx
    jmp 4b
6:  and r13, r12
7:  mov [rbx+N_BEG], r13d
.Le_out:
    pop rbp
    pop r14
    pop r13
    pop r12
    ret

# Is the value rcx, as this server writes it, a number with a fraction?  -> eax = 0, or 1: it is not.  (1.0 and 25e-1
# times 10 are integers since draft 6.)  Clobbers rcx, rdx, rdi, r8 to r10.
sb_whole:
    movzx eax, byte ptr [rcx]
    cmp eax, '-'
    jne 1f
    inc rcx
    movzx eax, byte ptr [rcx]
1:  sub eax, '0'
    cmp eax, 9
    ja 8f
    xor edx, edx                    # behind the point: its digits and 1,
    xor r8d, r8d                    # how many of the last digits are 0,
    xor r9d, r9d                    # and is there another one?
2:  movzx eax, byte ptr [rcx]
    inc rcx
    cmp eax, '.'
    jne 3f
    mov edx, 1
    jmp 2b
3:  sub eax, '0'
    cmp eax, 9
    ja 5f
    test edx, edx
    jz 31f
    inc edx
31: inc r8d
    test eax, eax
    jz 2b
    xor r8d, r8d
    mov r9d, 1
    jmp 2b
5:  test r9d, r9d
    jz 8f
    test edx, edx
    jz 51f
    dec edx
51: sub edx, r8d                    # edx = the digits that must go before the point
    or eax, 0x20
    cmp eax, 0x35                   # (e, as in sb_number)
    jne 7f
    movzx eax, byte ptr [rcx]
    xor r10d, r10d
    cmp eax, '-'
    jne 52f
    mov r10d, 1
    inc rcx
52: cmp eax, '+'
    jne 53f
    inc rcx
53: xor edi, edi
54: movzx eax, byte ptr [rcx]
    inc rcx
    sub eax, '0'
    cmp eax, 9
    ja 55f
    imul edi, edi, 10
    add edi, eax
    cmp edi, 1000000
    jb 54b
55: test r10d, r10d
    jz 56f
    neg edi
56: sub edx, edi
7:  test edx, edx
    jle 8f
    xor eax, eax
    ret
8:  mov eax, 1
    ret

# N_NEED of all nodes, from SB_NEVER downwards until none changes.  Clobbers all caller-saved registers.
sb_needs:
    push rbx
    push rbp
1:  xor ebp, ebp
    mov rbx, [rip+sb_nodes]
2:  test rbx, rbx
    jz 3f
    mov edx, [rbx+N_NALT]
    add edx, [rbx+N_NENT]
    add edx, [rbx+N_NENUM]
    add edx, [rbx+N_NPFX]
    inc edx
    call sb_spend
    call sb_need
    cmp eax, [rbx+N_NEED]
    je 21f
    mov [rbx+N_NEED], eax
    mov ebp, 1
21: mov rbx, [rbx+N_NEXT]
    jmp 2b
3:  cmp qword ptr [rip+sb_err], 0
    jne 5f
    test ebp, ebp
    jnz 1b
    mov rbx, [rip+sb_nodes]         # other properties that can have no value: none
4:  test rbx, rbx
    jz 5f
    mov rax, [rbx+N_ADDL]
    test rax, rax
    jz 41f
    cmp dword ptr [rax+N_NEED], SB_NEVER
    jne 41f
    mov qword ptr [rbx+N_ADDL], 0
41: mov rbx, [rbx+N_NEXT]
    jmp 4b
5:  pop rbp
    pop rbx
    ret

# N_NEED of the node rbx as the others are now -> eax, with N_NEEDO and N_NEEDA.  Clobbers rcx, rdx, rsi, rdi, r8 to
# r11.
sb_need:
    mov r8d, [rbx+N_NALT]
    test r8d, r8d
    jz 2f
    mov eax, SB_NEVER               # of a choice the least
    mov r9, [rbx+N_ALTS]
1:  mov rcx, [r9]
    mov ecx, [rcx+N_NEED]
    cmp ecx, eax
    cmovb eax, ecx
    add r9, 8
    dec r8d
    jnz 1b
    ret
2:  test dword ptr [rbx+N_FLAGS], NF_ENUM
    jz 4f
    mov r8d, -1                     # of the values it can have the most
    mov r9, [rbx+N_ENUM]
    mov r10d, [rbx+N_NENUM]
3:  test r10d, r10d
    jz 32f
    mov rcx, [r9]
    mov rcx, [rcx+E_PTR]
    movzx r11d, byte ptr [rcx]
    call jt_kind
    test edx, [rbx+N_TYPES]
    jz 31f
    mov rcx, [r9]
    mov ecx, [rcx+E_BIT]
    cmp ecx, r8d
    cmovg r8d, ecx
31: add r9, 8
    dec r10d
    jmp 3b
32: mov eax, SB_NEVER
    cmp r8d, JC_DEPTH               # (none: -1)
    cmovbe eax, r8d
    ret
4:  mov r10d, SB_NEVER              # an object: its properties that must be there
    test dword ptr [rbx+N_TYPES], 2
    jz 6f
    xor r10d, r10d
    mov r9, [rbx+N_PROPS]
    mov r11, [rbx+N_REQ]
5:  test r9, r9
    jz 52f
    mov ecx, [r9+E_BIT]             # (of one that is there twice the first holds)
    btr r11, rcx
    jnc 51f
    mov rcx, [r9+E_NODE]
    mov ecx, [rcx+N_NEED]
    cmp ecx, r10d
    cmova r10d, ecx
51: mov r9, [r9+E_NEXT]
    jmp 5b
52: inc r10d
    mov ecx, SB_NEVER
    cmp r10d, JC_DEPTH
    cmova r10d, ecx
6:  mov [rbx+N_NEEDO], r10d
    mov r11d, SB_NEVER              # an array: its first items
    test dword ptr [rbx+N_TYPES], 4
    jz 8f
    xor r11d, r11d
    xor r8d, r8d
    mov r9, [rbx+N_PFX]
7:  cmp r8, [rbx+N_MINI]
    jae 72f
    mov rcx, [rbx+N_ITEMS]
    cmp r8d, [rbx+N_NPFX]
    jae 71f
    mov rcx, [r9+r8*8]
71: mov ecx, [rcx+N_NEED]
    cmp ecx, r11d
    cmova r11d, ecx
    inc r8d
    cmp r8d, [rbx+N_NPFX]           # (all behind them are the same)
    jbe 7b
72: inc r11d
    mov ecx, SB_NEVER
    cmp r11d, JC_DEPTH
    cmova r11d, ecx
8:  mov [rbx+N_NEEDA], r11d
    xor eax, eax
    test dword ptr [rbx+N_TYPES], 0x78
    jnz 9f
    mov eax, r10d
    cmp r11d, eax
    cmovb eax, r11d
9:  ret

# ---- one byte ----

# May the byte al come behind the state rdi?  -> eax = 1, rsi = the state behind it, or eax = 0.
# Clobbers all caller-saved registers but xmm0 and xmm1.
sb_byte:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    sub rsp, SV_SIZE
    mov rbp, rsp                    # rbp = SV_*, rbx = the byte
    movzx ebx, al
    mov r12, rdi                    # r12 = a reading before it, r13 = how many are left,
    mov r15, rsi                    # r14 = the one behind it that is made, r15 = the state it is in
    mov rax, [r12+SB_JS]
    mov [rbp+SV_M0], rax
    mov rax, [r12+SB_JS+16]
    mov [rbp+SV_D0], rax
    mov rax, [r12+SB_JS+32]
    mov [rbp+SV_KEY], rax
    mov rax, [r12+SB_JS+8]
    mov [rbp+SV_CNT], rax
    xor eax, eax                    # its bit in N_BEG
    mov ecx, SB_BEGINS
    lea rdx, [rip+sb_begins]
1:  dec ecx
    js 12f
    cmp [rdx+rcx], bl
    jne 1b
    bts rax, rcx
12: mov [rbp+SV_BEG], rax
    mov r13, [r12+SB_N]
    mov rsi, r12
    mov rdi, r15
    mov ecx, 7
    rep movsq
    mov qword ptr [r15+SB_N], 0
    add r12, SB_TH
    mov r8, r15
    mov al, bl
    call jc_step
    jc .Lb_no
    mov rax, [r15+SB_JS]
    mov rdx, [r15+SB_JS+16]
    mov [rbp+SV_D1], rdx
    cmp qword ptr [rbp+SV_D0], 0    # an answer that is no container ends with its last byte, and one that
    jne 2f                          # is a number with the token that ends an answer
    mov rcx, [rbp+SV_M0]
    cmp rcx, JM_VALUE
    jne 1f
    cmp bl, ' '
    jbe .Lb_no                      # nothing stands before it
    jmp 2f
1:  sub rcx, JM_MINUS
    cmp rcx, JM_EXP-JM_MINUS
    ja 11f
    lea rcx, [rax-JM_MINUS]
    cmp rcx, JM_EXP-JM_MINUS
    ja .Lb_no
    jmp 2f
11: cmp rax, JM_AFTER
    jne 2f
    mov eax, JM_DONE
    mov [r15+SB_JS], rax
2:  mov [rbp+SV_M1], rax
3:  call sb_read
    add r12, T_SIZE
    dec r13
    jnz 3b
    cmp qword ptr [r15+SB_N], 0
    je .Lb_no
    mov eax, 1
    jmp .Lb_out
.Lb_no:
    xor eax, eax
.Lb_out:
    add rsp, SV_SIZE
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret

# A copy of the reading r12 as the next of the state r15 -> r14, eax = 1; it counts when sb_keep says so.  eax = 0:
# there is no place for one more.  Clobbers rcx, rsi, rdi.
sb_slot:
    mov rax, [r15+SB_N]
    mov rcx, [rbp+SV_D0]            # (it is copied, and sb_keep compares it with so many)
    add rcx, 4
    lea rdi, [rax+12]
    imul rdi, rcx
    shr rdi, 2
    add [rip+sb_steps], rdi
    cmp rax, SB_MAX
    jae 1f
    imul rdi, rax, T_SIZE
    lea rdi, [r15+rdi+SB_TH]
    mov r14, rdi
    mov rsi, r12
    mov rcx, [rbp+SV_D0]
    lea rcx, [rcx+rcx*2+T_FR/8]
    rep movsq
    mov eax, 1
    ret
1:  xor eax, eax
    ret

# The reading r14 stays, unless there is one like it.  Clobbers rax, rcx, rdx, rdi, r8.
sb_keep:
    mov r8, [rbp+SV_D1]
    lea r8, [r8+r8*2+T_FR/8]
    lea rdi, [r15+SB_TH]
1:  cmp rdi, r14
    jae 4f
    xor ecx, ecx
2:  mov rax, [rdi+rcx*8]
    cmp rax, [r14+rcx*8]
    jne 3f
    inc rcx
    cmp rcx, r8
    jb 2b
    ret
3:  add rdi, T_SIZE
    jmp 1b
4:  inc qword ptr [r15+SB_N]
    ret

# The value the reading r14 was at is there.  Clobbers rax, rcx, rdi.
sb_clear:
    mov rdi, r14
    mov ecx, T_FR/8
    xor eax, eax
    rep stosq
    ret

# Has a value of the node rsi a place in the open containers?  -> eax = 1 or 0.  Clobbers rcx.
sb_fits:
    xor eax, eax
    mov ecx, [rsi+N_NEED]
    add rcx, [rbp+SV_D0]
    cmp rcx, [rip+sb_lim]
    setbe al
    ret

# The innermost open container of the reading r14 -> rdi (F_*), rsi = its node.
sb_frame:
    mov rdi, [rbp+SV_D0]
    dec rdi
    imul rdi, rdi, F_SIZE
    lea rdi, [r14+rdi+T_FR]
    mov rsi, [rdi+F_NODE]
    ret

# The node of the next item of the array rdi, rsi (sb_frame) -> rax, or 0: none may come.  Clobbers rcx, rdx, rsi.
sb_item:
    mov rcx, [rdi+F_CNT]
    cmp rcx, [rsi+N_MAXI]
    jae 8f
    mov edx, [rsi+N_NPFX]
    cmp rcx, rdx
    jae 1f
    mov rax, [rsi+N_PFX]
    mov rsi, [rax+rcx*8]
    jmp 2f
1:  mov rsi, [rsi+N_ITEMS]
2:  call sb_fits
    test eax, eax
    jz 9f
    mov rax, rsi
    ret
8:  xor eax, eax
9:  ret

# May the object rdi, rsi (sb_frame) have one more property?  -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, r8 to r10.
sb_more:
    mov ecx, [rsi+N_NENT]
    add [rip+sb_steps], rcx
    mov r10, rsi
    mov r9, [rdi+F_SEEN]
    mov rsi, [r10+N_ADDL]
    test rsi, rsi
    jz 1f
    call sb_fits
    test eax, eax
    jnz 9f
1:  mov r8, [r10+N_PROPS]
2:  xor eax, eax
    test r8, r8
    jz 9f
    mov ecx, [r8+E_BIT]
    bt r9, rcx
    jc 3f
    mov rsi, [r8+E_NODE]
    call sb_fits
    test eax, eax
    jnz 9f
    mov ecx, [r8+E_BIT]             # (one that is described twice: the later one, which comes first, holds)
    bts r9, rcx
3:  mov r8, [r8+E_NEXT]
    jmp 2b
9:  ret

# The names of the object r10 that go on with the byte rbx behind the T_LEN bytes that are there, without those with a bit
# in r9 -> rax = one, or 0; their bits in T_NUM.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
sb_goes:
    not r9
    mov rdx, [r14+T_LEN]
    test rdx, rdx
    jz 1f
    and r9, [r14+T_NUM]
1:  xor eax, eax
    xor r8d, r8d
    mov rsi, [r10+N_PROPS]
2:  test rsi, rsi
    jz 4f
    mov ecx, [rsi+E_BIT]
    bt r9, rcx
    jnc 3f
    mov rdi, [rsi+E_PTR]            # (it ends with a quotation mark, behind which no byte is asked for)
    cmp [rdi+rdx], bl
    jne 3f
    bts r8, rcx
    test rax, rax                   # (of one that is there twice the first holds)
    cmovz rax, rsi
3:  mov rsi, [rsi+E_NEXT]
    jmp 2b
4:  mov [r14+T_NUM], r8
    ret

# A value of N_ENUM goes on with the byte rbx -> eax = 1, or 0.  Those that begin as what is there are the ones from T_REF
# to T_NUM; the next byte of them rises.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
sb_match:
    mov rdx, [r14+T_LEN]
    mov rsi, [r14+T_REF]
    mov rdi, [r14+T_NUM]
    movzx ecx, bl                   # the first with this byte or one behind it,
    call sb_half
    mov r9, rsi
    mov rdi, [r14+T_NUM]
    inc ecx                         # and the first behind that
    call sb_half
    xor eax, eax
    cmp r9, rsi
    je 9f
    mov [r14+T_REF], r9
    mov [r14+T_NUM], rsi
    inc rdx
    mov [r14+T_LEN], rdx
    mov eax, 1
9:  ret

# The first place from rsi to rdi whose value has at rdx a byte of ecx or more -> rsi.  Clobbers rax, rdi, r8.
sb_half:
1:  cmp rsi, rdi
    jae 9f
    mov r8, rdi
    sub r8, rsi
    shr r8, 4
    lea r8, [rsi+r8*8]
    mov rax, [r8]
    mov rax, [rax+E_PTR]
    movzx eax, byte ptr [rax+rdx]
    cmp eax, ecx
    jae 2f
    lea rsi, [r8+8]
    jmp 1b
2:  mov rdi, r8
    jmp 1b
9:  ret

# The byte rbx behind the reading r12: none, one or more in the state r15.  Clobbers r14 and all caller-saved registers
# but xmm0 and xmm1.
sb_read:
    call sb_slot
    test eax, eax
    jz .Ld_ret
    mov rax, [rbp+SV_M0]
    cmp qword ptr [r14+T_LIT], 1
    je 1f
    lea rcx, [rax-JM_MINUS]
    cmp rcx, JM_EXP-JM_MINUS
    ja 2f
    mov rcx, [rbp+SV_M1]            # in a number
    sub rcx, JM_MINUS
    cmp rcx, JM_EXP-JM_MINUS
    ja 11f
    call sb_digit
    test eax, eax
    jz .Ld_ret
    jmp sb_keep
11: call sb_numend                  # it is over, and the byte is what comes behind a value
    test eax, eax
    jz .Ld_ret
    call sb_clear
    jmp .Ld_after
1:  call sb_match
    test eax, eax
    jz .Ld_ret
    mov rcx, [r14+T_REF]            # (no other one begins with a whole one)
    mov rcx, [rcx]
    mov rcx, [rcx+E_LEN]
    cmp rcx, [r14+T_LEN]
    je .Ld_done
    jmp sb_keep
2:  cmp rax, JM_VALUE
    je .Ld_value
    cmp rax, JM_ARR0
    je .Ld_value
    cmp rax, JM_OBJ0
    je .Ld_key0
    cmp rax, JM_KEY
    je .Ld_key0
    cmp rax, JM_AFTER
    je .Ld_after
    cmp rax, JM_LIT
    je .Ld_lit
    cmp rax, JM_COLON
    je sb_keep
    cmp qword ptr [rbp+SV_KEY], 0   # in a string
    jne .Ld_key
    cmp rax, JM_STR
    jne .Ld_escape                  # (a character is counted with its first byte)
    mov rsi, [r14+T_VAL]
    mov rcx, [r14+T_CNT]
    cmp bl, '"'
    je 3f
    cmp rcx, [rsi+N_MAXL]
    jae .Ld_ret
    inc rcx
    mov [r14+T_CNT], rcx
    jmp sb_keep
3:  cmp rcx, [rsi+N_MINL]
    jb .Ld_ret
.Ld_done:
    call sb_clear
    jmp sb_keep
.Ld_ret:
    ret
.Ld_escape:                         # \ud83d\ude00 is one character: where they are counted those come as themselves
    cmp rax, JM_HEX
    jne sb_keep
    cmp qword ptr [rbp+SV_CNT], 4
    jne sb_keep
    mov eax, ebx
    or eax, 0x20
    cmp eax, 'd'
    jne sb_keep
    mov rsi, [r14+T_VAL]
    cmp qword ptr [rsi+N_MINL], 0
    jne .Ld_ret
    cmp qword ptr [rsi+N_MAXL], -1
    jne .Ld_ret
    jmp sb_keep
.Ld_lit:
    mov rcx, [rbp+SV_M1]
    cmp rcx, JM_LIT
    je sb_keep
    jmp .Ld_done

.Ld_value:                          # a value begins
    cmp bl, ' '
    jbe sb_keep
    cmp bl, ']'
    je .Ld_shut
    mov rsi, [r14+T_VAL]
    test rsi, rsi
    jnz sb_value
    call sb_frame
    call sb_item
    test rax, rax
    jz .Ld_ret
    mov rsi, rax
    jmp sb_value

.Ld_after:                          # behind a value
    cmp bl, ' '
    jbe sb_keep
    cmp bl, '}'
    je .Ld_shut
    cmp bl, ']'
    je .Ld_shut
    call sb_frame                   # a comma: only where something may come behind it
    cmp qword ptr [rbp+SV_M1], JM_KEY
    je 1f
    call sb_item
    test rax, rax
    jz .Ld_ret
    jmp sb_keep
1:  call sb_more
    test eax, eax
    jz .Ld_ret
    jmp sb_keep

.Ld_shut:                           # a container ends
    call sb_frame
    cmp bl, ']'
    je 1f
    mov rax, [rdi+F_SEEN]
    mov rcx, [rsi+N_REQ]
    and rax, rcx
    cmp rax, rcx
    jne .Ld_ret
    jmp .Ld_done
1:  mov rax, [rdi+F_CNT]
    cmp rax, [rsi+N_MINI]
    jb .Ld_ret
    jmp .Ld_done

.Ld_key0:                           # a name begins, or the object ends
    cmp bl, ' '
    jbe sb_keep
    cmp bl, '}'
    je .Ld_shut
    call sb_frame
    call sb_more
    test eax, eax
    jz .Ld_ret
    jmp sb_keep                     # (T_REF and T_LEN are 0)

.Ld_key:                            # in a name, or at its end
    cmp qword ptr [r14+T_LEN], -1
    je .Ld_other
    call sb_frame
    mov r10, rsi
    mov r11, rdi
    xor r9d, r9d                    # where no other names may come those that are there are none, and what a name
    mov rsi, [r10+N_ADDL]           # begins with is that of one that may
    test rsi, rsi
    jz 1f
    call sb_fits
    test eax, eax
    jnz 2f
1:  mov ecx, [r10+N_NENT]
    lea rcx, [rcx+rcx*2]
    add [rip+sb_steps], rcx
    mov r9, [r11+F_SEEN]
    mov r8, [r10+N_PROPS]
    xor edx, edx                    # (of one that is there twice the first holds)
11: test r8, r8
    jz 2f
    mov ecx, [r8+E_BIT]
    bt rdx, rcx
    jc 12f
    bts rdx, rcx
    mov rsi, [r8+E_NODE]
    call sb_fits
    test eax, eax
    jnz 12f
    mov ecx, [r8+E_BIT]
    bts r9, rcx
12: mov r8, [r8+E_NEXT]
    jmp 11b
2:  mov ecx, [r10+N_NENT]
    add [rip+sb_steps], rcx
    call sb_goes
    test rax, rax
    jz 3f
    mov [r14+T_REF], rax
    mov rcx, [r14+T_LEN]
    inc rcx
    mov [r14+T_LEN], rcx
    cmp rcx, [rax+E_LEN]
    jne sb_keep
    mov ecx, [rax+E_BIT]            # its last byte
    mov rdx, [r11+F_SEEN]
    bt rdx, rcx
    jc .Ld_ret
    bts rdx, rcx
    mov [r11+F_SEEN], rdx
    mov rsi, [rax+E_NODE]
    jmp .Ld_named
3:  cmp qword ptr [rbp+SV_M0], JM_HEX
    je .Ld_ret
    mov rsi, [r10+N_ADDL]           # another one
    test rsi, rsi
    jz .Ld_ret
    call sb_fits
    test eax, eax
    jz .Ld_ret
    mov qword ptr [r14+T_LEN], -1
    mov qword ptr [r14+T_REF], 0
    mov qword ptr [r14+T_NUM], 0
.Ld_other:
    mov rax, [rbp+SV_M0]
    cmp rax, JM_ESC                 # one of the names must not be written in another way: no letter as \u
    jne 1f
    cmp bl, 'u'
    je .Ld_ret
    cmp bl, '/'
    je .Ld_ret
1:  cmp rax, JM_STR
    jne sb_keep
    cmp bl, '"'
    jne sb_keep
    call sb_frame
    mov rsi, [rsi+N_ADDL]
.Ld_named:                          # rsi = the node of its value
    call sb_fits
    test eax, eax
    jz .Ld_ret
    call sb_clear
    mov [r14+T_VAL], rsi
    jmp sb_keep

# A value of the node rsi begins with the byte rbx: a reading for each node it can be.  Clobbers as sb_read.
sb_value:
    mov ecx, [rsi+N_NALT]
    test ecx, ecx
    jz 2f
    push rsi
    push 0
1:  mov rsi, [rsp+8]
    mov rcx, [rsp]
    cmp ecx, [rsi+N_NALT]
    jae 11f
    cmp qword ptr [r15+SB_N], SB_MAX    # (there is no place for one more)
    jae 11f
    mov rsi, [rsi+N_ALTS]
    mov rsi, [rsi+rcx*8]
    inc qword ptr [rsp]
    inc qword ptr [rip+sb_steps]
    mov eax, [rsi+N_BEG]            # (there may be thousands, of which few begin so)
    test eax, [rbp+SV_BEG]
    jz 1b
    call sb_value
    jmp 1b
11: add rsp, 16
    ret
2:  mov eax, [rsi+N_BEG]
    test eax, [rbp+SV_BEG]
    jz 9f
    mov r11d, ebx
    call jt_kind
    test dword ptr [rsi+N_FLAGS], NF_ENUM
    jz 21f
    call sb_fits
    test eax, eax
    jz 9f
    jmp 23f
21: mov ecx, [rsi+N_NEEDO]          # a container
    cmp edx, 2
    je 22f
    cmp edx, 4
    jne 23f
    mov ecx, [rsi+N_NEEDA]
22: add rcx, [rbp+SV_D0]
    cmp rcx, [rip+sb_lim]
    ja 9f
23: mov r10, rsi
    call sb_slot
    test eax, eax
    jz 9f
    mov rsi, r10
    cmp qword ptr [r14+T_VAL], 0    # an item: it counts
    jne 3f
    push rsi
    call sb_frame
    inc qword ptr [rdi+F_CNT]
    pop rsi
3:  mov [r14+T_VAL], rsi
    test dword ptr [rsi+N_FLAGS], NF_ENUM
    jz 4f
    mov eax, 1
    mov ecx, 2
    cmp edx, 8
    cmove eax, ecx
    mov [r14+T_LIT], rax
    mov rax, [rsi+N_ENUM]
    mov [r14+T_REF], rax
    mov ecx, [rsi+N_NENUM]
    lea rax, [rax+rcx*8]
    mov [r14+T_NUM], rax
    call sb_match
    test eax, eax
    jz 9f
    jmp sb_keep
4:  test edx, 6
    jnz 5f
    cmp edx, 8
    jne sb_keep
    call sb_digit
    test eax, eax
    jz 9f
    jmp sb_keep
5:  mov rdx, [rbp+SV_D0]
    imul rdx, rdx, F_SIZE
    lea rdx, [r14+rdx+T_FR]
    mov [rdx+F_NODE], rsi
    mov qword ptr [rdx+F_SEEN], 0
    mov qword ptr [rdx+F_CNT], 0
    call sb_clear
    jmp sb_keep
9:  ret

# ---- numbers ----
# A number with bounds goes on while one can still be written that is within them: with the digits that are left of the
# SB_DIGITS it has at most.  With n of them left behind the digits p, the numbers from p to p + 1 are those from 10^n p
# to 10^n (p + 1) - 1, divided by 10^n; and so on for the others.

# The number of the reading r14 goes on with the byte rbx -> eax = 1, or 0.  Clobbers rcx, rdx, rsi, rdi, r8 to r11,
# xmm2 to xmm6.
sb_digit:
    cmp qword ptr [r14+T_LIT], 0
    jne sb_match
    mov r8, [r14+T_VAL]
    mov rcx, [rbp+SV_M1]
    cmp rcx, JM_DOT
    je 2f
    cmp rcx, JM_E
    je 3f
    cmp dword ptr [r8+N_BND], 0
    je 8f
    cmp rcx, JM_MINUS
    je 4f
    mov rcx, [r14+T_LEN]
    cmp rcx, SB_DIGITS
    jae 9f
    inc rcx
    mov [r14+T_LEN], rcx
    mov rcx, [r14+T_NUM]
    lea rcx, [rcx+rcx*4]
    lea rax, [rbx-'0']
    lea rcx, [rax+rcx*2]
    mov [r14+T_NUM], rcx
    cmp qword ptr [r14+T_FRAC], 0
    je sb_range
    inc qword ptr [r14+T_FRAC]
    jmp sb_range
2:  test dword ptr [r8+N_TYPES], 1
    jz 9f
    cmp dword ptr [r8+N_BND], 0
    je 8f
    cmp qword ptr [r14+T_LEN], SB_DIGITS
    jae 9f
    mov qword ptr [r14+T_FRAC], 1
    jmp sb_range
3:  test dword ptr [r8+N_TYPES], 1
    jz 9f
    cmp dword ptr [r8+N_BND], 0
    jne 9f
8:  mov eax, 1
    ret
4:  mov qword ptr [r14+T_NEG], 1
    jmp sb_start
9:  xor eax, eax
    ret

# The bounds of the number r14 without its sign -> xmm4, xmm5, r9d = N_BND.  r8 = its node.  Clobbers ecx, xmm3.
sb_bounds:
    mov r9d, [r8+N_BND]
    cmp qword ptr [r14+T_NEG], 0
    jne 1f
    vmovsd xmm4, [r8+N_MIN]
    vmovsd xmm5, [r8+N_MAX]
    ret
1:  vxorpd xmm3, xmm3, xmm3
    vsubsd xmm4, xmm3, [r8+N_MAX]
    vsubsd xmm5, xmm3, [r8+N_MIN]
    mov ecx, r9d                    # 2 and 4 change their places
    and ecx, 2
    shr r9d, 1
    and r9d, 2
    lea r9d, [r9+rcx*2+1]
    ret

# Can the number r14 begin, behind its sign?  r8 = its node -> eax = 1 or 0.  Clobbers as sb_range.
sb_start:
    mov qword ptr [r14+T_NUM], 0
    mov qword ptr [r14+T_LEN], 1
1:  call sb_range
    test eax, eax
    jnz 2f
    inc qword ptr [r14+T_NUM]
    cmp qword ptr [r14+T_NUM], 10
    jb 1b
2:  mov qword ptr [r14+T_NUM], 0
    mov qword ptr [r14+T_LEN], 0
    ret

# Is one of the integers from rax to rcx, divided by 10 to the rdx, within the bounds xmm4, xmm5, r9d?  -> eax = 1 or 0.
# The double nearest to a number of 15 digits is that of no other, and bounds were read as numbers are here, so
# comparing the doubles compares the numbers.  The smallest one that is not below the lower bound is within one of where
# the bound itself says it is.  Clobbers rsi, rdi, xmm2, xmm3, xmm6.
sb_reach:
    lea rsi, [rip+sb_pow]
    mov rdi, [rsi+rdx*8]
    vcvtsi2sd xmm3, xmm3, rdi
    vmulsd xmm2, xmm4, xmm3
    mov rdi, rcx
    vcvtsi2sd xmm6, xmm6, rcx
    vucomisd xmm2, xmm6
    jae 1f
    mov rdi, rax
    vcvtsi2sd xmm6, xmm6, rax
    vucomisd xmm2, xmm6
    jbe 1f
    vcvttsd2si rdi, xmm2
    dec rdi
1:  mov esi, 4
2:  cmp rdi, rax
    cmovl rdi, rax
    cmp rdi, rcx
    cmovg rdi, rcx
    vcvtsi2sd xmm2, xmm2, rdi
    vdivsd xmm2, xmm2, xmm3
    vucomisd xmm2, xmm4
    ja 3f
    jb 4f
    test r9d, 2
    jnz 4f
3:  vucomisd xmm2, xmm5
    jb 8f
    ja 9f
    test r9d, 4
    jz 8f
    jmp 9f
4:  inc rdi
    dec esi
    jnz 2b
9:  xor eax, eax
    ret
8:  mov eax, 1
    ret

# Is the number r14 within its bounds as it is?  r8 = its node -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r9,
# xmm2 to xmm6.
sb_exact:
    call sb_bounds
    mov rdx, [r14+T_FRAC]
    test rdx, rdx
    jz 1f
    dec rdx
1:  mov rax, [r14+T_NUM]
    mov rcx, rax
    jmp sb_reach

# Can the number r14 still get within its bounds?  r8 = its node -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r9 to
# r11, xmm2 to xmm6.
sb_range:
    add qword ptr [rip+sb_steps], 64    # (sb_reach, up to SB_DIGITS + 1 times)
    call sb_bounds
    mov r10d, SB_DIGITS
    sub r10, [r14+T_LEN]            # r10 = the digits left
    mov rax, [r14+T_NUM]
    test dword ptr [r8+N_TYPES], 1
    jz 3f
    lea rsi, [rip+sb_pow]
    mov rcx, [rsi+r10*8]
    imul rax, rcx
    lea rcx, [rax+rcx-1]
    mov rdx, r10
    mov r11, [r14+T_FRAC]
    test r11, r11
    jz 1f
    lea rdx, [rdx+r11-1]
    jmp sb_reach
1:  cmp qword ptr [r14+T_NUM], 0    # behind a 0 only a fraction comes
    je sb_reach
    mov r11, rax
2:  mov rax, r11                    # so many of them behind the point, down to none
    call sb_reach
    test eax, eax
    jnz 9f
    dec rdx
    jns 2b
    ret
3:  mov rcx, rax                    # an integer: with none of them, one and so on
    xor edx, edx
4:  mov r11, rax
    call sb_reach
    test eax, eax
    jnz 9f
    test r11, r11
    jz 9f
    lea rax, [r11+r11*4]
    add rax, rax
    lea rcx, [rcx+rcx*4]
    lea rcx, [rcx*2+9]
    dec r10
    jns 4b
    xor eax, eax
9:  ret

# The number of the reading r14 is over: may it be?  -> eax = 1 or 0.  Clobbers rcx, rdx, rsi, rdi, r8, r9, xmm2 to
# xmm6.
sb_numend:
    mov r8, [r14+T_VAL]
    cmp qword ptr [r14+T_LIT], 0
    jne 1f
    cmp dword ptr [r8+N_BND], 0
    jne sb_exact
    mov eax, 1
    ret
1:  mov rcx, [r14+T_REF]            # it is one of a list when the first that begins so is no longer
    mov rcx, [rcx]
    mov rcx, [rcx+E_LEN]
    xor eax, eax
    cmp rcx, [r14+T_LEN]
    sete al
    ret

# ---- tokens ----

# Before the first token of an answer (jc_reset) the state is made.  Clobbers rax, rcx, rdi.
sb_ready:
    cmp qword ptr [rip+jc_st], JM_TOP
    jne 9f
    cmp qword ptr [rip+sb_made], 0
    jne 9f
    mov qword ptr [rip+sb_made], 1
    mov rdi, [rip+sb_cur]
    mov ecx, (SB_TH+T_FR)/8
    xor eax, eax
    rep stosq
    mov rdi, [rip+sb_cur]
    mov qword ptr [rdi+SB_JS], JM_VALUE
    mov qword ptr [rdi+SB_N], 1
    mov rax, [rip+sb_top]
    mov [rdi+SB_TH+T_VAL], rax
    mov qword ptr [rip+sb_dead], 0
    mov qword ptr [rip+sb_asks], 0
    mov qword ptr [rip+tg_on], 1    # (see the head of this file)
    mov qword ptr [rip+tg_st+TS_ST], TG_LIT
9:  ret

# May the answer end here?  -> eax = 1 or 0.  Clobbers all caller-saved registers but xmm0 and xmm1.
sb_full:
    mov rsi, [rip+sb_cur]
sb_fullat:                          # the state rsi
    mov rcx, [rsi+SB_JS]
    mov eax, 1
    cmp rcx, JM_DONE
    je 9f
    xor eax, eax
    cmp qword ptr [rsi+SB_JS+16], 0
    jne 9f
    cmp rcx, JM_ZERO                # a number that is whole
    je 1f
    cmp rcx, JM_INT
    je 1f
    cmp rcx, JM_FRAC
    je 1f
    cmp rcx, JM_EXP
    jne 9f
1:  push r13
    push r14
    mov r13, [rsi+SB_N]
    lea r14, [rsi+SB_TH]
2:  call sb_numend
    test eax, eax
    jnz 3f
    add r14, T_SIZE
    dec r13
    jnz 2b
3:  pop r14
    pop r13
9:  ret

# The bytes rsi, rdx of them, behind the state rdi -> rax = the state behind them (sb_t1 or sb_t2), or 0: they
# cannot come.  Clobbers all caller-saved registers but xmm0 and xmm1.
sb_run:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    lea r13, [rsi+rdx]
    mov rbx, rdi
    mov r14, [rip+sb_t1]
    mov r15, [rip+sb_t2]
1:  mov al, [r12]
    mov rdi, rbx
    mov rsi, r14
    call sb_byte
    test eax, eax
    jz 2f
    mov rbx, r14                    # the state it is in, and the other one for the next
    mov r14, r15
    mov r15, rbx
    inc r12
    cmp r12, r13
    jb 1b
    mov rax, rbx
2:  pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# In dnc_tok (zzchat.s), in the place of jc_tok: may token edi come next?  -> eax = 1 or 0.  Clobbers all
# caller-saved registers but xmm0 and xmm1.
sb_tok:
    cmp qword ptr [rip+sb_on], 0
    je jc_tok
    push rdi
    call sb_ready
    pop rdi
    mov eax, edi
    cmp rax, [rip+jc_end1]
    je 7f
    cmp rax, [rip+jc_end2]
    je 7f
    cmp rax, [rip+jc_spec]
    jae 8f
    mov rcx, [rip+sb_cur]
    cmp qword ptr [rcx+SB_JS], JM_DONE
    je 8f
    call tok_piece
    test rdx, rdx
    jz 8f
    mov rsi, rax
    cmp qword ptr [rip+sb_asks], SB_ASKS    # a draft is one token, but else it may be a whole vocabulary: then most of
    jae 1f                          # them end here
    inc qword ptr [rip+sb_asks]
    jmp 5f
1:  push rsi
    push rdx
    call sb_bytes
    pop rdx
    pop rsi
    cmp rdx, 1                      # one byte: that is known
    je 21f
    cmp qword ptr [rip+sb_steps], SB_STEPS  # too much was done for this one place, while nobody else is served: of the
    jb 20f                          # tokens that are left only those are taken, unless nothing may come then
    cmp qword ptr [rip+sb_some], 0
    jne 8f
20: lea rdi, [rsi+rdx]
    mov r8, rsi
2:  movzx eax, byte ptr [r8]
    bt dword ptr [rip+sb_fs], eax
    jnc 8f
    cmp qword ptr [rip+sb_blank], 0 # what comes behind white space could have come before it
    je 5f
    cmp eax, ' '
    je 3f
    cmp eax, 10
    je 3f
    cmp eax, 9
    je 3f
    cmp eax, 13
    jne 5f
3:  inc r8
    cmp r8, rdi
    jb 2b
5:  mov rdi, [rip+sb_cur]
    cmp qword ptr [rip+sb_asks], SB_ASKS
    jbe 6f
    push rbx                        # thousands of tokens begin with the same byte: the state behind that one is kept
    push r12
    push r13
    mov r12, rsi
    mov r13, rdx
    movzx ebx, byte ptr [rsi]
    lea rcx, [rip+sb_slot1]
    movzx eax, byte ptr [rcx+rbx]
    test eax, eax
    jnz 51f
    mov rax, [rip+sb_nslot]
    cmp rax, SB_SLOTS
    jae 53f
    imul rsi, rax, SB_SIZE
    add rsi, [rip+sb_slots]
    mov eax, ebx
    call sb_byte
    test eax, eax
    jz 54f                          # (it may come: sb_fs)
    mov rax, [rip+sb_nslot]
    inc rax
    mov [rip+sb_nslot], rax
    lea rcx, [rip+sb_slot1]
    mov [rcx+rbx], al
51: dec eax
    imul rdi, rax, SB_SIZE
    add rdi, [rip+sb_slots]
    inc r12
    dec r13
53: mov rsi, r12
    mov rdx, r13
    pop r13
    pop r12
    pop rbx
6:  call sb_run
    test rax, rax
    setnz al
    movzx eax, al
    or [rip+sb_some], rax
    ret
21: movzx ecx, byte ptr [rsi]
    bt dword ptr [rip+sb_fs], ecx
    jnc 8f
    mov eax, 1
    ret
54: pop r13
    pop r12
    pop rbx
    ret
7:  cmp qword ptr [rip+sb_dead], 0
    je sb_full
    mov eax, 1
    ret
8:  xor eax, eax
    ret

# In dnc_take, in the place of tg_take: token edi was chosen.  jc_st goes with it: src/zzwith.s asks it whether the
# answer is complete.  Clobbers all caller-saved registers.
sb_take:
    mov eax, edi
    cmp rax, [rip+jc_end1]
    je 9f
    cmp rax, [rip+jc_end2]
    je 9f
    cmp rax, [rip+jc_spec]
    jae 9f
    call tok_piece
    test rdx, rdx
    jz 9f
    mov rsi, rax
    mov rdi, [rip+sb_cur]
    call sb_run
    test rax, rax
    jz 9f
    mov qword ptr [rip+sb_made], 0  # (the next time there is none it is another answer)
    mov qword ptr [rip+sb_asks], 0
    mov qword ptr [rip+sb_dead], 0
    mov rcx, [rip+sb_cur]           # the two change their places
    mov [rip+sb_cur], rax
    cmp rax, [rip+sb_t1]
    jne 1f
    mov [rip+sb_t1], rcx
    jmp 2f
1:  mov [rip+sb_t2], rcx
2:  mov rsi, rax
    lea rdi, [rip+jc_st]
    mov ecx, 7
    rep movsq
9:  ret

# In dnc_first, in the place of tg_first and jt_first: the bytes that may come next into tg_fs.  Clobbers all
# caller-saved registers.
sb_first:
    cmp qword ptr [rip+tok_fb], 0
    jne 1f
    mov qword ptr [rip+tg_st+TS_ST], TG_CONTENT     # the table of the first bytes is made there
    call tg_first
    mov qword ptr [rip+tg_st+TS_ST], TG_LIT
1:  call sb_ready
    call sb_bytes
    lea rsi, [rip+sb_fs]
    lea rdi, [rip+tg_fs]
    mov ecx, 4
    rep movsq
    ret

# The bytes that are tokens, among those before jc_spec that are no marks (dnc_tok), into sb_lone: of a vocabulary that
# is once.  Clobbers all caller-saved registers but xmm0 and xmm1.
sb_alone:
    cmp qword ptr [rip+sb_known], 0
    jne 9f
    push rbx
    push r12
    mov r12, [rip+n_vocab]
    mov rax, [rip+jc_spec]
    cmp r12, rax
    cmova r12, rax
    xor ebx, ebx
1:  cmp rbx, r12
    jae 3f
    mov edi, ebx
    call tok_piece
    cmp rdx, 1
    jne 2f
    movzx eax, byte ptr [rax]
    mov rcx, [rip+dnc_types]
    test rcx, rcx
    jz 11f
    mov ecx, [rcx+rbx*4]
    cmp ecx, 1
    je 11f
    cmp ecx, 6
    jne 2f
11: bts dword ptr [rip+sb_lone], eax
    mov qword ptr [rip+sb_known], 1
2:  inc ebx
    jmp 1b
3:  pop r12
    pop rbx
9:  ret

# The bytes that may come behind the tokens so far into sb_fs, unless they are there; sb_dead when there is none.
# Clobbers all caller-saved registers but xmm0 and xmm1.
sb_bytes:
    cmp qword ptr [rip+sb_asks], SB_ASKS + 1
    je 9f
    mov qword ptr [rip+sb_asks], SB_ASKS + 1
    call sb_alone
    mov qword ptr [rip+sb_nslot], 0
    lea rdi, [rip+sb_slot1]
    mov ecx, 32
    xor eax, eax
    rep stosq
    push rbx
    push r12
    push r13
    lea r12, [rip+sb_fs]
    xor eax, eax
    mov [r12], rax
    mov [r12+8], rax
    mov [r12+16], rax
    mov [r12+24], rax
    mov r13d, 1                     # r13 = 1: none yet
    xor ebx, ebx
2:  mov rdi, [rip+sb_cur]
    mov rsi, [rip+sb_t1]
    mov al, bl
    call sb_byte
    test eax, eax
    jz 3f
    xor r13d, r13d
    bts dword ptr [r12], ebx
3:  inc ebx
    cmp ebx, 256
    jb 2b
    mov [rip+sb_dead], r13
    mov rsi, [rip+sb_cur]           # white space is text in a string and in a listed value, which is written as it was
    xor eax, eax                    # listed
    cmp qword ptr [rsi+SB_JS], JM_STR
    je 5f
    mov rcx, [rsi+SB_N]
    lea rdx, [rsi+SB_TH]
4:  cmp qword ptr [rdx+T_LIT], 0
    jne 5f
    add rdx, T_SIZE
    dec rcx
    jnz 4b
    mov eax, 1
5:  mov [rip+sb_blank], rax
    mov qword ptr [rip+sb_steps], 0
    lea rcx, [rip+sb_lone]          # one that may come and is a token?
    xor eax, eax
    mov edx, 4
6:  mov rsi, [r12+rdx*8-8]
    and rsi, [rcx+rdx*8-8]
    or rax, rsi
    dec edx
    jnz 6b
    mov [rip+sb_some], rax
    pop r13
    pop r12
    pop rbx
9:  ret
