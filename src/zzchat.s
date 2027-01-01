# The chat server for the dense decoders of zzdense.s (D113): `inferasm serve` with a model
# of one of those architectures.
#
# Nothing of the server is written a second time.  The requests are read, queued and refused
# by http.s and zserve.s, and answered by chat_complete (chat.s): the settings, the stream,
# stop strings, JSON answers, the reasoning, the usage and the line on stderr.  The two
# files know the big model in a few places; each of those calls a routine of this file in
# the place of an instruction of the same length, and the routine goes on to what stood
# there unless this server runs (dnc_on):
#   dnc_fibers  serve           no other fiber: one request at a time
#   dnc_models  handle          the answer to GET /v1/models, by the name in the file
#   dnc_find    chat_init       a control token the vocabulary may lack
#   dnc_model   the answers     the name of the model
#   dnc_prompt  sy_render       everything from the prompt to its logits: the template, the
#                               tokens, the kept conversation it goes on from, the pass.
#                               It goes on at chat_answer, behind the big model's own way.
#   dnc_begin, dnc_next         in the place of gen_begin and gen_next: the next token
#   dnc_keep, dnc_named         sy_keep, sy_complete: a decision (zzsys.s) is a prompt too, and
#                               ends at its logits
# The command `decide` (dnc_decide) goes the same way without a server.
#
# The template of a file is a program (Jinja), which is not run.  Six forms are written here:
#   ChatML      <|im_start|>role LF text <|im_end|> LF, with the system text the template
#               has for a conversation without one (Qwen2.5, Hermes)
#   Qwen3's     the same with the reasoning, which most of them close when it is not asked for;
#               Qwen3.5's opens it when it is
#   Llama 3's   <|start_header_id|>role<|end_header_id|> LF LF text <|eot_id|>, from 3.1 on
#               with the two dates in the system turn
#   Granite's   <|start_of_role|>role<|end_of_role|>text<|end_of_text|> LF, with one of six
#               system texts for a conversation without one, or none (D124)
#   SmolLM3's   ChatML behind a system turn that says the date and whether to reason (D124)
#   Granite 4.2's  ChatML with a system turn always, <think></think> before the answers to
#               earlier questions, and in the last question a word on the effort when that is
#               low (D126)
# A template is not run.  The table zztpl.inc has the hashes of those that were compared with
# jinja2 (tools/chat_templates.py) and what the form needs to know of each; a file with
# another template is refused at the start.
# The marks are tokens only where this file writes them: the same letters in a message are
# text (0xff in pbuf marks a token, js_str drops that byte).
#
# A conversation is its tokens and the keys and values of them, dn_ctx cells a head.  There
# are 1 + n_park (-c) of these places, all made at the start (memory is used as far as a
# conversation reaches).  dn_attn finds the caches in dn_lt, so to take another place is to
# write its addresses there; to go back in one is to set dn_past.  A model with linear
# attention (zzdnlin.s) can go back only to where its states were put aside: in the prompt of a
# conversation where the turn of the answer begins, in that of a decision where its text does.
#
# Linked in the section zcode (docs/agent-engineering.md, Code placement): nothing moves.
#
# In this file r15 = the end of the prompt that is being written: it moves on with that, and the
# comments do not say it again.
.include "defs.inc"
.equ DN_NUMBERS, 1                  # of dense.inc the numbers alone: the tables are zzdense.s's
.include "dense.inc"

.equ DC_CTX, 32768                  # the most tokens of a conversation; the context_length if that is less
.equ DC_KEEP, 3                     # places besides the current one without -c: a client asks for a title,
                                    # tags and what to ask next after an answer, each a prompt of its own
.equ DC_BIG, 12 << 20               # bytes of one message: more do not fit the context
.equ DS_KV, 0                       # a place: its addresses, the keys and the values of every block,
.equ DS_IDS, 8                      # its tokens,
.equ DS_N, 16                       # how many,
.equ DS_P, 24                       # where the answer's turn begins in its last prompt,
.equ DS_AGE, 32                     # when it was used (0: never),
.equ DS_Q, 40                       # 1: by a decision
.equ DS_SIZE, 48
.equ DT_CHATML, 0
.equ DT_LLAMA3, 1                   # the lowest 16 bits of an entry of zztpl.inc: this bit, and
.equ DTB_THINK, 1                   # Qwen3's reasoning,
.equ DTB_BLANK, 2                   # of which white space alone is none
.equ DTB_DATE, 3                    # the system turn with the two dates,
.equ DTB_TODAY, 4                   # the second that of today
.equ DTB_BOS, 5                     # the template writes the token before a text
.equ DTB_EOS, 6                     # it ends a message with the token that ends a text in the file
.equ DTB_PLAIN, 7                   # reasoning that is never closed: the model opens it, or does not
.equ DTB_HOLDS, 8                   # what a tool gave is a text that holds both marks anywhere
.equ DTB_CLOSED, 9                  # the reasoning is closed, whatever is asked
.equ DTB_OPENED, 10                 # Qwen3.5's: the prompt opens it, every text is trimmed, and each
                                    # answer behind the last question has the marks.  With it
.equ DTB_KEEPS, 2                   # every earlier answer has them,
.equ DTB_MERGES, 3                  # Unsloth's: an empty system text is none, a second one is joined
                                    # to the first and any later one left out, and
.equ DTB_SAYS, 4                    # Qwen3.8's: the system turn begins with how much effort is
                                    # asked for, and marks in the text of an answer are letters; with
                                    # DTB_MERGES all the first system texts are joined, but the empty ones
.equ DTB_JSON, 7                    # what is no text in a call stands there as JSON
.equ DTB_SMOL, 11                   # SmolLM3's form, with DTB_THINK
.equ DTB_GRANITE, 12                # Granite's: with it bits 1 to 3 are the number of its system
.equ DGB_TEXT, 1                    # text (dc_gtexts, 0 = none), and
.equ DGB_BLANK, 4                   # a blank, no line feed, stands behind a turn
.equ DGB_EMPTY, 7                   # an empty system text is none
.equ DGB_TAGS, 8                    # asked to reason, it ends the system text with dc_gthink, and
.equ DGB_HEADS, 9                   # the answer has <think> and <response>, or two headings
.equ DTB_ALWAYS, 13                 # the template opens the reasoning, whatever is asked
.equ DTB_BARE, 14                   # Granite 4.2's form, with DTB_THINK; with DT_LLAMA3 as well that of DeepSeek-R1:
                                        # with DTB_DATE the mark of an answer stands behind the question and the
                                        # system texts are joined, with DTB_TODAY one behind it brings the mark once more
.equ DTB_TOOLS, 15                  # tools in a form of zztool.s; with that of Qwen2.5 and Qwen3
.equ DTB_TWICE, 3                   # with doubled braces in the text behind them, and
.equ DTB_OWN, 4                     # with another default system text than without tools
.equ DTB_CODER, 11                  # Qwen3-Coder's form of tools (zzcoder.s): the bit of DTB_SMOL, without DTB_THINK.
.equ DCB_WAY, 2                     # With it bits 2 and 3 are dh_way, DTB_OWN is as above, and
.equ DCB_HELP, 7                    # the default system text does not name Qwen
.equ DT_SMOL, 2                     # (dnc_tpl of the three)
.equ DT_GRANITE, 3
.equ DT_BARE, 4
.equ DT_DEEP, 5
.equ DT_MISTRAL, 6                  # Mistral's form (zzmist.s): the bits of DT_LLAMA3 and DTB_SMOL
.equ DT_PLAIN, 7                    # a form of zzplain.s
.equ DT_JINJA, 8                    # none of these: the interpreter writes it (zzzjserve.s)
.equ DT_MOST, 1 << 16               # bytes of a template that the first table looks for
.equ DT_MUCH, 4096                  # the longest default system text that is left out more than once
.equ DC_MARK, 64                    # bytes of the longest mark in it
.equ DT_TRIES, 64                   # marks that are looked at for that text
.equ DT_LONG, 16                    # a default system text of so many is left out wherever it stands
.equ DC_SLOW, 1000                  # ms: a batch of a prompt that took longer is followed by a
.equ DC_FAST, 250                   # smaller one, and by a larger one when it took less
.equ DC_LEAST, 16
.equ DN_NONE, -2                    # no token of any file
.equ SP_BEGIN, 0                    # (dnc_part) nothing but white space yet
.equ SP_THINK, 1                    # in the reasoning (in_think 1 up to here)
.equ SP_BEHIND, 2                   # behind it
.equ SP_TEXT, 3                     # in the answer proper, which has a mark at its end
.equ SP_PLAIN, 4                    # in one that has none: take_token does all
.equ BUF_BIG, 16 << 20              # (as in chat.s)
.equ STOP_N, 4                      # (as in chat.s)

.section zvars,"aw",@nobits
.balign 8
dnc_vars:
dnc_on:     .skip 8                 # 1: this server runs
dnc_tpl:    .skip 8                 # the form of the prompt
dnc_think:  .skip 8                 # 1: with Qwen3's reasoning
dnc_date:   .skip 8                 # Llama 3: 1 the dates, 2 with that of today; 3 Granite, 4 SmolLM3, 5 Mistral
dnc_bos:    .skip 8                 # the token before a prompt, -1 = none
dnc_eh:     .skip 8                 # <|end_header_id|>
dnc_sys:    .skip 8                 # the system text of the template, 0 = none
dnc_pend:   .skip 8                 # the token of the answer the model has not read, -1 = none
dnc_cur:    .skip 8                 # the place in use
dnc_nsl:    .skip 8                 # places
dnc_clock:  .skip 8
dnc_port:   .skip 8
dnc_blank:  .skip 8                 # Qwen3: 1 = reasoning of white space alone is none
dnc_some:   .skip 8                 # dc_hist: the answer in work has reasoning
dnc_types:  .skip 8                 # the kinds of the tokens (i32), 0 = not in the file
dnc_plain:  .skip 8                 # 1: no closed reasoning in the prompt (DTB_PLAIN), 2: DTB_ALWAYS
dnc_holds:  .skip 8                 # 1: DTB_HOLDS
dnc_closed: .skip 8                 # 1: DTB_CLOSED
dnc_opened: .skip 8                 # 1: DTB_OPENED
dnc_keeps:  .skip 8                 # 1: DTB_KEEPS
dnc_merges: .skip 8                 # 1: DTB_MERGES
dnc_says:   .skip 8                 # 1: DTB_SAYS
dnc_sysn:   .skip 8                 # the length of dnc_sys, from dc_sysmarks on
dnc_why:    .skip 8                 # what is wrong with the request, for the command decide; 0: its prompt is too long
dnc_cli:    .skip 8                 # 1: the command decide: one place, and nothing is said of it
dnc_eos:    .skip 8                 # 1: eos_token has to be the mark that ends a message
dnc_gtext:  .skip 8                 # Granite: the number of its system text, 0 = none
dnc_sep:    .skip 8                 # what stands behind a turn of Granite's
dnc_empty:  .skip 8                 # 1: an empty system text is none there
dnc_marks:  .skip 8                 # Granite 3.2 and 3.3: 1 DGB_TAGS, 2 DGB_HEADS
dnc_part:   .skip 8                 # where the answer is: SP_*
dnc_nheld:  .skip 8                 # bytes of it that may be the beginning of a mark,
dnc_held:   .skip 32                # and these
dh_form:    .skip 8                 # tools (zztool.s): 1 the form of Qwen2.5 and Qwen3, 2 Granite 4's, 3 Qwen3.5's,
                                    # 4 Granite 4.2's, 5 Qwen3-Coder's, 6 Llama 3's, 7 to 9 Mistral's, 10 MiMo's, 11 MiniCPM5's, 0 none
dh_way:     .skip 8                 # Qwen3-Coder's: what of a schema is shown, and how (zzcoder.s)
dh_help:    .skip 8                 # 1: DCB_HELP
dh_twice:   .skip 8                 # 1: DTB_TWICE
dh_own:     .skip 8                 # 1: DTB_OWN: a request with tools must have a system text
dh_tc:      .skip 8                 # the tokens <tool_call> and </tool_call>
dh_etc:     .skip 8
dh_tools:   .skip 8                 # the first tool of the request, or 0
dh_one:     .skip 8                 # 1: one call at most
dh_json:    .skip 8                 # 1: DTB_JSON
dh_some:    .skip 8                 # the answer in work has a text before its calls
dh_first:   .skip 8                 # the message whose turn no template opens when a tool gave it, or 0
dh_t:       .skip 10*16             # the fixed texts: address and length
l3_on:      .skip 8                 # Llama 3's calls (zzllama.s), 1: the answer may be one, 2: it has begun and is none
l3_held:    .skip 8                 # 1: the call in work began with a brace, not with the mark
mi_bits:    .skip 8                 # Mistral's (zzmist.s): the row of the template,
mi_said:    .skip 8                 # its default system text, or 0,
mi_sys:     .skip 8                 # the tokens [SYSTEM_PROMPT] and [/SYSTEM_PROMPT], -1 = none,
mi_esys:    .skip 8
mi_bare:    .skip 8                 # the message whose answer has no end, or 0,
mi_ago:     .skip 8                 # and for dc_today: 1 the day before today
mt_kind:    .skip 8                 # the tools of Mistral's (zzmtool.s): which of its forms,
mt_marks:   .skip 8*8               # the tokens of its marks, -1 = text,
mt_at:      .skip 8                 # the message before which the tools stand, 0: behind the last,
mt_due:     .skip 8                 # 1: they are still to be written,
mt_idn:     .skip 8                 # 1: the call in work has an id of its own,
mt_idb:     .skip 24                # and this is it,
mt_made:    .skip 8                 # calls of the array so far
dnc_slots:  .skip (N_PARK+1)*DS_SIZE
    .skip 4096-(.-dnc_vars)         # a whole page, as zzdense.s has it

# The read-only data ends where these bytes put it.  GNU ld 2.46 (dl360p) and 2.47 begin .data and
# .bss at the places in a page that tests/place.txt records with 1,840 to 4,086 bytes here
# (measured with D155); 2,960 is the middle, so a text of zmsg may grow or shrink by 1,000 bytes.
# After a larger change run check-place with both.
.pushsection zmsg, "a", @progbits
    .skip 2960
.popsection

.section zcode,"ax",@progbits
.balign 32
.globl stop_first, tf_text, th_ends, fl_think, fl_done      # chat.s
.globl dnc_why, dnc_nheld, dnc_on, dnc_serve, dnc_fibers, dnc_models, dnc_find, dnc_model, dnc_prompt, dnc_begin, dnc_next
.globl dh_form, dh_twice, dh_own, dh_tc, dh_etc, dh_tools, dh_one, dh_some, dh_t, dnc_types, dnc_sys, dnc_sysn, dnc_pend     # zztool.s
.globl dh_way, dh_help, dc_markup, dc_role, dc_head, dc_gend, dc_close, dc_content, dc_calls, dc_trim, dc_trim35, dh_first, dh_json, dc_past, dc_t_think, dc_t_ethink     # zztool.s
.globl dnc_tgt, dnc_take, dnc_first            # gen.s
.globl mi_bits, mi_said, mi_sys, mi_esys, mi_bare, mi_ago, dnc_tpl, dnc_date, dnc_eos, dnc_eh, dc_today, dc_civil, dc_ready, dc_long     # zzmist.s
.globl mt_made, mt_kind, mt_marks, mt_at, mt_due, mt_idn, mt_idb, dnc_think, dnc_plain     # zzmtool.s, zzmist.s
.globl dc_bad, dc_valid, dc_e_tok, dc_markup, dnc_tpl, dnc_bos, dnc_opened, dc_ready, dc_long, dc_bare, dc_t_tr, dc_t_etr     # zzplain.s
.globl dnc_types, dnc_plain, dnc_think, dc_role, dc_no, dc_noend, tk_put, tk_text, tk_add     # zzzjserve.s
.globl l3_on, l3_held, dnc_valid, dnc_tok, dnc_keep, dnc_named, dnc_decide, dnc_bos
# A program without the model (tests/serve_stub.s) links this file too, and never turns it on.
.weak dn_v, dn_lt, dn_dim, dn_ctx, dn_past, dn_lg, dn_arch, dn_batch, dn_last, dn_init, dn_whole
.weak dn_first, dn_tokid, dn_ends, gn_end, gn_nend, em_on, em_name, em_j1, em_j2, em_je1, em_je2
.weak dn_params, dn_fd, read_text, dl_n, dl_room, dl_place, dl_keep, dl_legal
.weak batch_n, find_kv, tok_find, tok_n, dm_kbos, dm_keos, jc_tok, tg_tok

dc_ktpl:    .asciz "tokenizer.chat_template"
dc_ktypes:  .asciz "tokenizer.ggml.token_type"
dc_t_im:    .asciz "<|im_start|>"
dc_t_sh:    .asciz "<|start_header_id|>"
dc_t_eh:    .asciz "<|end_header_id|>"
dc_t_eot:   .asciz "<|eot_id|>"
dc_t_think: .asciz "<think>"
dc_t_ethink: .asciz "</think>"
dc_t_sys:   .asciz "<|im_start|>system"
dc_t_ime:   .asciz "<|im_end|>"
dc_t_tr:    .asciz "<tool_response>"
dc_t_etr:   .asciz "</tool_response>"
dc_t_none:  .asciz "none"
dc_t_sor:   .asciz "<|start_of_role|>"
dc_t_eor:   .asciz "<|end_of_role|>"
dc_t_eotx:  .asciz "<|end_of_text|>"
dc_t_user:  .asciz "<｜User｜>"           # DeepSeek-R1's
dc_t_asst:  .asciz "<｜Assistant｜>"
dc_t_eos:   .asciz "<｜end▁of▁sentence｜>"
dc_t_yes:   .asciz "/think"         # in a system text of SmolLM3's
dc_t_no:    .asciz "/no_think"
dc_t_over:  .asciz "/system_override"
dc_t_low:   .asciz "\n\n{reasoning effort: low}"     # Granite 4.2's
dc_t_xhigh: .ascii "Reasoning effort is set to xhigh. Please think carefully through the task, validate key assumptions, consider "     # Qwen3.8's
            .asciz "plausible alternatives, and prioritize correctness, consistency, and clarity in the final answer."
dc_t_brief: .ascii "Reasoning effort is set to low. Keep your thinking brief and focused, moving directly to the conclusion without "
            .asciz "unnecessary elaboration."
dc_t_medium: .asciz "medium"
    .balign 8
dt_known:
.include "zztpl.inc"
dt_kend:
dc_s1:      .asciz "inferasm: serve: "
dc_s2:      .asciz " conversations are kept, of up to "
dc_s3:      .asciz " tokens and "
dc_s4:      .asciz " MiB each (-c)\n"
dc_role0:   .asciz "system"
dc_role1:   .asciz "user"
dc_role2:   .asciz "assistant"
dc_role3:   .asciz "developer"
dc_role4:   .asciz "tool"
dc_nl:      .asciz "\n"
dc_nl2:     .asciz "\n\n"
dc_date1:   .asciz "\n\nCutting Knowledge Date: December 2023\nToday Date: "
dc_date2:   .asciz "26 Jul 2024"
dc_months:  .ascii "JanFebMarAprMayJunJulAugSepOctNovDec"
dc_longm:   .asciz "January"
            .asciz "February"
            .asciz "March"
            .asciz "April"
            .asciz "May"
            .asciz "June"
            .asciz "July"
            .asciz "August"
            .asciz "September"
            .asciz "October"
            .asciz "November"
            .asciz "December"
dc_blank:   .asciz " "
# The system texts of Granite's templates, each in two parts: before the date, and behind it
# (nothing there: no date).
dc_gtexts:  .asciz "Knowledge Cutoff Date: April 2024. You are Granite, developed by IBM. You are a helpful AI assistant."
            .asciz ""
            .asciz "Knowledge Cutoff Date: April 2024.\nToday's Date: "
            .asciz ".\nYou are Granite, developed by IBM. You are a helpful AI assistant."
            .asciz " Knowledge Cutoff Date: April 2024.\n Today's Date: "
            .asciz ". You are Granite, developed by IBM. You are a helpful AI assistant."
            .asciz "You are a helpful assistant. Please ensure responses are professional, accurate, and safe."
            .asciz ""
            .asciz "Knowledge Cutoff Date: April 2024.\nYou are Granite, developed by IBM. You are a helpful AI assistant."
            .asciz ""
# What Granite 3.2 and 3.3 put behind that text when the model shall reason, and the marks of
# such an answer: those that begin the reasoning, end it, and begin and end the answer proper.
dc_gthink:  .ascii "\nRespond to every user query in a comprehensive and detailed way. You can write down your thoughts and reasoning process before responding."
            .ascii " In the thought process, engage in a comprehensive cycle of analysis, summarization, exploration, reassessment, reflection, backtracing, and iteration to develop well-considered thinking process."
            .ascii " In the response section, based on various attempts, explorations, and reflections from the thoughts section, systematically present the final solution that you deem correct."
            .asciz " The response should summarize the thought process. Write your thoughts "
dc_gtags:   .asciz "between <think></think> and write your response between <response></response> for each user query."
dc_gheads:  .asciz "after 'Here is my thought process:' and write your response after 'Here is my response:' for each user query."
sp_tags:    .asciz "<think>"        # (SP_* each: a list that an empty text ends)
            .byte 0
            .asciz "</think>"
            .byte 0
            .asciz "<response>"
            .byte 0
            .asciz "</response>"
            .byte 0
sp_heads:   .asciz "Here is my thought process:"
            .asciz "Here's my thought process:"
            .byte 0
            .asciz "Here is my response:"
            .asciz "Here's my response:"
            .byte 0
            .byte 0
            .byte 0
dc_kthink:  .asciz "thinking"
# SmolLM3's system turn, and its two texts for a conversation without one.
dc_sm1:     .asciz "## Metadata\n\nKnowledge Cutoff Date: June 2025\nToday Date: "
dc_sm2:     .asciz "\nReasoning Mode: "
dc_sm3:     .asciz "\n\n## Custom Instructions\n\n"
dc_sm4:     .asciz "You are a helpful AI assistant named SmolLM, trained by Hugging Face."
dc_sm5:     .ascii " Your role as an assistant involves thoroughly exploring questions through a systematic thinking process before providing the final precise and accurate solutions."
            .ascii " This requires engaging in a comprehensive cycle of analysis, summarizing, exploration, reassessment, reflection, backtracking, and iteration to develop well-considered thinking process."
            .asciz " Please structure your response into two main sections: Thought and Solution using the specified format: "
dc_sm6:     .asciz " Thought section "
dc_sm7:     .ascii " Solution section. In the Thought section, detail your reasoning process in steps."
            .ascii " Each step should include detailed considerations such as analysing questions, summarizing relevant findings, brainstorming new ideas, verifying the accuracy of the current steps, refining any errors, and revisiting previous steps."
            .ascii " In the Solution section, based on various attempts, explorations, and reflections from the Thought section, systematically present the final solution that you deem correct."
            .asciz " The Solution section should be logical, accurate, and concise and detail necessary steps needed to reach the conclusion."
dc_jm:      .asciz ",\"model\":\""
.equ DC_JSKIP, 23                   # ,"model":"qwen4-35b-a3b in lit22, lit36 and lit40
    NAMED dc_e_none, "inferasm: serve: the model file has no chat template (docs/usage.md, With another model)\n"
    NAMED dc_e_tpl, "inferasm: serve: the chat template of the model file is none of those the server knows (docs/usage.md, With another model)\n"
    NAMED dc_e_tok, "inferasm: serve: the vocabulary has no token for a mark of the chat template\n"
    NAMED dc_e_voc, "inferasm: serve: the tokenizer of the model file has more tokens than the model has rows for\n"
    NAMED dc_e_keep, "inferasm: serve: conversations with a model of this architecture are not written to a file (-k)\n"
    NAMED dc_e_pool, "inferasm: decide: the model of the file is one for embeddings (pooling_type), which gives no answers\n"
    NAMED dc_e_ctx, "inferasm: serve: the context_length of the model is below 2\n"
dc_m_tools: .asciz "tools are not built for the chat template of this model"
dc_m_own:   .asciz "with the chat template of this model a request with tools must begin with a system message"
dc_m_first: .asciz "with the chat template of this model a request with tools must have a message behind its system message"
dc_m_none:  .asciz "messages must have at least one message"
dc_m_empty: .asciz "the chat template of this model writes nothing for these messages"
dc_m_role:  .asciz "every message must be an object with the role system, user, assistant or, where the model has tools, tool"
dc_m_long:  .asciz "the prompt does not fit the context of this engine\",\"code\":\"context_length_exceeded"

# ---- the start ----

# From em_serve (zzdense.s), behind dn_params: rbp = the arguments.  Does not return.
dnc_serve:
    cmp qword ptr [rip+keep_path], 0
    lea rsi, [rip+dc_e_keep]
    jne die
    mov rsi, [rbp+16]               # (checked in main.s)
    call parse_u64
    mov [rip+dnc_port], rax
    call dc_start
    mov dword ptr [rip+def_temp], 0x3f4ccccd    # 0.8, 0.95, 0.05 and 40: what llama.cpp takes
    mov dword ptr [rip+def_top_p], 0x3f733333   # when a request says nothing
    mov dword ptr [rip+def_min_p], 0x3d4ccccd
    mov dword ptr [rip+def_top_k], 40
    mov rdi, [rip+dnc_port]
    jmp serve

# `inferasm decide <request file> <files...>`, from dn_check (zzdense.s): rbp = the arguments.
# The answer of POST /v1/systemone to the document of the file, on stdout, as sy_cmd (zzsys.s)
# has it for the big model.  Does not return.
dnc_decide:
    push qword ptr [rbp+16]
    sub rsp, 8
    call dn_params
    cmp qword ptr [rip+dn_v+V_POOL*8], 0
    lea rsi, [rip+dc_e_pool]
    jne die
    mov qword ptr [rip+dn_fd], -1   # no layers are written (dn_dump)
    mov qword ptr [rip+dnc_cli], 1
    call dc_start
    xor eax, eax
    mov [rip+feed_hook], rax        # no client that could leave, and no request to save
    mov [rip+req_dir], rax
    add rsp, 8
    pop rdi
    call read_text
    mov r12, rax
    mov rsi, rax
    call js_valid
    cmp eax, 1
    lea rsi, [rip+sy_m_file]
    jne die
    mov rsi, r12
    call js_ws
    mov rdi, rsi
    mov esi, 1
    call sy_complete
    jmp exit_ok

# What both begin with, behind dn_params: the template, the model, its marks and the places.
# Clobbers every register but rsp.
dc_start:
    call dc_template
    mov rax, [rip+dn_v+V_CTX*8]
    mov ecx, DC_CTX
    test rax, rax
    cmovz rax, rcx
    cmp rax, rcx
    cmova rax, rcx
    cmp rax, 2
    lea rsi, [rip+dc_e_ctx]
    jb die
    mov [rip+dn_ctx], rax
    dec rax                         # zserve.s: so many tokens surely fit, those of the
    mov rsi, [rip+dnc_sys]          # template's own system text aside
    xor edx, edx
    test rsi, rsi
    jz 1f
    call cstr_len
1:  mov ecx, 1
    sub rax, rdx
    cmovle rax, rcx
    cmp qword ptr [rip+dh_form], 5  # Qwen3-Coder's list has a key twice, and repr() makes four bytes of one:
    jne 2f                          # at most four of the prompt for each that is counted there
    shr rax, 2
    cmovz rax, rcx
2:  cmp qword ptr [rip+dh_form], 11 # (MiniCPM5's calls have repr(), too)
    jne 3f
    shr rax, 2
    cmovz rax, rcx
3:  mov [rip+sv_most], rax
    call dn_whole
    call dn_init
    call dn_ends
    mov rax, [rip+tok_n]            # a token without a row would end the server at the request
    cmp rax, [rip+dn_dim+DM_V*8]    # that has it; a row without a token is never chosen
    lea rsi, [rip+dc_e_voc]
    ja die
    mov [rip+n_vocab], rax
    mov qword ptr [rip+em_on], 1    # a pass computes no logits: dn_last does, for one token
    mov qword ptr [rip+dnc_on], 1
    call chat_init
    call dc_tokens
    call dc_kinds
    call dc_sysmarks
    call dh_start
    jmp dc_places

# ---- the form of the template ----

# The form of the prompt, from the table of the templates that are known (src/zztpl.inc) ->
# dnc_tpl, dnc_think, dnc_blank, dnc_plain, dnc_date, dnc_eos, dnc_sys, dnc_bos.  Ends the program
# when the template of the file is not among them.  Clobbers every register but rbp and rsp.
dc_template:
    lea rsi, [rip+dc_ktpl]
    call find_kv
    test rax, rax
    lea rsi, [rip+dc_e_none]
    jz die
    cmp dword ptr [rax+K_TYPE], 8
    jne .Ldt_bad
    mov rax, [rax+K_VAL]
    mov r13, [rax]
    cmp r13, DT_MOST
    ja pl_known
    lea r12, [rax+8]                # the template: r12 .. r13
    add r13, r12
    call dc_default                 # r14 .. rbx = its default system text, r15 = the quote around it
    call mi_default                 # (Mistral's: r12 .. r13 without it)
    mov r8, 0xcbf29ce484222325      # the hash: FNV-1a, with a byte 1 for that text
    mov r9, 0x100000001b3
    mov rsi, r12
    mov r11, r14
    xor r10d, r10d                  # r10 = the bytes of the text when it is left out wherever it
    test r14, r14                   # stands: a long one that has no quote in it
    jz 1f
    mov rdi, rbx
    sub rdi, r14
    cmp rdi, DT_LONG
    jb 1f
    cmp rdi, DT_MUCH
    ja 1f
    mov rcx, r14
11: cmp byte ptr [rcx], '"'
    je 1f
    cmp byte ptr [rcx], '\''
    je 1f
    inc rcx
    cmp rcx, rbx
    jb 11b
    mov r10, rdi
1:  cmp rsi, r11                    # r11 = where it stands, until it is behind
    je 3f
    test r10, r10
    jz 4f
    mov rax, r13
    sub rax, rsi
    cmp rax, r10
    jb 4f
    xor ecx, ecx
2:  mov al, [rsi+rcx]
    cmp al, [r14+rcx]
    jne 4f
    inc rcx
    cmp rcx, r10
    jb 2b
3:  xor r11d, r11d                  # behind the text (which may be empty)
    mov rax, rbx
    sub rax, r14
    add rsi, rax
    mov eax, 1
    jmp 5f
4:  cmp rsi, r13
    jae 6f
    movzx eax, byte ptr [rsi]
    inc rsi
5:  xor r8, rax
    imul r8, r9
    jmp 1b
6:  lea rsi, [rip+dt_known]
    lea rdx, [rip+dt_kend]
7:  cmp rsi, rdx
    jae pl_known                    # (zzplain.s)
    mov rax, [rsi]
    movzx ecx, ax                   # what is known of it
    xor rax, r8
    add rsi, 8
    shr rax, 16
    jnz 7b
    bt ecx, DTB_GRANITE
    jc 10f
    mov eax, ecx
    and eax, DT_LLAMA3 | 1 << DTB_SMOL
    cmp eax, DT_LLAMA3 | 1 << DTB_SMOL
    je 12f
    and eax, DT_LLAMA3
    mov [rip+dnc_tpl], rax
    bt ecx, DTB_SMOL
    jnc 71f
    bt ecx, DTB_THINK
    jnc 11f
    mov qword ptr [rip+dnc_tpl], DT_SMOL
    mov qword ptr [rip+dnc_date], 4
71: bt ecx, DTB_BARE
    jnc 73f
    mov qword ptr [rip+dnc_tpl], DT_BARE
    test ecx, DT_LLAMA3
    jz 73f
    mov qword ptr [rip+dnc_tpl], DT_DEEP    # (dnc_date: 0 to 2, its DTB_DATE and DTB_TODAY)
73: bt ecx, DTB_ALWAYS
    adc qword ptr [rip+dnc_plain], 0
    bt ecx, DTB_ALWAYS
    adc qword ptr [rip+dnc_plain], 0
    bt ecx, DTB_THINK
    adc qword ptr [rip+dnc_think], 0
    bt ecx, DTB_BLANK
    adc qword ptr [rip+dnc_blank], 0
    bt ecx, DTB_PLAIN
    adc qword ptr [rip+dnc_plain], 0
    bt ecx, DTB_EOS
    adc qword ptr [rip+dnc_eos], 0
    bt ecx, DTB_HOLDS
    adc qword ptr [rip+dnc_holds], 0
    bt ecx, DTB_CLOSED
    adc qword ptr [rip+dnc_closed], 0
    bt ecx, DTB_OPENED
    jnc 75f
    xor eax, eax
    mov [rip+dnc_blank], rax        # (these bits say something else here)
    mov [rip+dnc_plain], rax
    inc eax
    mov [rip+dnc_opened], rax
    bt ecx, DTB_KEEPS
    adc qword ptr [rip+dnc_keeps], 0
    bt ecx, DTB_MERGES
    adc qword ptr [rip+dnc_merges], 0
    bt ecx, DTB_SAYS
    adc qword ptr [rip+dnc_says], 0
    bt ecx, DTB_JSON
    adc qword ptr [rip+dh_json], 0
    bt ecx, DTB_TOOLS
    jnc 72f
    mov qword ptr [rip+dh_form], 3
    jmp 72f
75: test ecx, DT_LLAMA3
    jnz 74f
    bt ecx, DTB_TOOLS
    jnc 74f
    mov qword ptr [rip+dh_form], 4
    cmp qword ptr [rip+dnc_tpl], DT_BARE
    je 72f
    mov qword ptr [rip+dh_form], 1
    bt ecx, DTB_TWICE
    adc qword ptr [rip+dh_twice], 0
    bt ecx, DTB_OWN
    adc qword ptr [rip+dh_own], 0
    jmp 72f
74: bt ecx, DTB_TOOLS               # Llama 3's (the others that come here have no tools)
    jnc 76f
    mov qword ptr [rip+dh_form], 6
76: bt ecx, DTB_DATE
    adc qword ptr [rip+dnc_date], 0
    bt ecx, DTB_TODAY
    adc qword ptr [rip+dnc_date], 0
72: push rcx
    test r14, r14
    jz 8f
    call dc_said
8:  pop rcx
    bt ecx, DTB_BOS
    adc qword ptr [rip+pl_own], 0
    jmp pl_first
12: call mi_known                   # Mistral's (the other bits say something else here)
    jmp 72b
11: mov qword ptr [rip+dh_form], 5  # Qwen3-Coder's (the other bits say something else here)
    mov eax, ecx
    shr eax, DCB_WAY
    and eax, 3
    mov [rip+dh_way], rax
    bt ecx, DCB_HELP
    adc qword ptr [rip+dh_help], 0
    bt ecx, DTB_OWN
    adc qword ptr [rip+dh_own], 0
    bt ecx, DTB_EOS
    adc qword ptr [rip+dnc_eos], 0
    jmp 72b
10: mov qword ptr [rip+dnc_tpl], DT_GRANITE     # (the other bits say something else here)
    mov qword ptr [rip+dnc_date], 3
    mov eax, ecx
    shr eax, DGB_TEXT
    and eax, 7
    mov [rip+dnc_gtext], rax
    lea rax, [rip+dc_nl]
    lea rdx, [rip+dc_blank]
    bt ecx, DGB_BLANK
    cmovc rax, rdx
    mov [rip+dnc_sep], rax
    bt ecx, DGB_EMPTY
    adc qword ptr [rip+dnc_empty], 0
    mov eax, ecx
    shr eax, DGB_TAGS
    and eax, 3
    mov [rip+dnc_marks], rax
    mov eax, ecx
    shr eax, DTB_TOOLS
    add eax, eax
    mov [rip+dh_form], rax          # 2 or 0
    bt ecx, DTB_EOS
    adc qword ptr [rip+dnc_eos], 0
    jmp 72b
# A file whose chat template is not known.  Does not return.
dc_bad:
.Ldt_bad:
    lea rsi, [rip+dc_e_tpl]
    jmp die

# The default system text of the template r12 .. r13: what stands between <|im_start|>system and
# its line feed and the next <|im_end|>, all in one literal, or outside of every tag.  Fine-tuned
# models change it more than anything else, so the hash leaves it out.  That is safe since all
# before it is in the hash: whether a literal is open there is the same as in the template that
# was compared, and the text does not end it.  The same as default() of tools/chat_templates.py.
# -> r14 .. rbx = the text, r14 = 0 without one; r15 = the quote before the mark, or 0.  Clobbers
# rax, rcx, rdx, rsi, rdi, r8, r9.
dc_default:
    mov rbx, r12
    mov r9d, DT_TRIES
1:  dec r9d                         # (each may look through the whole template)
    js 9f
    mov rsi, rbx
    mov rdx, r13
    lea rdi, [rip+dc_t_sys]
    call mem_find
    test rax, rax
    jz 9f
    lea rbx, [rax+1]
    xor r15d, r15d                  # the quote
    cmp rax, r12
    je 2f
    movzx ecx, byte ptr [rax-1]
    cmp ecx, '\''
    je 11f
    cmp ecx, '"'
    jne 2f
11: mov r15d, ecx
2:  lea r14, [rax+18]
    mov rcx, r13
    sub rcx, r14
    cmp rcx, 2
    jb 9f
    cmp byte ptr [r14], 10
    je 3f
    cmp word ptr [r14], 0x6e5c      # \n
    jne 1b
    inc r14
3:  inc r14
    mov rsi, r14
    mov rdx, r13
    lea rdi, [rip+dc_t_ime]
    call mem_find
    test rax, rax
    jz 9f
    mov rcx, r14
4:  cmp rcx, rax
    jae 8f
    movzx edx, byte ptr [rcx]
    cmp edx, 0xff                   # (in pbuf it marks a token)
    je 1b
    test edx, edx
    jz 1b
    cmp edx, 13                     # (Jinja makes a line feed of it)
    je 1b
    test r15d, r15d
    jz 6f
    cmp edx, r15d
    je 1b
    cmp edx, '\\'
    jne 5f
    inc rcx
    mov dl, [rcx]                   # (at the most the < of the mark)
    cmp dl, 'n'
    je 5f
    cmp dl, '\\'
    je 5f
    cmp dl, '\''
    je 5f
    cmp dl, '"'
    jne 1b
5:  inc rcx
    jmp 4b
6:  cmp dl, '\''
    je 1b
    cmp dl, '"'
    je 1b
    cmp dl, '\\'
    je 1b
    cmp dl, '{'
    je 1b
    cmp dl, '}'
    je 1b
    jmp 5b
8:  mov rbx, rax
    ret
9:  xor r14d, r14d
    ret

# The text r14 .. rbx without the escapes of a literal, r15 = its quote -> dnc_sys.  Clobbers all
# caller-saved registers.
dc_said:
    mov rdi, rbx
    sub rdi, r14
    inc rdi
    call alloc
    mov [rip+dnc_sys], rax
    mov rsi, r14
1:  cmp rsi, rbx
    jae 9f
    mov cl, [rsi]
    inc rsi
    cmp cl, '\\'
    jne 2f
    test r15d, r15d
    jz 2f
    mov cl, [rsi]
    inc rsi
    cmp cl, 'n'
    jne 2f
    mov cl, 10
2:  mov [rax], cl
    inc rax
    jmp 1b
9:  ret

# The marks in that text are tokens, as every mark a template writes: dnc_sys again, with byte 0xff
# and the id for each (pb_special), and dnc_sysn.  A mark of more than DC_MARK bytes, and every mark
# where the file does not say the kinds of its tokens, stays text.  Behind dc_kinds.  Clobbers all caller-saved
# registers, r13 and r14.
dc_sysmarks:
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    je pl_tokens
    ja jv_tokens
    mov rsi, [rip+dnc_sys]
    test rsi, rsi
    jz 1f
    call cstr_len
    call dc_markup
    mov [rip+dnc_sys], rax
    mov [rip+dnc_sysn], rdx
1:  ret

# The same for the text of rdx bytes at rsi -> rax = the new one, rdx = its length.
# Clobbers all caller-saved registers.
dc_markup:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rsi
    lea r13, [r12+rdx]              # r12 .. r13 = what is left
    lea rdi, [rdx+rdx*4+1]
    call alloc
    mov rbx, rax                    # rbx = the new text, r14 = its end
    mov r14, rax
1:  cmp r12, r13
    jae 5f
    mov r15, r13                    # the longest mark that stands here
    sub r15, r12
    mov eax, DC_MARK
    cmp r15, rax
    cmova r15, rax
2:  mov rsi, r12
    mov rdx, r15
    call tok_find
    cmp rax, -1
    je 3f
    mov rcx, [rip+dnc_types]
    test rcx, rcx
    jz 4f
    mov ecx, [rcx+rax*4]            # 2, 3 or 4: unknown, control, defined by the user
    sub ecx, 2
    cmp ecx, 2
    ja 3f
    mov byte ptr [r14], 0xff
    mov [r14+1], eax
    add r14, 5
    add r12, r15
    jmp 1b
3:  dec r15
    jnz 2b
4:  mov al, [r12]
    mov [r14], al
    inc r12
    inc r14
    jmp 1b
5:  mov rax, rbx
    mov rdx, r14
    sub rdx, rbx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# The tokens of the template's marks.  chat_init has looked up those of ChatML.  id_im_start
# begins a message and id_im_end ends it, and an answer, in every form.
# Clobbers all caller-saved registers.
dc_tokens:
    mov eax, -1                     # nothing opens a tool call, but in a request with tools
    xchg eax, [rip+id_tc]
    mov [rip+dh_tc], rax
    mov eax, -1
    xchg eax, [rip+id_etc]
    mov [rip+dh_etc], rax
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN   # (pl_tokens, jv_tokens)
    jae 3f
    push rbx
    push r12
    lea rsi, [rip+dc_t_sh]
    lea rbx, [rip+dc_t_eh]
    lea r12, [rip+dc_t_eot]
    cmp qword ptr [rip+dnc_tpl], DT_LLAMA3
    je 10f
    lea rsi, [rip+dc_t_sor]
    lea rbx, [rip+dc_t_eor]
    lea r12, [rip+dc_t_eotx]
    cmp qword ptr [rip+dnc_tpl], DT_GRANITE
    je 10f
    lea rsi, [rip+dc_t_user]        # (dnc_eh is the mark of an answer here)
    lea rbx, [rip+dc_t_asst]
    lea r12, [rip+dc_t_eos]
    cmp qword ptr [rip+dnc_tpl], DT_DEEP
    je 10f
    lea rsi, [rip+mi_t_inst]        # (and that of a question's end, behind which the answer begins, here)
    lea rbx, [rip+mi_t_einst]
    lea r12, [rip+mi_t_eos]
    cmp qword ptr [rip+dnc_tpl], DT_MISTRAL
    je 10f
    pop r12
    pop rbx
    jmp 1f
10: call .Ldc_find
    mov [rip+id_im_start], eax
    mov rsi, rbx
    call .Ldc_find
    mov rsi, r12
    pop r12
    pop rbx
    cmp rax, -1
    je 9f
    mov [rip+dnc_eh], rax
    call .Ldc_find
    mov [rip+id_im_end], eax
    cmp qword ptr [rip+dnc_tpl], DT_DEEP    # into the list of what ends an answer, by which dnc_next and the
    jb 1f                           # grammars go (dm_ends has the marks of the other forms)
    call mi_tokens
    mov eax, [rip+id_im_end]
    mov rcx, [rip+gn_nend]
    cmp rcx, DN_NEND
    jae 1f
    lea rdx, [rip+gn_end]
    mov [rdx+rcx*4], eax
    inc qword ptr [rip+gn_nend]
1:  cmp dword ptr [rip+id_im_start], -1
    je 9f
    mov eax, [rip+id_im_end]
    cmp eax, -1
    je 9f
    cmp qword ptr [rip+dnc_eos], 0
    je 11f
    push rax
    lea rsi, [rip+dm_keos]
    call dn_tokid
    pop rcx
    cmp rax, rcx
    jne .Ldt_bad
11:
    cmp qword ptr [rip+dnc_think], 0
    je 2f
    cmp dword ptr [rip+id_think], -1
    je 9f
    cmp dword ptr [rip+id_ethink], -1
    je 9f
    ret
2:  mov dword ptr [rip+id_think], -1
    cmp qword ptr [rip+dnc_marks], 0
    je 21f
    mov dword ptr [rip+id_think], DN_NONE   # (what dnc_next gives take_token to leave out)
21:
    mov dword ptr [rip+id_ethink], -1
3:  ret
.Ldc_find:
    call cstr_len
    jmp tok_find
# A vocabulary without a mark that the template needs.  Does not return.
dc_noend:
9:  lea rsi, [rip+dc_e_tok]
    jmp die

# The kinds of the tokens in the file: 1 is text, 6 a byte, any other a mark -> dnc_types, for
# dnc_tok.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dc_kinds:
    lea rsi, [rip+dc_ktypes]
    call find_kv
    test rax, rax
    jz 9f
    cmp dword ptr [rax+K_TYPE], 9   # an array of i32
    jne 9f
    mov rax, [rax+K_VAL]
    cmp dword ptr [rax], 5
    jne 9f
    mov rcx, [rip+tok_n]
    cmp [rax+4], rcx
    jne 9f
    add rax, 12
    mov [rip+dnc_types], rax
9:  ret

# The places for conversations: the first has the caches dn_init made.  Clobbers all
# caller-saved registers.
dc_places:
    push rbx
    push r12
    push r13
    mov rax, [rip+n_park]
    mov ecx, DC_KEEP
    test rax, rax
    cmovz rax, rcx
    inc rax
    cmp qword ptr [rip+dnc_cli], 0  # (the command has no next request)
    mov ecx, 1
    cmovne rax, rcx
    mov [rip+dnc_nsl], rax
    lea rbx, [rip+dnc_slots]
    mov [rip+dnc_cur], rbx
    xor r12d, r12d
1:  mov rdi, [rip+dn_v+V_NB*8]
    shl rdi, 4
    call alloc
    mov [rbx+DS_KV], rax
    mov rdi, [rip+dn_ctx]
    shl rdi, 2
    call alloc
    mov [rbx+DS_IDS], rax
    test r12, r12
    jnz 3f
    lea rsi, [rip+dn_lt]            # the first
    mov rdi, [rbx+DS_KV]
    mov rcx, [rip+dn_v+V_NB*8]
2:  mov rax, [rsi+L_CK*8]
    mov [rdi], rax
    mov rax, [rsi+L_CV*8]
    mov [rdi+8], rax
    add rsi, 1 << L_SHIFT
    add rdi, 16
    dec rcx
    jnz 2b
    jmp 5f
3:  xor r13d, r13d
4:  mov rdi, r13                    # (two for each block)
    shr rdi, 1
    call dl_room
    call alloc
    mov rcx, [rbx+DS_KV]
    mov [rcx+r13*8], rax
    inc r13
    mov rax, [rip+dn_v+V_NB*8]
    add rax, rax
    cmp r13, rax
    jb 4b
5:  add rbx, DS_SIZE
    inc r12
    cmp r12, [rip+dnc_nsl]
    jb 1b
    cmp qword ptr [rip+dnc_cli], 0
    jne 6f
    lea rsi, [rip+dc_s1]            # what they may take of the memory: an address space that is
    call dc_say                     # filled as conversations grow, and not given back
    mov rax, r12
    call dc_sayn
    lea rsi, [rip+dc_s2]
    call dc_say
    mov rax, [rip+dn_ctx]
    call dc_sayn
    lea rsi, [rip+dc_s3]
    call dc_say
    call dl_place
    shr rax, 20
    call dc_sayn
    lea rsi, [rip+dc_s4]
    call dc_say
6:  pop r13
    pop r12
    pop rbx
    ret

# The text rsi, or the number rax, to stderr.  Clobber all caller-saved registers.
dc_sayn:
    sub rsp, 24
    mov rdi, rsp
    call fmt_u64
    mov byte ptr [rdi], 0
    mov rsi, rsp
    call dc_say
    add rsp, 24
    ret
dc_say:
    call cstr_len
    mov eax, SYS_write
    mov edi, 2
    syscall
    ret

# ---- where the other files come in ----

# In serve (http.s), in the place of its call of fb_init.
# Clobbers all caller-saved registers.
dnc_fibers:
    cmp qword ptr [rip+dnc_on], 0
    je fb_init
    ret

# In handle (http.s), in the place of the load of j_models: -> rsi = what is left to say.
# Clobbers rax, rcx, rdx, rdi, r8, r9.
dnc_models:
    cmp qword ptr [rip+dnc_on], 0
    lea rsi, [rip+j_models]
    je 1f
    lea rsi, [rip+em_j1]
    call rb_cstr
    call em_name
    lea rsi, [rip+em_j2]
1:  ret

# In chat_init, in the place of its call of tok_find: a token this server's vocabulary lacks
# has the number 0xffffffff, and the start goes on -> rax.
# Clobbers rcx, rdi, r8, r9, r10, r11.
dnc_find:
    cmp qword ptr [rip+dnc_on], 0
    je tok_find
    call tok_find
    mov eax, eax
    ret

# In sse_begin and chat_complete, in the place of rb_cstr: rsi = one of the literals that
# begin with the name of the big model.  Clobbers all caller-saved registers.
dnc_model:
    cmp qword ptr [rip+dnc_on], 0
    je rb_cstr
    push rsi
    lea rsi, [rip+dc_jm]
    call rb_cstr
    call em_name
    pop rsi
    add rsi, DC_JSKIP
    jmp rb_cstr

# In sy_complete (zzsys.s), in the place of rb_cstr: rsi = the beginning of the answer to a
# decision, which has the name of the big model as its first value.  Clobbers all caller-saved
# registers.
.equ DC_SNAME, 10                   # {"model":" of sy_r1,
.equ DC_SSKIP, DC_SNAME+13          # and with qwen4-35b-a3b
dnc_named:
    cmp qword ptr [rip+dnc_on], 0
    je rb_cstr
    push rsi
    mov edx, DC_SNAME
    call rb_mem
    call em_name
    pop rsi
    add rsi, DC_SSKIP
    jmp rb_cstr

# From sy_keep (zzsys.s), behind the answer to a question, rcx = where its text begins: its
# place goes back to where the text began.  The next prompt with this question goes on
# there and reads its text alone; one that shares less leaves the place as it is and takes
# another (dc_match): a free one, that of the question asked longest ago, and only when all
# hold conversations that of one.  Clobbers rax.
dnc_keep:
    mov rax, [rip+dnc_cur]
    mov [rax+DS_N], rcx
    mov [rax+DS_P], rcx
    ret

# In chat_complete, in the place of its call of gen_begin.  Clobbers rax, rcx, rsi, rdi.
dnc_begin:
    cmp qword ptr [rip+dnc_on], 0
    je gen_begin
    mov qword ptr [rip+dnc_pend], -1
    mov rax, [rip+tok_n]            # (dnc_tok knows the marks one by one)
    mov [rip+jc_spec], rax
    ret

# In sy_valid (zzsys.s), for a request in the queue, in the place of js_valid: rsi = its
# document -> eax = 1 when it is one that dnc_prompt does not refuse: only then it may be sent
# the head of a stream before its turn.  Whether a prompt has no token (dc_ready) shows when it is
# written; of Mistral's templates, in a file without a token before a text, a question gives one, and
# without a question the answer here is 0, as it is with a plain one that writes nothing where an answer begins.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
dnc_valid:
    cmp qword ptr [rip+dnc_on], 0
    je js_valid
    push rsi
    call js_valid
    pop rsi
    cmp eax, 1
    jne 9f
    push rbx
    mov rbx, rsi
    call dc_refuse
    xor eax, eax
    test rcx, rcx
    jnz 8f
    cmp qword ptr [rip+dnc_tpl], DT_JINJA   # (what the template says shows when it is asked)
    je 8f
    cmp qword ptr [rip+dnc_bos], -1
    jne 7f
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    je pl_valid
    cmp qword ptr [rip+dnc_tpl], DT_MISTRAL
    jne 7f
    mov rsi, rbx
    call js_ws
    lea rdi, [rip+k_messages]
    call js_get
    mov rsi, rax
    call js_first
1:  test rax, rax
    jz 8f
    mov rbx, rax
    call dc_role
    cmp eax, 1                      # the user
    je 8f
    mov rsi, rbx
    call js_next
    jmp 1b
dc_valid:
7:  mov eax, 1
8:  pop rbx
9:  ret

# In jc_ok (gen.s), in the place of its call of jc_tok: may token edi come next in a JSON
# answer (sb_tok: with its schema)?  jc_spec is a bound on the ids, and in these vocabularies a mark may have any: it is
# asked about as if the bound were 0.  -> eax.  Clobbers all caller-saved registers.
dnc_tok:
    cmp qword ptr [rip+dnc_on], 0
    je sb_tok
    mov eax, edi
    mov rcx, [rip+dnc_types]
    test rcx, rcx
    jz 1f
    mov ecx, [rcx+rax*4]
    cmp ecx, 1
    je 1f
    cmp ecx, 6
    jne 3f
1:  lea rsi, [rip+gn_end]
    mov rcx, [rip+gn_nend]
2:  dec rcx
    js sb_tok
    cmp [rsi+rcx*4], eax
    jne 2b
3:  push qword ptr [rip+jc_spec]
    mov qword ptr [rip+jc_spec], 0
    call sb_tok
    pop qword ptr [rip+jc_spec]
    ret

# The same for its call of tg_tok, the grammar of calls: in a call no mark may come.  (jt_tok of
# zzcall.s asks dh_tok when the calls are not JSON; jt_take and jt_first ask tg_take and tg_first.)  -> eax = 1: it may.
# Clobbers all caller-saved registers.
dnc_tgt:
    cmp qword ptr [rip+sb_on], 0    # (the answer has a schema: zzzschema.s)
    jne dnc_tok
    cmp qword ptr [rip+dnc_on], 0
    je sg_tok
    mov eax, edi
    mov rcx, [rip+dnc_types]
    test rcx, rcx
    jz jt_tok
    mov ecx, [rcx+rax*4]
    cmp ecx, 1
    je 1f
    cmp ecx, 6
    jne 3f
1:  lea rsi, [rip+gn_end]           # (what ends an answer is a mark whatever its kind, as in dnc_tok)
    mov rcx, [rip+gn_nend]
2:  dec rcx
    js jt_tok
    cmp [rsi+rcx*4], eax
    jne 2b
3:  push qword ptr [rip+jc_spec]
    mov qword ptr [rip+jc_spec], 0  # (what ends an answer or a call is looked at before it)
    call jt_tok
    pop qword ptr [rip+jc_spec]
    ret

# In jc_take (gen.s), in the place of its jump to tg_take: token edi was chosen.
# Clobbers all caller-saved registers.
dnc_take:
    cmp qword ptr [rip+sb_on], 0
    jne sb_take
    cmp qword ptr [rip+dnc_on], 0
    je sg_take
    jmp jt_take

# In sample_logits (gen.s), in the place of its call of tg_first: the bytes that may come next inside
# a tool call.  The sampler asks for the first byte of a token before it asks jc_ok, but not of
# those from jc_spec on.  Here a mark may have any id: each gets the first byte 255, and that is always
# in the set, so jc_ok is asked about all of them.  Clobbers all caller-saved registers.
dnc_first:
    cmp qword ptr [rip+dnc_on], 0
    je 4f
    push qword ptr [rip+tok_fb]     # 0: the first time, tg_first makes the table
    cmp qword ptr [rip+sb_on], 0
    jne 5f
    call jt_first
    jmp 6f
5:  call sb_first
6:
    or byte ptr [rip+tg_fs+31], 0x80
    pop rax
    test rax, rax
    jnz 9f
    mov rsi, [rip+dnc_types]
    test rsi, rsi
    jz 9f
    mov rdi, [rip+tok_fb]
    mov rcx, [rip+n_vocab]
1:  mov eax, [rsi+rcx*4-4]
    cmp eax, 1
    je 2f
    cmp eax, 6
    je 2f
    mov byte ptr [rdi+rcx-1], 0xff
2:  dec rcx
    jnz 1b
    lea rsi, [rip+gn_end]
    mov rcx, [rip+gn_nend]
3:  dec rcx
    js 9f
    mov eax, [rsi+rcx*4]
    mov byte ptr [rdi+rax], 0xff
    jmp 3b
4:  cmp qword ptr [rip+sb_on], 0
    je sg_first
    jmp sb_first
9:  ret

# In chat_complete, in the place of its call of gen_next: -> rax = the next token of the
# answer, id_im_end for each that ends one, -1 when the context is full.  The token before
# it is read first: the last one of an answer never is.  Clobbers all caller-saved registers.
dnc_next:
    cmp qword ptr [rip+dnc_on], 0
    je gen_next
    push rbx
    mov eax, [rip+id_im_end]
    cmp qword ptr [rip+dh_one], 0   # one call was allowed, and it is there
    je 5f
    cmp qword ptr [rip+n_tc], 0
    jne 8f
5:  call l3_step
    mov eax, [rip+id_im_end]
    cmp qword ptr [rip+stop_hit], 0
    jne 8f
    mov rbx, [rip+dnc_pend]
    cmp rbx, -1
    je 1f                           # the first: the logits of the prompt
    mov rax, [rip+dn_past]
    cmp rax, [rip+dn_ctx]
    mov rax, -1
    jae 8f
    lea rdi, [rip+dnc_pend]
    mov esi, 1
    call dc_read
1:  call lp_sample                  # sample, noted for logprobs (zzlogp.s)
    cmp qword ptr [rip+hy_on], 0
    je 15f
    mov rbx, rax
    call hy_take                    # (a mark between the parts of an answer is read, and nobody gets it)
    cmp eax, DN_NONE
    jne 15f
    mov [rip+dnc_pend], rbx
    jmp 9f
15: lea rsi, [rip+gn_end]
    mov rcx, [rip+gn_nend]
2:  dec rcx
    js 3f
    cmp [rsi+rcx*4], eax
    jne 2b
    mov eax, [rip+id_im_end]
8:  push rax                        # the end: what is held was no mark
    call dnc_rest
    pop rax
    cmp qword ptr [rip+stop_hit], 0
    je 9f
    mov eax, [rip+id_im_end]        # (but a stop string, which ends an answer in a full context, too)
    jmp 9f
3:  mov [rip+dnc_pend], rax
    call l3_open
    cmp qword ptr [rip+dnc_marks], 0
    je 4f
    cmp qword ptr [rip+dnc_part], SP_PLAIN
    je 9f
    call dnc_split
    mov eax, DN_NONE
    jmp 9f
4:  cmp rbx, -1
    jne 9f
    cmp dword ptr [rip+in_think], 1 # asked to reason, the model opens the reasoning itself;
    jne 9f                          # an answer that begins otherwise has none
    cmp qword ptr [rip+dnc_tpl], DT_JINJA
    jne 45f
    cmp qword ptr [rip+pl_open], 0  # (a template that is run opens it in one prompt and not in another: jv_open)
    jne 9f
    jmp 46f
45: cmp qword ptr [rip+dnc_opened], 0
    jne 9f                          # (unless the prompt has opened it)
    cmp qword ptr [rip+dnc_plain], 2
    je 9f
    cmp qword ptr [rip+dnc_tpl], DT_BARE
    je 9f
46: cmp eax, [rip+id_think]
    je 9f
    mov dword ptr [rip+in_think], 0
    lea rcx, [rip+lit28]
    mov [rip+fl_lit], rcx
9:  pop rbx
    ret

# The model reads the rsi tokens at rdi, which go to the current place, and the logits
# behind the last of them are the current ones.  Clobbers all caller-saved registers.
dc_read:
    call dc_feed
    call dn_last
    mov rax, [rip+dn_lg]
    mov [rip+cur_logits], rax
    ret
# The same without the logits.
dc_feed:
    push rdi
    push rsi
    mov rcx, rsi
    mov rsi, rdi
    mov rax, [rip+dnc_cur]
    mov rdi, [rax+DS_IDS]
    mov rdx, [rip+dn_past]
    lea rdi, [rdi+rdx*4]
    rep movsd
    pop rsi
    pop rdi
    call dn_batch
    mov rax, [rip+dnc_cur]
    mov rcx, [rip+dn_past]
    mov [rax+DS_N], rcx
    ret

# ---- a prompt ----

# From sy_render (zzsys.s), with the return address of its call on the stack: from the
# request in `body`, whose settings are read, to the logits behind its prompt.
dnc_prompt:
    add rsp, 8                      # chat_complete's frame: five registers
    xor eax, eax
    mov [rip+pb_over], rax
    mov [rip+n_resumed], rax
    mov [rip+dnc_part], rax
    mov [rip+dnc_nheld], rax
    mov [rip+l3_on], rax
    mov [rip+l3_held], rax
    mov [rip+jv_unasked], rax
    call sy_is
    jnz .Ldc_decide
    call dh_begin
    cmp qword ptr [rip+dnc_marks], 0
    je 12f
    call dc_gasked
    mov eax, SP_PLAIN
    xor ecx, ecx                    # SP_BEGIN
    cmp dword ptr [rip+in_think], 0
    cmovne eax, ecx
    mov [rip+dnc_part], rax
    xor eax, eax
    jmp 1f
12: cmp qword ptr [rip+jv_thinks], 0
    je 14f
    call dc_gasked                  # (a template of zzzjserve.s that knows the name "thinking")
14: xor eax, eax
    cmp [rip+dnc_closed], rax
    jne 10f
    cmp [rip+dnc_think], rax
    jne 1f
10:
    mov [rip+th_eff], eax           # no reasoning, whatever was asked
    mov [rip+in_think], eax
    lea rax, [rip+lit28]
    mov [rip+fl_lit], rax
1:  cmp [rip+dnc_plain], rax        # such a model may reason without being asked: what it puts
    je 11f                          # between the marks is reasoning
    cmp [rip+jc_on], rax
    jne 11f
    cmp [rip+tc_force], rax         # (a call that must be made comes at once)
    je 13f
    cmp dword ptr [rip+id_tc], -1
    jne 11f
13: cmp [rip+th_eff], eax
    jne 11f
    inc eax
    mov [rip+th_eff], eax
    mov [rip+in_think], eax
    mov [rip+jv_unasked], rax
    lea rax, [rip+th_key]
    mov [rip+fl_lit], rax
11: mov rsi, [rip+body]
    call dc_refuse
    test rcx, rcx
    jnz .Ldc_no
    mov r15, [rip+pbuf]
    mov rax, [rip+dnc_bos]
    cmp rax, -1
    je 2f
    call pb_special
2:  mov rsi, [rip+body]
    lea rdi, [rip+k_messages]
    call js_get
    mov rsi, rax
    call js_first
    mov rbx, rax                    # rbx = the message in work
    cmp qword ptr [rip+dnc_tpl], DT_LLAMA3
    je .Ldc_llama
    cmp qword ptr [rip+dnc_tpl], DT_GRANITE
    je .Ldc_granite
    cmp qword ptr [rip+dnc_tpl], DT_SMOL
    je .Ldc_smol
    cmp qword ptr [rip+dnc_tpl], DT_BARE
    je .Ldc_bare
    cmp qword ptr [rip+dnc_tpl], DT_DEEP
    je .Ldc_deep
    cmp qword ptr [rip+dnc_tpl], DT_MISTRAL
    je mi_prompt
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    je pl_prompt
    ja jv_prompt

    xor eax, eax                    # ---- ChatML, and Qwen3's
    mov [rip+dh_first], rax
    call dq_first
    cmp qword ptr [rip+dnc_opened], 0
    je 29f
    mov [rip+dh_first], rbx
    mov rax, [rip+dh_tools]
    or rax, [rip+dnc_merges]
    or rax, [rip+dnc_says]
    jz 30f
    call dc_sys35
    test rbx, rbx
    jz .Ldc_turn
    jmp 3f
29: cmp qword ptr [rip+dh_tools], 0
    je 30f
    call dh_system
    test rbx, rbx
    jz .Ldc_turn
    jmp 3f
30: call dc_role
    test eax, eax
    jz 3f
    cmp qword ptr [rip+dnc_sys], 0
    je 3f
    xor eax, eax                    # no system turn: the one of the template
    call dc_open
    call pb_guard
    mov rsi, [rip+dnc_sys]
    mov rcx, [rip+dnc_sysn]
    mov rdi, r15
    rep movsb
    mov r15, rdi
    call dc_close
3:  mov rsi, rbx                    # r14 = the last question, or the last message without one:
    mov r14, rbx                    # reasoning is given back behind it only
    xor r12d, r12d
31: call dc_rolev
    cmp eax, 1
    jne 32f
    call dc_answer                  # (what a tool gave is no question)
    je 32f
    mov r12, rsi
32: mov r14, rsi
    call js_next
    mov rsi, rax
    test rax, rax
    jnz 31b
    test r12, r12
    cmovnz r14, r12
4:  call dc_role
    cmp eax, 3
    jne 41f
    call dh_results
    jmp 53f
41: test eax, eax
    jnz 43f
    cmp qword ptr [rip+dnc_merges], 0
    jne 52f                         # (a later system text is left out)
43: mov r13d, eax                   # r13 = the role
    call dc_open
    mov r12, r15                    # r12 = the text
    call dc_content
    call dc_trim35
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    cmp r13d, 2
    jne 5f
    xor eax, eax
    cmp r15, r12
    setne al
    mov [rip+dh_some], rax
    cmp qword ptr [rip+dnc_think], 0
    je 42f
    call dc_hist
42: call dh_calls
5:  call dc_close
52: mov rsi, rbx
    call js_next
    mov rbx, rax
53: test rbx, rbx
    jnz 4b
.Ldc_turn:
    mov eax, 2                      # the answer begins
    call dc_open
.Ldc_begun:
    cmp qword ptr [rip+dnc_think], 0
    je .Ldc_ready
    cmp qword ptr [rip+dnc_plain], 1
    je .Ldc_ready
    cmp dword ptr [rip+th_eff], 0
    je 6f
    mov rax, [rip+dnc_plain]
    or rax, [rip+dnc_opened]
    jz .Ldc_ready
    mov eax, [rip+id_think]         # opened for the model
    call pb_special
    lea rsi, [rip+dc_nl]
    call pb_cstr
    jmp .Ldc_ready
6:  mov eax, [rip+id_think]         # no reasoning: it is opened and closed
    call pb_special
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    mov eax, [rip+id_ethink]
    call pb_special
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    jmp .Ldc_ready

.Ldc_llama:                         # ---- Llama 3's
    cmp qword ptr [rip+dnc_date], 0
    je 7f
    lea rsi, [rip+dc_role0]         # the system turn is always there, with the dates
    call dc_head
    lea rsi, [rip+dc_date1]
    cmp qword ptr [rip+dh_tools], 0
    je 5f
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    call l3_env
    lea rsi, [rip+dc_date1+2]       # (its line feeds are there)
5:  call pb_cstr
    call dc_today
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    call dc_role
    jnz 6f
    mov r12, r15
    call dc_content
    mov rdi, r12
    call dc_trim
    mov rsi, rbx
    call js_next
    mov rbx, rax
6:  mov eax, [rip+id_im_end]
    call pb_special
    call l3_tools
7:  test rbx, rbx
    jz 8f
    call l3_turn                    # a call, or what a tool gave
    je 71f
    call dc_role
    call dc_rname
    call dc_head
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    mov r12, r15
    call dc_content
    mov rdi, r12
    call dc_trim
    mov eax, [rip+id_im_end]
    call pb_special
71: cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    mov rsi, rbx
    call js_next
    mov rbx, rax
    jmp 7b
8:
.Ldc_turn3:
    lea rsi, [rip+dc_role2]
    call dc_head
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    jmp .Ldc_ready

.Ldc_granite:                       # ---- Granite's
    cmp qword ptr [rip+dh_tools], 0
    je 2f
    call dh_system
    jmp 4f
2:  call dc_role
    jnz 3f
    cmp qword ptr [rip+dnc_empty], 0
    je 1f
    mov r12, r15
    call dc_content
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    cmp r15, r12
    mov r15, r12
    jne 1f
    mov rsi, rbx                    # an empty one: as if it were not there
    call js_next
    mov rbx, rax
3:  call dc_gsys                    # no system turn: the one of the template
4:  test rbx, rbx
    jz .Ldc_turng
1:  call dc_role
    cmp eax, 3
    jne 5f
    call dh_results
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    jmp 4b
5:  mov r13d, eax
    call dc_rname
    call dc_head
    mov r12, r15
    call dc_content
    cmp r13d, 2
    jne 6f
    xor eax, eax
    cmp r15, r12
    setne al
    mov [rip+dh_some], rax
    call dh_calls
6:  call dc_gend
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 1b
.Ldc_turng:
    lea rsi, [rip+dc_role2]
    call dc_head
    jmp .Ldc_ready

.Ldc_smol:                          # ---- SmolLM3's
    mov r12, r15                    # the system text, or nothing
    call dc_role
    jnz 1f
    call dc_content
1:  call dc_smhead
2:  cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    call dc_role
    mov r13d, eax
    jz 4f                           # (a system text behind the first message is left out)
    call dc_open
    mov r12, r15
    cmp r13d, 2
    jne 3f
    call dc_smnone
    mov r12, r15
    call dc_content
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    mov rsi, r12                    # an answer begins without its line feeds
31: cmp rsi, r15
    jae 32f
    cmp byte ptr [rsi], 10
    jne 32f
    inc rsi
    jmp 31b
32: mov rcx, r15
    sub rcx, rsi
    mov rdi, r12
    rep movsb
    mov r15, rdi
    call dc_close
    jmp 4f
3:  call dc_content
    call dc_close
4:  mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 2b
.Ldc_turns:
    mov eax, 2
    call dc_open
    call dc_smnone
    jmp .Ldc_ready

.Ldc_bare:                          # ---- Granite 4.2's
    cmp qword ptr [rip+dh_tools], 0
    je 11f
    call dh_system
    jmp 12f
11: xor eax, eax                    # the system turn, with nothing in it when there is no text
    call dc_open
    call dc_role
    jnz 1f
    call dc_content
    mov rsi, rbx
    call js_next
    mov rbx, rax
1:  call dc_close
12: mov [rip+dh_first], rbx
    xor r14d, r14d                  # r14 = the last question, or 0
    mov rsi, rbx
2:  test rsi, rsi
    jz 3f
    call dc_rolev
    cmp eax, 1
    cmove r14, rsi
    call js_next
    mov rsi, rax
    jmp 2b
3:  test rbx, rbx
    jz .Ldc_turnb
    call dc_role
    cmp eax, 3
    jne 31f
    call dh_results
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    jmp 3b
31: mov r13d, eax
    call dc_open
    cmp r13d, 2
    jne 4f
    call dc_calls
    jz 32f
    call dh_past
    jmp 5f
32: call dc_past
    jmp 5f
4:  call dc_content
    cmp rbx, r14
    jne 5f
    cmp dword ptr [rip+th_eff], 1   # low
    jne 5f
    lea rsi, [rip+dc_t_low]
    call pb_cstr
5:  cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    call dc_close
    mov rsi, rbx
    call js_next
    mov rbx, rax
    jmp 3b
.Ldc_turnb:
    mov eax, 2
    call dc_open
    mov eax, [rip+id_think]
    call pb_special
    mov eax, [rip+id_ethink]
    cmp dword ptr [rip+th_eff], 0
    je 6f
    lea rsi, [rip+dc_nl]            # opened for the model
    call pb_cstr
    jmp .Ldc_ready
6:  call pb_special
    jmp .Ldc_ready

.Ldc_deep:                          # ---- DeepSeek-R1's: no text is trimmed, no turn has a line feed
    mov r12, rbx
    xor r13d, r13d                  # the system text, wherever it stands: the last one, or all of
1:  call dc_role                    # them with an empty line between two
    jnz 3f
    cmp qword ptr [rip+dnc_date], 0
    je 2f
    test r13, r13
    jz 11f
    lea rsi, [rip+dc_nl2]
    call pb_cstr
11: call dc_content
2:  mov r13, rbx
3:  mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 1b
    cmp qword ptr [rip+dnc_date], 0
    jne 4f
    test r13, r13
    jz 4f
    mov rbx, r13
    call dc_content
4:  mov rbx, r12
    xor r14d, r14d                  # 1: the mark of the answer that is asked for is there
5:  cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    call dc_role
    jnz 6f
    cmp qword ptr [rip+dnc_date], 2
    jne 8f
    xor r14d, r14d
    jmp 8f
6:  cmp eax, 2
    je 7f
    mov eax, [rip+id_im_start]
    call pb_special
    call dc_content
    cmp qword ptr [rip+dnc_date], 0
    je 8f
    mov eax, [rip+dnc_eh]
    call pb_special
    mov r14d, 1
    jmp 8f
7:  xor r14d, r14d
    cmp qword ptr [rip+dnc_date], 0
    jne 71f
    mov eax, [rip+dnc_eh]
    call pb_special
71: mov r12, r15                    # of an answer what lies behind its last </think>
    call dc_content
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    mov r13, r12
72: mov rsi, r13
    mov rdx, r15
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    test rax, rax
    jz 73f
    lea r13, [rax+8]
    jmp 72b
73: mov rsi, r13
    mov rcx, r15
    sub rcx, r13
    mov rdi, r12
    rep movsb
    mov r15, rdi
    mov eax, [rip+id_im_end]
    call pb_special
8:  mov rsi, rbx
    call js_next
    mov rbx, rax
    test rax, rax
    jnz 5b
    test r14d, r14d
    jnz .Ldc_begun
.Ldc_turnd:
    mov eax, [rip+dnc_eh]
    call pb_special
    jmp .Ldc_begun

# A decision: the prompt the template gives for a system turn (what is asked, and the
# options) and a user turn (the text), without reasoning, up to where the answer begins.
.Ldc_decide:
    mov qword ptr [rip+tc_force], 0 # (keys of a chat request mean nothing here: dh_force)
    mov dword ptr [rip+id_tc], -1
    mov dword ptr [rip+id_etc], -1
    mov dword ptr [rip+th_eff], 0
    mov dword ptr [rip+in_think], 0
    mov r15, [rip+pbuf]
    mov rax, [rip+dnc_bos]
    cmp rax, -1
    je 1f
    call pb_special
1:  cmp qword ptr [rip+dnc_tpl], DT_LLAMA3
    je 2f
    cmp qword ptr [rip+dnc_tpl], DT_GRANITE
    je 4f
    cmp qword ptr [rip+dnc_tpl], DT_SMOL
    je 5f
    cmp qword ptr [rip+dnc_tpl], DT_BARE
    je 6f
    cmp qword ptr [rip+dnc_tpl], DT_DEEP
    je 7f
    cmp qword ptr [rip+dnc_tpl], DT_MISTRAL
    je mi_decide
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    je pl_decide
    ja jv_decide
    xor eax, eax
    call dc_open
    mov r12, r15
    call sy_ask
    call dc_trim35
    call dc_close
    mov eax, 1
    call dc_open
    mov r12, r15
    call sy_about
    call dc_trim35
    call dc_close
    jmp .Ldc_turn
2:  lea rsi, [rip+dc_role0]
    call dc_head
    cmp qword ptr [rip+dnc_date], 0
    je 3f
    lea rsi, [rip+dc_date1]
    call pb_cstr
    call dc_today
3:  lea rsi, [rip+dc_nl2]
    call pb_cstr
    mov r12, r15                    # (this template trims both texts)
    call sy_ask
    mov rdi, r12
    call dc_trim
    mov eax, [rip+id_im_end]
    call pb_special
    lea rsi, [rip+dc_role1]
    call dc_head
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    mov r12, r15
    call sy_about
    mov rdi, r12
    call dc_trim
    mov eax, [rip+id_im_end]
    call pb_special
    jmp .Ldc_turn3
4:  lea rsi, [rip+dc_role0]
    call dc_head
    call sy_ask
    call dc_gend
    lea rsi, [rip+dc_role1]
    call dc_head
    call sy_about
    call dc_gend
    jmp .Ldc_turng
5:  mov r12, r15
    call sy_ask
    call dc_smhead
    mov eax, 1
    call dc_open
    call sy_about
    call dc_close
    jmp .Ldc_turns
6:  xor eax, eax
    call dc_open
    call sy_ask
    call dc_close
    mov eax, 1
    call dc_open
    call sy_about
    call dc_close
    jmp .Ldc_turnb
7:  call sy_ask
    mov eax, [rip+id_im_start]
    call pb_special
    call sy_about
    jmp .Ldc_turnd

dc_ready:
.Ldc_ready:                         # ---- its tokens
    cmp qword ptr [rip+pb_over], 0
    jne .Ldc_long
    call pl_once
    call prompt_tokens
    call dh_force
    cmp rax, [rip+dn_ctx]
    jae .Ldc_long
    lea rcx, [rip+dc_m_empty]
    test rax, rax                   # (Nemo's form writes nothing for a system text alone, and the
    jz .Ldc_no                      # file may name no token to stand before a text)
    call pl_ready
    call dc_match
    mov rbx, rax                    # rbx = the tokens that need not be read again
    call rq_save                    # -L (n_shared is set)
    call rq_cached
    mov edx, 2
    cmp qword ptr [rip+dnc_tpl], DT_DEEP    # (and Mistral's)
    jb 0f
    dec edx
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN   # (there pl_ready has found it)
    jb 0f
    dec edx
0:  call sy_begun                   # (a decision: where its text begins)
    mov r14, -1                     # r14 = with linear attention the place its states are put
    cmp qword ptr [rip+dl_n], 0     # aside at, where a batch has to end
    je 1f
    mov r14, rcx
    cmp r14, -1
    jne 1f
    mov r14, [rip+dnc_cur]
    mov r14, [r14+DS_P]
1:  mov r12, [rip+batch_n]          # r12 = tokens at a time: fewer when that takes long, for
2:  cmp qword ptr [rip+dnc_cli], 0  # (the command has no client)
    jne 20f
    call ka_check                   # between two batches the server looks whether the client
    test rax, rax                   # has left, tells a stream of the request and answers /health
    jnz .Ldc_gone
20: cmp rbx, r14
    jne 22f
    call dl_keep
22: call now_ms
    mov r13, rax
    mov rsi, [rip+n_ids]
    sub rsi, rbx
    cmp rsi, r12
    cmova rsi, r12
    mov rax, r14
    sub rax, rbx
    jbe 23f
    cmp rsi, rax
    cmova rsi, rax
23:
    mov rdi, [rip+ids]
    lea rdi, [rdi+rbx*4]
    add rbx, rsi
    call dc_feed
    call now_ms
    sub rax, r13
    cmp rax, DC_SLOW
    jb 21f
    cmp r12, DC_LEAST
    jbe 3f
    shr r12, 1
    jmp 3f
21: cmp rax, DC_FAST
    jae 3f
    add r12, r12
    cmp r12, [rip+batch_n]
    cmova r12, [rip+batch_n]
3:  cmp rbx, [rip+n_ids]
    jb 2b
    call dn_last
    mov rax, [rip+dn_lg]
    mov [rip+cur_logits], rax
    mov [rip+pe_logits], rax        # (sy_answer reads them there)
    jmp chat_answer

.Ldc_gone:                          # as chat_complete has it
    call now_ms
    mov [rip+t_prompt], rax
    call log_request
    jmp .Ldc_out
dc_long:
.Ldc_long:
    lea rcx, [rip+dc_m_long]
    jmp 1f
dc_no:
.Ldc_no:                            # rcx = what is wrong: status 400
    mov [rip+dnc_why], rcx
1:
    cmp qword ptr [rip+dnc_cli], 0  # (sy_complete says so itself)
    jne .Ldc_out
    push rcx
    call rb_reset
    lea rsi, [rip+em_je1]
    call rb_cstr
    pop rsi
    call rb_cstr
    lea rsi, [rip+em_je2]
    call rb_cstr
    lea rdi, [rip+st_400]
    call http_reply
.Ldc_out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

# Is the request with the document rsi one this server refuses, whatever the length of its
# prompt?  -> rcx = what is wrong, or 0.  Clobbers rax, rdx, rsi, rdi, r8, r9.
dc_refuse:
    push rbx
    push r12
    push r13
    xor r13d, r13d                  # 1: the first message must be a system text
    call js_ws
    mov r12, rsi
    lea rdi, [rip+k_tool_choice]    # (in a request at work "none" has made the tools unreadable,
    call js_get                     # in one that waits it has not)
    test rax, rax
    jz 1f
    mov rsi, rax
    lea rdi, [rip+dc_t_none]
    call js_is_str
    je 2f
1:  mov rsi, r12
    lea rdi, [rip+k_tools]
    call js_get
    mov rsi, rax
    call js_first
    test rax, rax
    jz 2f
    cmp qword ptr [rip+dh_form], 0
    je 6f
    cmp qword ptr [rip+dh_form], 6
    jne 11f
    mov rsi, r12
    call l3_first
    lea rcx, [rip+dc_m_first]
    test rax, rax
    jz 9f
11:
    mov r13, [rip+dh_own]
2:  mov rsi, r12
    lea rdi, [rip+k_messages]
    call js_get
    mov rsi, rax
    call js_first
    lea rcx, [rip+dc_m_none]
    test rax, rax
    jz 9f
3:  mov rbx, rax
    call dc_role
    lea rcx, [rip+dc_m_role]
    js 9f
    jz 31f
    lea rcx, [rip+dc_m_own]
    test r13d, r13d
    jnz 9f
31: xor r13d, r13d
    cmp qword ptr [rip+dh_form], 0
    jne 32f
    call dc_calls
    jnz 6f
32: mov rsi, rbx
    call js_next
    test rax, rax
    jnz 3b
    xor ecx, ecx
    jmp 9f
6:  lea rcx, [rip+dc_m_tools]
9:  pop r13
    pop r12
    pop rbx
    ret

# The role of the message rbx (dc_rolev: rsi) -> eax: 0 system, 1 user, 2 assistant, 3 tool (with a
# template that has the form of zztool.s), or -1, and the flags of eax.  "developer" is the newer name of "system".  Clobbers
# rcx, rdx, rdi, r8, r9, and dc_role rsi.
dc_role:
    mov rsi, rbx
dc_rolev:
    push rsi
    lea rdi, [rip+k_role]
    call js_get
    test rax, rax
    jz 8f
    mov rsi, rax
    lea rdi, [rip+dc_role0]
    call js_is_str
    je 3f
    lea rdi, [rip+dc_role3]
    call js_is_str
    je 3f
    lea rdi, [rip+dc_role1]
    call js_is_str
    je 4f
    lea rdi, [rip+dc_role2]
    call js_is_str
    je 5f
    cmp qword ptr [rip+dh_form], 0
    je 8f
    lea rdi, [rip+dc_role4]
    call js_is_str
    jne 8f
    mov eax, 3
    jmp 6f
8:  mov eax, -1
    jmp 6f
3:  xor eax, eax
    jmp 6f
4:  mov eax, 1
    jmp 6f
5:  mov eax, 2
6:  pop rsi
    test eax, eax
    ret

# eax = a role -> rsi = its name.
dc_rname:
    lea rsi, [rip+dc_role0]
    test eax, eax
    jz 1f
    lea rsi, [rip+dc_role1]
    cmp eax, 1
    je 1f
    lea rsi, [rip+dc_role2]
1:  ret

# Has the message rbx tool calls?  -> ZF set when not, else rax = the first.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
dc_calls:
    mov rsi, rbx
    lea rdi, [rip+k_tool_calls]
    call js_get
    mov rsi, rax
    call js_first
    test rax, rax
    ret

# Append the content of the message rbx: a text, or the texts of an array.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r15.
dc_content:
    mov rsi, rbx
    lea rdi, [rip+k_content]
    call js_get
    mov rsi, rax
    cmp qword ptr [rip+dnc_empty], 0
    je pb_content
    test rsi, rsi                   # Granite 4: with a line feed before every part that is a text,
    jz pb_content                   # but where nothing stands before it (else as pb_content)
    cmp byte ptr [rsi], '['
    jne pb_content
    push rbx
    push r12
    mov r12, r15
    call js_first
1:  mov rbx, rax
    test rax, rax
    jz 5f
    mov rsi, rax
    cmp byte ptr [rsi], '"'
    je 3f
    lea rdi, [rip+k_type]
    call js_get
    test rax, rax
    jz 2f
    mov rsi, rax
    lea rdi, [rip+k_text]
    call js_is_str
    jne 4f
2:  mov rsi, rbx
    lea rdi, [rip+k_text]
    call js_get
    mov rsi, rax
    test rsi, rsi
    jz 4f
    cmp byte ptr [rsi], '"'
    jne 4f
3:  cmp r15, r12
    je 31f
    push rsi
    lea rsi, [rip+dc_nl]
    call pb_cstr
    pop rsi
31: call pb_str
4:  mov rsi, rbx
    call js_next
    jmp 1b
5:  pop r12
    pop rbx
    ret

# The text from rdi to r15 without the white space around it, unless the prompt is too long
# already (then r15 may lie before rdi).  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dc_trim:
    cmp qword ptr [rip+pb_over], 0
    jne 9f
    mov rsi, rdi
    mov rcx, r15
    call dc_bare
    sub rcx, rsi
    cmp rsi, rdi
    je 1f
    rep movsb
    mov r15, rdi
9:  ret
1:  lea r15, [rsi+rcx]
    ret

# The same for the text from r12 on, with the template that trims every text.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r15.
dc_trim35:
    cmp qword ptr [rip+dnc_opened], 0
    je 1f
    mov rdi, r12
    jmp dc_trim
1:  ret

# The text from rsi to rcx without the white space around it, that of Python's strip: -> rsi,
# rcx.  Clobbers rax, rdx, r8, r9.
dc_bare:
1:  call dc_white
    test eax, eax
    jz 2f
    add rsi, rax
    jmp 1b
2:  mov r9, rsi                     # r9 = the start
3:  mov edx, 1                      # a white character of 1, 2 or 3 bytes before the end?
4:  mov rsi, rcx
    sub rsi, rdx
    cmp rsi, r9
    jb 5f
    push rdx
    call dc_white
    pop rdx
    cmp eax, edx
    jne 41f
    mov rcx, rsi
    jmp 3b
41: inc edx
    cmp edx, 4
    jb 4b
5:  mov rsi, r9
    ret

# The white space at rsi, below rcx -> rax = its bytes, 0 = none.  Clobbers rdx, r8.
dc_white:
    xor eax, eax
    cmp rsi, rcx
    jae 9f
    movzx edx, byte ptr [rsi]
    cmp edx, ' '
    je 1f
    lea r8d, [rdx-9]                # 9 .. 13 and 28 .. 31
    cmp r8d, 4
    jbe 1f
    lea r8d, [rdx-28]
    cmp r8d, 3
    jbe 1f
    lea r8, [rsi+2]
    cmp r8, rcx
    ja 9f
    movzx edx, word ptr [rsi]
    cmp edx, 0x85c2                 # U+0085, U+00A0
    je 2f
    cmp edx, 0xa0c2
    je 2f
    inc r8
    cmp r8, rcx
    ja 9f
    movzx r8d, byte ptr [rsi+2]
    cmp edx, 0x80e2                 # U+2000 .. 200A, 2028, 2029, 202F
    jne 4f
    cmp r8d, 0x8a
    jbe 3f
    cmp r8d, 0xa8
    je 3f
    cmp r8d, 0xa9
    je 3f
    cmp r8d, 0xaf
    je 3f
    ret
4:  cmp edx, 0x81e2                 # U+205F
    jne 5f
    cmp r8d, 0x9f
    je 3f
    ret
5:  cmp edx, 0x9ae1                 # U+1680, U+3000
    je 6f
    cmp edx, 0x80e3
    jne 9f
6:  cmp r8d, 0x80
    jne 9f
3:  inc eax
2:  inc eax
1:  inc eax
9:  ret

# Is the user's message rsi what a tool gave, as Qwen3's template looks at it: a text between
# <tool_response> and </tool_response>, or one that holds both?  -> ZF set = yes.  Keeps rsi, which dc_rolev left;
# clobbers the other caller-saved registers and r13.
dc_answer:
    cmp qword ptr [rip+dnc_think], 1
    jne 9f                          # (nobody asks: ZF clear)
    push rbx
    push rsi
    mov rbx, rsi
    mov r13, r15                    # the text goes behind the prompt for a moment
    call dc_content
    push r12
    mov r12, r13
    call dc_trim35
    pop r12
    mov rcx, r15
    mov r15, r13
    cmp qword ptr [rip+pb_over], 0  # (too long: the text went to the beginning again, before r13)
    jne 8f
    cmp qword ptr [rip+dnc_holds], 0
    jne 7f
    sub rcx, r13
    cmp rcx, 16
    jb 8f
    lea rsi, [r13+rcx-16]
    lea rdi, [rip+dc_t_etr]
    mov ecx, 16
    repe cmpsb
    jne 8f
    mov rsi, r13
    lea rdi, [rip+dc_t_tr]
    mov ecx, 15
    repe cmpsb
8:  pop rsi
    pop rbx
9:  ret
7:  mov rdx, rcx
    mov rsi, r13
    lea rdi, [rip+dc_t_tr]
    call mem_find
    test rax, rax
    jz 6f
    mov rsi, r13
    lea rdi, [rip+dc_t_etr]
    call mem_find
6:  cmp rax, 1                      # ZF from "found": 0 -> -1
    sbb eax, eax
    test eax, eax
    jmp 8b

# A turn of ChatML begins (eax = the role), and ends.  Clobber rax, rcx, rsi.
dc_open:
    push rax
    mov eax, [rip+id_im_start]
    call pb_special
    pop rax
    call dc_rname
    call pb_cstr
    lea rsi, [rip+dc_nl]
    jmp pb_cstr
# The end of a turn, behind the prompt at r15, which grows.  Clobbers rax, rcx, rsi.
dc_close:
    mov eax, [rip+id_im_end]
    call pb_special
    lea rsi, [rip+dc_nl]
    jmp pb_cstr

# The system turn of a template of Qwen3.5's kind with tools, or with DTB_MERGES or DTB_SAYS, rbx = the first
# message: the effort, the tools, the system text, with an empty line between two of them, and no turn
# when there is none of the three -> rbx = the message behind it, or 0.  Clobbers all caller-saved registers.
dc_sys35:
    push r12
    push r13
    push r14
    mov r13, r15                    # r13 = where the turn begins, r14 = its text
    xor eax, eax
    call dc_open
    mov r14, r15
    cmp qword ptr [rip+dnc_says], 0
    je 1f
    mov eax, [rip+th_eff]
    test eax, eax
    jz 1f
    lea rsi, [rip+dc_t_brief]
    cmp eax, 2
    jb 11f
    ja 10f
    call dc_medium                  # (which counts as high for the big model, and has no text here)
    je 1f
10: lea rsi, [rip+dc_t_xhigh]
11: call pb_cstr
1:  cmp qword ptr [rip+dh_tools], 0
    je 2f
    call .Ldc_apart
    call dh_list
2:  call dc_role
    jnz 6f
    call .Ldc_apart
    mov r12, r15
    call dc_content
    call dc_trim35
    mov rsi, rbx
    call js_next
    mov rbx, rax
    cmp qword ptr [rip+dnc_merges], 0
    je 5f
3:  test rbx, rbx                   # a second one behind a line feed; or as many as there are, and an
    jz 5f                           # empty one has no line
    call dc_role
    jnz 5f
    push r12
    push r15
    cmp qword ptr [rip+dnc_says], 0
    je 31f
    cmp r15, r12
    je 32f
31: lea rsi, [rip+dc_nl]
    call pb_cstr
32: mov r12, r15
    call dc_content
    call dc_trim35
    pop rax
    cmp qword ptr [rip+dnc_says], 0
    je 33f
    cmp r15, r12
    cmove r15, rax
33: pop r12
    mov rsi, rbx
    call js_next
    mov rbx, rax
    cmp qword ptr [rip+dnc_says], 0
    jne 3b
5:  cmp r15, r12
    jne 6f
    cmp r15, r14                    # nothing: without the empty line before it
    je 6f
    sub r15, 2
6:  cmp r15, r14
    je 7f
    call dc_close
    jmp 8f
7:  mov r15, r13
8:  pop r14
    pop r13
    pop r12
    ret
.Ldc_apart:                         # an empty line, if something stands before it
    cmp r15, r14
    je 9f
    lea rsi, [rip+dc_nl2]
    jmp pb_cstr

# Is the effort that the request at work names "medium"?  Asked when th_eff is 2.  The places are those of
# req_think (chat.s), of which the last has the last word; a name that it does not know is as if it were not there.  -> ZF set = yes.  Clobbers all caller-saved registers.
dc_medium:
    push r12
    push r13
    mov r12d, 1                     # 0: yes
    mov rsi, [rip+body]
    lea rdi, [rip+k_reasoning]
    lea r13, [rip+k_nested_effort]
    call js_get
    mov rsi, rax
    call 1f
    lea r13, [rip+k_effort]
    mov rsi, [rip+body]
    call 1f
    mov rsi, [rip+body]
    lea rdi, [rip+k_ctk]
    call js_get
    mov rsi, rax
    call 1f
    test r12d, r12d
    pop r13
    pop r12
    ret
1:  test rsi, rsi
    jz 2f
    cmp byte ptr [rsi], '{'
    jne 2f
    mov rdi, r13
    call js_get
    test rax, rax
    jz 2f
    cmp byte ptr [rax], '"'
    jne 2f
    mov rsi, rax
    lea r8, [rip+th_tab]
3:  cmp byte ptr [r8], 0xff
    je 2f
    lea rdi, [r8+1]
    call js_is_str
    je 5f
4:  inc r8
    cmp byte ptr [r8], 0
    jne 4b
    inc r8
    jmp 3b
5:  lea rdi, [rip+dc_t_medium]
    call js_is_str
    setne r12b
2:  ret

# A turn of Granite's ends.  Clobbers rax, rcx, rsi.
dc_gend:
    mov eax, [rip+id_im_end]
    call pb_special
    mov rsi, [rip+dnc_sep]
    jmp pb_cstr

# The system turn of a Granite template for a conversation without one, if it has one.
# Clobbers all caller-saved registers.
dc_gsys:
    cmp qword ptr [rip+dnc_gtext], 0
    je 9f
    lea rsi, [rip+dc_role0]
    call dc_head
    lea rsi, [rip+dc_gtexts]
    mov rax, [rip+dnc_gtext]
    lea rax, [rax+rax-2]            # the texts before it, in two parts each
    jmp 2f
1:  call cstr_len
    lea rsi, [rsi+rdx+1]
    dec rax
2:  test rax, rax
    jnz 1b
    push rsi
    call pb_cstr
    pop rsi
    call cstr_len
    lea rsi, [rsi+rdx+1]
    cmp byte ptr [rsi], 0
    je 3f
    push rsi
    call dc_today
    pop rsi
    call pb_cstr
3:  cmp qword ptr [rip+dnc_marks], 0
    je 4f
    cmp dword ptr [rip+th_eff], 0
    je 4f
    lea rsi, [rip+dc_gthink]
    call pb_cstr
    lea rsi, [rip+dc_gtags]
    lea rax, [rip+dc_gheads]
    cmp qword ptr [rip+dnc_marks], 2
    cmove rsi, rax
    call pb_cstr
4:  jmp dc_gend
9:  ret

# Granite 3.2 and 3.3: "thinking" in chat_template_kwargs, the name their templates have for
# it, has the last word on whether the model shall reason, but for an answer that must be JSON.
# Clobbers all caller-saved registers.
dc_gasked:
    cmp qword ptr [rip+jc_on], 0
    jne 9f
    cmp qword ptr [rip+tc_force], 0
    jne 9f
    mov rsi, [rip+body]
    lea rdi, [rip+k_ctk]
    call js_get
    test rax, rax
    jz 9f
    cmp byte ptr [rax], '{'
    jne 9f
    mov rsi, rax
    lea rdi, [rip+dc_kthink]
    call js_get
    test rax, rax
    jz 9f
    xor ecx, ecx
    lea rdx, [rip+lit28]
    cmp byte ptr [rax], 'f'
    je 1f
    cmp byte ptr [rax], 't'
    jne 9f
    cmp dword ptr [rip+th_eff], 0
    jne 9f
    inc ecx
    lea rdx, [rip+th_key]
1:  mov [rip+th_eff], ecx
    mov [rip+in_think], ecx
    mov [rip+fl_lit], rdx
9:  ret

# An answer of Granite 3.2 or 3.3 that was asked to reason.  Its marks are no tokens but text,
# cut into tokens in any way, so they are looked for byte by byte: a byte is held back as long
# as it and those behind it may be the beginning of a mark.  White space before a part is left
# out.  An answer that begins with no mark is one without reasoning, and keeps it.
# From dnc_next, in the place of take_token (chat.s): eax = the token.  Clobbers all
# caller-saved registers.
dnc_split:
    push rbx
    push r12
    push r13
    mov edi, eax
    call tok_piece
    mov rbx, rax                    # rbx .. r12 = its text
    lea r12, [rax+rdx]
1:  cmp rbx, r12
    jae 7f
    mov al, [rbx]
    inc rbx
    mov rcx, [rip+dnc_nheld]
    test rcx, rcx
    jnz 2f
    cmp al, ' '
    ja 2f
    cmp qword ptr [rip+dnc_part], SP_BEGIN
    je 11f
    mov rdx, [rip+ct_p]
    cmp rdx, [rip+ct_split]
    je 1b                           # (white space before a part)
    jmp 2f
11: lea rsi, [rbx-1]                # that before the first is text when no mark follows
    mov ecx, 1
    call tk_put
    jmp 1b
2:  lea rdx, [rip+dnc_held]
    mov [rdx+rcx], al
    inc rcx
    mov [rip+dnc_nheld], rcx
3:  call sp_match
    test eax, eax
    jz 1b                           # may become one
    js 4f
    mov rax, [rip+dnc_part]         # a mark
    mov rcx, r12
    sub rcx, rbx
    call lp_mark
    mov qword ptr [rip+dnc_nheld], 0
    inc qword ptr [rip+dnc_part]
    cmp eax, SP_THINK
    ja 31f
    je 30f
    mov rax, [rip+ct_split]         # (the white space before it)
    mov [rip+ct_p], rax
    jmp 1b
30: call th_end
    mov dword ptr [rip+in_think], 0
    jmp 1b
31: cmp eax, SP_BEHIND
    je 1b
    mov qword ptr [rip+stop_hit], 1         # the end of the answer proper: of the whole, too
    jmp 8f
4:  test qword ptr [rip+dnc_part], 1
    jz 5f
    dec qword ptr [rip+dnc_nheld]   # none: the first byte is text, and the rest is looked at again
    mov rcx, r12
    sub rcx, rbx
    mov [rip+lp_rest], rcx
    lea rsi, [rip+dnc_held]
    mov ecx, 1
    cmp qword ptr [rip+dnc_part], SP_THINK
    je 41f
    call tk_text
    cmp qword ptr [rip+stop_hit], 0
    jne 8f
    jmp 42f
41: call tk_put
42: mov rcx, [rip+dnc_nheld]
    test rcx, rcx
    jz 1b
    lea rdi, [rip+dnc_held]
    lea rsi, [rdi+1]
    rep movsb
    jmp 3b
5:  mov rcx, r12
    sub rcx, rbx
    mov [rip+lp_rest], rcx
    call sp_plain                   # the answer proper, which nothing ends
    mov qword ptr [rip+lp_rest], 0
    mov rsi, rbx
    mov rcx, r12
    sub rcx, rbx
    call tk_add
    jmp 9f
7:  mov qword ptr [rip+lp_rest], 0
    mov eax, [rip+dnc_part]
    cmp eax, SP_THINK
    jne 71f
    call fl_reason
    jmp 9f
71: cmp eax, SP_TEXT
    jne 9f
8:  call flush_content
9:  mov qword ptr [rip+lp_rest], 0
    pop r13
    pop r12
    pop rbx
    mov rax, [rip+n_new]            # the last token of the answer?
    inc rax
    cmp rax, [rip+max_new]
    jb 91f
    cmp qword ptr [rip+stop_hit], 0
    je dnc_rest
91: ret

# The rcx bytes at rsi go to the content buffer, when there is room.  Clobbers rax, rcx, rsi, rdi.
tk_put:
    mov rdi, [rip+ct_p]
    mov rax, rdi
    sub rax, [rip+content]
    add rax, rcx
    cmp rax, BUF_BIG-16
    jae 1f
    rep movsb
    mov [rip+ct_p], rdi
1:  ret

# The text ends at r9: with a stop string, none of whose bytes was sent?  -> rax = where it
# begins, 0 for none.  Of several that end there the longest counts.  Clobbers rcx, rdx, rsi,
# rdi, r8.
stop_ends:
    xor edx, edx
    xor r8d, r8d
1:  lea rax, [rip+stop_len]
    mov rcx, [rax+r8*8]
    test rcx, rcx
    jz 4f                           # (there are no more)
    mov rsi, r9
    sub rsi, rcx
    cmp rsi, [rip+ct_sent]
    jb 3f
    mov rax, r8
    shl rax, 8
    lea rdi, [rip+stop_s]
    add rdi, rax
2:  mov al, [rsi]
    cmp al, [rdi]
    jne 3f
    inc rsi
    inc rdi
    dec rcx
    jnz 2b
    lea rax, [rip+stop_len]
    mov rcx, r9
    sub rcx, [rax+r8*8]
    test rdx, rdx
    jz 21f
    cmp rcx, rdx
    jae 3f
21: mov rdx, rcx
3:  inc r8
    cmp r8, STOP_N
    jb 1b
4:  mov rax, rdx
    ret

# The answer ends at rax, before a stop string.
stop_cut:
    mov [rip+ct_p], rax
    mov qword ptr [rip+stop_hit], 1
    mov qword ptr [rip+stop_hold], 0
    ret

# stop_find (chat.s) jumps here: is there a stop string in what was not sent?  Of several the
# one that is complete first ends the answer.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
stop_first:
    cmp qword ptr [rip+pl_lead], 0  # the begin of the text, without the blank that is not of it (zzplain.s)
    je 8f
    mov rsi, [rip+ct_sent]
    mov rcx, [rip+ct_p]
    sub rcx, rsi
    jbe 9f
    mov qword ptr [rip+pl_lead], 0
    cmp byte ptr [rsi], ' '
    jne 8f
    mov rdi, rsi
    inc rsi
    dec rcx
    rep movsb
    mov [rip+ct_p], rdi
8:
    cmp qword ptr [rip+stop_len], 0
    je 9f
    mov r9, [rip+ct_sent]
1:  inc r9
    cmp r9, [rip+ct_p]
    ja 9f
    call stop_ends
    test rax, rax
    jz 1b
    jmp stop_cut
9:  ret

# In tool_finish (chat.s): the text of a call that is none stands in the content now, to rdi.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
tf_text:
    mov [rip+ct_p], rdi
    jmp stop_first

# What of the reasoning can be sent -> rsi = its first byte that was not, rdx = the end.
# th_ends (also for rb_tail, chat.s): the end rdx of the text at rsi without an unfinished
# character and white space, in any order, so that nothing is left to take away: what a
# stream has sent is then always the beginning of what one document has.
# Clobber rax, rcx, r8.
th_trim:
    mov rsi, [rip+ct_sent]
    mov rdx, [rip+ct_p]
# -> rdx = that end.  Clobbers rax, rcx, r8.
th_ends:
    push rdx
    call utf8_cut
1:  cmp rdx, rsi
    jbe 2f
    cmp byte ptr [rdx-1], ' '
    ja 2f
    dec rdx
    jmp 1b
2:  pop rax
    cmp rax, rdx
    jne th_ends
    ret

# fl_reason (chat.s) jumps here.  Clobbers all caller-saved registers.
fl_think:
    push qword ptr [rip+stop_hold]
    call th_trim
    mov rax, [rip+ct_p]
    sub rax, rdx
    mov [rip+stop_hold], rax
    call flush_content
    pop qword ptr [rip+stop_hold]
    ret

# gen_done (chat.s) jumps here: an answer that ended in its reasoning has no content, and
# what is left out of the reasoning is not sent either.  One whose client left is no answer to keep.
# Clobbers all caller-saved registers.
fl_done:
    cmp qword ptr [rip+client_gone], 0
    je 3f
    call am_drop
3:
    mov qword ptr [rip+stop_hold], 0
    cmp qword ptr [rip+stop_hit], 0 # (one in the text of a call that the end closed)
    je 2f
    cmp qword ptr [rip+n_tc], 0
    jne 2f
    lea rax, [rip+fr_stop]
    mov [rip+finish], rax
2:  cmp dword ptr [rip+in_think], 1
    jne 1f
    call th_trim
    mov [rip+ct_p], rdx
    mov [rip+ct_split], rdx
1:  ret

# The same for the answer proper, which ends before a stop string.  They are looked for behind
# every byte: of several the one that is complete first counts, however the text is cut.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
tk_text:
    push rbx
    push r12
    mov rbx, rsi
    mov r12, rcx
1:  test r12, r12
    jz 9f
    cmp qword ptr [rip+stop_hit], 0
    jne 9f
    mov rsi, rbx
    mov ecx, 1
    call tk_put
    inc rbx
    dec r12
    mov r9, [rip+ct_p]
    call stop_ends
    test rax, rax
    jz 1b
    call stop_cut
9:  pop r12
    pop rbx
    ret

# And to the client.  Clobbers all caller-saved registers.
tk_add:
    call tk_text
    jmp flush_content

# What is held is text, and so is all that follows.  Clobbers all caller-saved registers.
sp_plain:
    cmp dword ptr [rip+in_think], 1
    jne 1f
    mov rsi, [rip+ct_split]         # there was no mark at all: the white space at the beginning
    mov rcx, [rip+ct_p]             # is no reasoning, but the first of the text
    sub rcx, rsi
    mov [rip+ct_p], rsi
    push rsi
    push rcx
    call th_end
    mov dword ptr [rip+in_think], 0
    pop rcx
    pop rsi
    call tk_add
1:  mov qword ptr [rip+dnc_part], SP_PLAIN
    lea rsi, [rip+dnc_held]
    xor ecx, ecx
    xchg rcx, [rip+dnc_nheld]
    jmp tk_add

# The answer has ended, and what is held was no mark.  Clobbers all caller-saved registers.
dnc_rest:
    cmp qword ptr [rip+hy_on], 0
    jne hy_rest
    cmp qword ptr [rip+dnc_marks], 0
    je 9f
    cmp qword ptr [rip+dnc_part], SP_BEGIN
    je sp_plain
    cmp qword ptr [rip+dnc_nheld], 0
    je 9f
    cmp qword ptr [rip+dnc_part], SP_THINK
    jne sp_plain
    lea rsi, [rip+dnc_held]
    xor ecx, ecx
    xchg rcx, [rip+dnc_nheld]
    call tk_put
    jmp fl_reason
9:  ret

# The bytes held against the marks that may stand here -> eax = 1 one of them, 0 the beginning
# of one, -1 neither.  Clobbers rcx, rdx, rsi, rdi, r8.
sp_match:
    lea rsi, [rip+sp_tags]
    lea rax, [rip+sp_heads]
    cmp qword ptr [rip+dnc_marks], 2
    cmove rsi, rax
    mov rcx, [rip+dnc_part]
1:  test rcx, rcx                   # past the lists before
    jz 3f
2:  lodsb
    test al, al
    jnz 21f
    dec rcx
    jmp 1b
21: lodsb
    test al, al
    jnz 21b
    jmp 2b
3:  mov r8, [rip+dnc_nheld]
    lea rdi, [rip+dnc_held]
4:  cmp byte ptr [rsi], 0
    je 7f
    xor ecx, ecx
5:  cmp rcx, r8
    jae 6f
    mov al, [rsi+rcx]
    cmp al, [rdi+rcx]
    jne 8f
    inc rcx
    jmp 5b
6:  xor eax, eax
    cmp byte ptr [rsi+rcx], 0
    sete al
    ret
7:  mov eax, -1
    ret
8:  lodsb
    test al, al
    jnz 8b
    jmp 4b

# SmolLM3: the reasoning, opened and closed, where the request has none.  Clobbers rax, rcx, rsi.
dc_smnone:
    cmp dword ptr [rip+th_eff], 0
    jne 1f
    mov eax, [rip+id_think]
    call pb_special
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    mov eax, [rip+id_ethink]
    call pb_special
    lea rsi, [rip+dc_nl]
    jmp pb_cstr
1:  ret

# Granite 4.2: the text of the earlier answer rbx, r14 = the last question of the talk (0:
# none).  The reasoning it came with stands before an answer behind that question; every other
# one has <think></think> there, and nothing of what lies before its last </think>.  Where a
# text has one of the two marks alone, or both behind the last question, the template leaves
# it as it is, and so they are letters.  -> r12 = where the text begins behind the reasoning.
# Clobbers all caller-saved registers and r13.
dc_past:
    xor r13d, r13d
    mov rsi, rbx
    lea rdi, [rip+k_reasoning_content]
    call js_get
    test rax, rax
    jz 1f
    cmp byte ptr [rax], '"'
    jne 1f
    mov r13, rax                    # r13 = the reasoning, or 0: a text of white space is none
    mov rsi, rax
    mov rdi, [rip+tmp]
    call js_str
    mov rcx, rdi
    mov rsi, [rip+tmp]
    call dc_bare
    cmp rsi, rcx
    jb 1f
    xor r13d, r13d
1:  mov eax, [rip+id_think]
    call pb_special
    test r13, r13
    jz 3f
    cmp rbx, r14
    jb 2f
    lea rsi, [rip+dc_nl]            # behind the last question: the reasoning
    call pb_cstr
    mov rsi, r13
    call pb_str
    lea rsi, [rip+dc_nl]
    call pb_cstr
    call .Ldc_end
    lea rsi, [rip+dc_nl]
    call pb_cstr
    call dc_content
    jmp 6f
2:  call .Ldc_end                   # before it a line feed is left of it
    lea rsi, [rip+dc_nl]
    call pb_cstr
    call dc_content
    jmp 5f
3:  call .Ldc_end
    call dc_content
    cmp qword ptr [rip+pb_over], 0
    jne 9f
    lea rdi, [rip+dc_t_think]
    call .Ldc_has
    setnz al
    movzx r13d, al
    lea rdi, [rip+dc_t_ethink]
    call .Ldc_has
    setnz al
    movzx eax, al
    add r13d, eax
    jz 6f                           # neither mark
    cmp r13d, 2
    jne 4f
    cmp rbx, r14
    jb 5f
4:  lea r15, [r12-10]               # the text alone, where the two tokens stood
    mov r12, r15
    call dc_content
    mov rdi, r12
    jmp dc_trim
5:  cmp qword ptr [rip+pb_over], 0  # what lies behind the last </think>
    jne 9f
    mov r13, r12
51: mov rsi, r13
    mov rdx, r15
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    test rax, rax
    jz 52f
    lea r13, [rax+8]
    jmp 51b
52: mov rsi, r13
    mov rcx, r15
    sub rcx, r13
    mov rdi, r12
    rep movsb
    mov r15, rdi
6:  cmp qword ptr [rip+pb_over], 0  # without the white space at its end
    jne 9f
    mov rsi, r12
    mov rcx, r15
    call dc_bare
    cmp rsi, rcx                    # (all of it is white)
    cmove rcx, r12
    mov r15, rcx
9:  ret
.Ldc_end:                           # the token </think>, r12 = where the text behind it begins
    mov eax, [rip+id_ethink]
    call pb_special
    mov r12, r15
    ret

# SmolLM3's system turn in the place of the text r12 .. r15, the system text of the request (or
# nothing).  /think or /no_think in it has the last word on the reasoning, but for an answer that
# must be JSON and for a decision, which have none; /system_override leaves out all but the text.  As in the template the
# turn is ended by nothing unless the text says /system_override.  Clobbers all caller-saved registers.
dc_smhead:
    cmp qword ptr [rip+pb_over], 0
    jne 9f
    mov rax, r15
    sub rax, r12
    cmp rax, DC_BIG
    ja 8f
    push r13
    push r14
    lea rdi, [rip+dc_t_no]
    call .Ldc_has
    jnz 1f
    lea rdi, [rip+dc_t_yes]
    call .Ldc_has
    jz 2f
    call sy_is                      # it asks for reasoning
    jnz 2f
    cmp qword ptr [rip+jc_on], 0
    jne 2f
    cmp dword ptr [rip+th_eff], 0
    jne 2f
    mov dword ptr [rip+th_eff], 1
    mov dword ptr [rip+in_think], 1
    lea rax, [rip+th_key]
    jmp 11f
1:  mov dword ptr [rip+th_eff], 0   # it asks for none
    mov dword ptr [rip+in_think], 0
    lea rax, [rip+lit28]
11: mov [rip+fl_lit], rax
2:  lea rdi, [rip+dc_t_over]
    call .Ldc_has
    setnz al
    movzx r13d, al                  # r13 = 1: the text alone
    mov rsi, r12                    # the text goes to tmp .. r14
    mov rcx, r15
    sub rcx, r12
    mov rdi, [rip+tmp]
    rep movsb
    mov r14, rdi
    mov r15, r12
    lea rdi, [rip+dc_t_no]
    call dc_drop
    lea rdi, [rip+dc_t_yes]
    call dc_drop
    call .Ldc_right
    xor eax, eax
    call dc_open
    test r13d, r13d
    jz 3f
    lea rdi, [rip+dc_t_over]
    call dc_drop
    call .Ldc_right
    call .Ldc_given
    call dc_close
    jmp 7f
3:  lea rsi, [rip+dc_sm1]
    call pb_cstr
    call dc_today
    lea rsi, [rip+dc_sm2]
    call pb_cstr
    lea rsi, [rip+dc_t_yes]
    lea rax, [rip+dc_t_no]
    cmp dword ptr [rip+th_eff], 0
    cmove rsi, rax
    call pb_cstr
    lea rsi, [rip+dc_sm3]
    call pb_cstr
    cmp r14, [rip+tmp]
    je 4f
    call .Ldc_given
    jmp 6f
4:  lea rsi, [rip+dc_sm4]
    call pb_cstr
    cmp dword ptr [rip+th_eff], 0
    je 6f
    lea rsi, [rip+dc_sm5]
    call pb_cstr
    mov eax, [rip+id_think]
    call pb_special
    lea rsi, [rip+dc_sm6]
    call pb_cstr
    mov eax, [rip+id_ethink]
    call pb_special
    lea rsi, [rip+dc_sm7]
    call pb_cstr
6:  lea rsi, [rip+dc_nl2]
    call pb_cstr
7:  pop r14
    pop r13
9:  ret
8:  mov qword ptr [rip+pb_over], 1
    ret
.Ldc_has:                           # is the text rdi in r12 .. r15?  ZF clear = yes
    mov rsi, r12
    mov rdx, r15
    call mem_find
    test rax, rax
    ret
.Ldc_given:                         # tmp .. r14 to the prompt
    call pb_guard
    mov rsi, [rip+tmp]
    mov rcx, r14
    sub rcx, rsi
    mov rdi, r15
    rep movsb
    mov r15, rdi
    ret
.Ldc_right:                         # tmp .. r14 without the white space at its end
    mov rsi, [rip+tmp]
    mov rcx, r14
    call dc_bare
    cmp rsi, rcx                    # (all of it is white)
    cmove rcx, [rip+tmp]
    mov r14, rcx
    ret

# The text tmp .. r14 without the text rdi in it, wherever that stands, as Python's replace -> r14 = its new end.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10.
dc_drop:
    mov rsi, rdi
    call cstr_len
    mov r10, rdx                    # r10 = its length
    mov r9, [rip+tmp]               # r9 = the end of what is kept
    mov rsi, r9
1:  push rsi
    mov rdx, r14
    call mem_find
    pop rsi
    mov rcx, rax
    test rax, rax
    cmovz rcx, r14
    sub rcx, rsi                    # up to the next of them, or to the end
    push rdi
    mov rdi, r9
    rep movsb
    mov r9, rdi
    pop rdi
    test rax, rax
    jz 2f
    lea rsi, [rax+r10]
    jmp 1b
2:  mov r14, r9
    ret

# The header of a turn of Llama 3 or Granite, rsi = the role's name.  Clobbers rax, rcx, rsi.
dc_head:
    push rsi
    mov eax, [rip+id_im_start]
    call pb_special
    pop rsi
    call pb_cstr
    mov rax, [rip+dnc_eh]
    jmp pb_special

# The day rax since 1970-01-01 -> rdi = the day of its month, r8 = the month, 0 January .. 11 December, r9 = the year.  Clobbers rax, rcx,
# rdx, rsi.
dc_civil:
    add rax, 719468                 # days since 0000-03-01
    xor edx, edx
    mov ecx, 146097
    div rcx
    imul r9, rax, 400               # r9 = the year, rdx = the day of its 400 years
    mov rdi, rdx
    mov rsi, rdx                    # year of them: (d - d/1460 + d/36524 - d/146096) / 365
    mov rax, rdi
    xor edx, edx
    mov ecx, 1460
    div rcx
    sub rsi, rax
    mov rax, rdi
    xor edx, edx
    mov ecx, 36524
    div rcx
    add rsi, rax
    mov rax, rdi
    xor edx, edx
    mov ecx, 146096
    div rcx
    sub rsi, rax
    mov rax, rsi
    xor edx, edx
    mov ecx, 365
    div rcx
    add r9, rax
    imul rcx, rax, 365              # the day of the year from 1 March:
    sub rdi, rcx                    # d - (365 y + y/4 - y/100)
    mov rcx, rax
    shr rcx, 2
    sub rdi, rcx
    xor edx, edx
    mov ecx, 100
    div rcx
    add rdi, rax
    lea rax, [rdi+rdi*4+2]          # month from March: (5 d + 2) / 153
    xor edx, edx
    mov ecx, 153
    div rcx
    mov r8, rax                     # r8 = 0 March .. 11 February
    imul rax, rax, 153
    add rax, 2
    xor edx, edx
    mov ecx, 5
    div rcx
    sub rdi, rax
    inc rdi                         # rdi = the day of the month
    add r8, 2
    cmp r8, 12
    jb 1f
    sub r8, 12
    inc r9
1:  ret

# "Today Date" of the template: today (UTC), as "28 Dec 2026", or the date it has for a
# program without a clock; Granite's "December 28, 2026", SmolLM3's "28 December 2026" and Mistral's "2026-12-28", or the day before that.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dc_today:
    cmp qword ptr [rip+dnc_date], 2
    lea rsi, [rip+dc_date2]
    jb pb_cstr
    mov rax, [rip+created]
    xor edx, edx
    mov ecx, 86400
    div rcx
    sub rax, [rip+mi_ago]
    call dc_civil
    sub rsp, 24
    mov rax, rdi
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    add dl, '0'
    cmp qword ptr [rip+dnc_date], 2
    ja 2f
    mov [rsp], al
    mov [rsp+1], dl
    mov byte ptr [rsp+2], ' '
    lea rcx, [rip+dc_months]
    lea rax, [r8+r8*2]
    mov dx, [rcx+rax]
    mov [rsp+3], dx
    mov dl, [rcx+rax+2]
    mov [rsp+5], dl
    mov byte ptr [rsp+6], ' '
    lea rdi, [rsp+7]
11: mov rax, r9
    call fmt_u64
    mov byte ptr [rdi], 0
    mov rsi, rsp
    call pb_cstr
    add rsp, 24
    ret
2:  cmp qword ptr [rip+dnc_date], 5
    je 7f
    movzx ecx, dl                   # the month with its whole name (at the most 18 bytes and a 0)
    shl ecx, 8
    mov cl, al                      # cx = the two digits of the day
    lea rsi, [rip+dc_longm]
    jmp 4f
3:  inc rsi
    cmp byte ptr [rsi-1], 0
    jne 3b
    dec r8
4:  test r8, r8
    jnz 3b
    mov rdi, rsp
    cmp qword ptr [rip+dnc_date], 3
    je 5f
    mov [rdi], cx
    mov byte ptr [rdi+2], ' '
    add rdi, 3
5:  mov al, [rsi]
    test al, al
    jz 6f
    mov [rdi], al
    inc rsi
    inc rdi
    jmp 5b
6:  mov byte ptr [rdi], ' '
    inc rdi
    cmp qword ptr [rip+dnc_date], 3
    jne 11b
    mov [rdi], cx
    mov word ptr [rdi+2], 0x202c    # ", "
    add rdi, 4
    jmp 11b
7:  mov [rsp+8], al                 # 2026-12-30, as Mistral's have it
    mov [rsp+9], dl
    mov byte ptr [rsp+10], 0
    mov rax, r9                     # (four digits)
    mov rdi, rsp
    push r8
    call fmt_u64
    pop r8
    mov byte ptr [rsp+4], '-'
    lea rax, [r8+1]
    xor edx, edx
    mov ecx, 10
    div rcx
    add al, '0'
    add dl, '0'
    mov [rsp+5], al
    mov [rsp+6], dl
    mov byte ptr [rsp+7], '-'
    mov rsi, rsp
    call pb_cstr
    add rsp, 24
    ret

# The answer of an earlier turn, as Qwen3's template gives it back: the text from r12 to
# r15, rbx = its message, r14 = the last question.  Its reasoning is reasoning_content, or
# what stands in the text before </think>.  An answer before the last question loses it.
# Clobbers all caller-saved registers and r13.
dc_hist:
    mov rax, r15
    sub rax, r12
    cmp rax, DC_BIG
    ja 8f
    push 0                          # [rsp] = the bytes of the reasoning
    mov qword ptr [rip+dnc_some], 0
    mov r13, r12                    # r13 = the content
    mov rsi, rbx
    lea rdi, [rip+k_reasoning_content]
    call js_get
    test rax, rax
    jz 1f
    cmp byte ptr [rax], '"'
    jne 1f
    mov rsi, rax
    mov rdi, [rip+tmp]
    call js_str
    mov rcx, rdi
    mov rsi, [rip+tmp]
    call dc_asked
    call dc_strip
    jmp 5f
1:  cmp qword ptr [rip+dnc_says], 0
    jne 6f
    mov byte ptr [r15], 0
    mov rsi, r12
    mov rdx, r15
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    test rax, rax
    jz 6f
    mov rcx, rax                    # rcx = the end of the reasoning,
    mov r9, r12                     # r9 = its start: behind the last <think> before that
2:  mov rsi, r9
    mov rdx, rcx
    push rcx
    lea rdi, [rip+dc_t_think]
    call mem_find
    pop rcx
    test rax, rax
    jz 3f
    lea r9, [rax+7]
    jmp 2b
3:  lea r13, [rcx+8]                # the content: behind the last </think>
4:  mov rsi, r13
    mov rdx, r15
    push rcx
    lea rdi, [rip+dc_t_ethink]
    call mem_find
    pop rcx
    test rax, rax
    jz 41f
    lea r13, [rax+8]
    jmp 4b
41: cmp r13, r15                    # without the line feeds before it
    jae 42f
    cmp byte ptr [r13], 10
    jne 42f
    inc r13
    jmp 41b
42: mov rsi, r9
    call dc_strip
    add rcx, rsi
    call dc_asked
    sub rcx, rsi
5:  mov [rsp], rcx                  # rsi, rcx = the reasoning without line feeds around it
    mov rdi, [rip+tmp]
    cmp rsi, rdi
    je 51f
    rep movsb                       # (to a lower address or another buffer)
51:
6:  xor eax, eax
    cmp r13, r15
    setb al
    mov [rip+dh_some], rax          # (as the text is before it loses line feeds below)
    cmp qword ptr [rip+dnc_keeps], 0
    jne 61f
    cmp rbx, r14                    # before the last question: the content alone
    jbe 7f
    cmp qword ptr [rip+dnc_opened], 0
    jne 61f                         # (one template has them in every answer behind it)
    cmp qword ptr [rip+dnc_some], 0
    jne 61f
    mov rsi, rbx                    # behind it: the last message always has the marks
    call js_next
    test rax, rax
    jnz 7f
61: cmp r13, r15
    jae 62f
    cmp byte ptr [r13], 10
    jne 62f
    inc r13
    jmp 61b
62: mov rcx, r15                    # the content behind the reasoning in tmp, then both to
    sub rcx, r13                    # the prompt between the marks
    push rcx
    mov rsi, r13
    mov rdi, [rip+tmp]
    add rdi, [rsp+8]
    rep movsb
    mov r15, r12
    mov eax, [rip+id_think]
    call pb_special
    lea rsi, [rip+dc_nl]
    call pb_cstr
    mov rsi, [rip+tmp]
    mov rcx, [rsp+8]
    mov rdi, r15
    rep movsb
    mov r15, rdi
    push rsi
    lea rsi, [rip+dc_nl]
    call pb_cstr
    mov eax, [rip+id_ethink]
    call pb_special
    lea rsi, [rip+dc_nl2]
    call pb_cstr
    pop rsi
    pop rcx
    mov rdi, r15
    rep movsb
    mov r15, rdi
    add rsp, 8
    ret
7:  mov rsi, r13
    mov rcx, r15
    sub rcx, r13
    mov rdi, r12
    cmp rsi, rdi
    je 71f
    rep movsb
    mov r15, rdi
71: add rsp, 8
    ret
8:  mov qword ptr [rip+pb_over], 1  # so long a text does not fit
    ret

# Has the answer reasoning, by its text from rsi to rcx?  -> dnc_some.  One version of the
# template asks whether the text is empty, another whether it is white.  Clobbers rax, rdx, r8, r9.
dc_asked:
    push rsi
    push rcx
    cmp qword ptr [rip+dnc_blank], 0
    je 1f
    call dc_bare
1:  xor eax, eax
    cmp rsi, rcx
    setb al
    mov [rip+dnc_some], rax
    pop rcx
    pop rsi
    ret

# The text from rsi to rcx without the line feeds around it, or with one template without the
# white space -> rsi, rcx = its length.  Clobbers rax, rdx, r8, r9.
dc_strip:
    cmp qword ptr [rip+dnc_opened], 0
    je 1f
    call dc_bare
1:  cmp rsi, rcx
    jae 3f
    cmp byte ptr [rcx-1], 10
    jne 2f
    dec rcx
    jmp 1b
2:  cmp byte ptr [rsi], 10
    jne 3f
    inc rsi
    jmp 2b
3:  sub rcx, rsi
    ret

# ---- the kept conversations ----

# The place for the prompt in ids -> rax = the tokens of it that need not be read, below
# n_ids, and n_shared = those it has in common with a conversation.  The conversation with
# the longest common beginning goes on when the prompt continues it, at least to where the
# answer's turn began in its last prompt.  Otherwise it is kept, and what is shared is copied to the place
# that was not used for the longest time: an empty one, as long as there is one; for a decision
# then one that a decision used (DS_Q), and after those one with a conversation.
# With linear attention a place shares what dl_legal says; it goes on from there or not at all,
# since a state is of all the tokens it has read and there is no beginning of it to copy.
# Clobbers all caller-saved registers.
dc_match:
    push rbx
    push r12
    push r13
    push r14
    push r15
    call sy_is
    setnz al
    movzx r15d, al                  # r15 = 1: a decision
    mov r8, [rip+ids]
    lea rbx, [rip+dnc_slots]
    mov r9, [rip+dnc_nsl]
    mov r12, rbx                    # r12 = the best place, r13 = what it shares
    mov r13, -1
    mov r14, rbx                    # r14 = the oldest, r11 = its age.  For a decision a place with a
    mov r11, -1                     # conversation is younger than any other
1:  mov rcx, [rbx+DS_N]
    cmp rcx, [rip+n_ids]
    cmova rcx, [rip+n_ids]
    mov rsi, [rbx+DS_IDS]
    xor eax, eax
2:  cmp rax, rcx
    jae 3f
    mov edx, [rsi+rax*4]
    cmp edx, [r8+rax*4]
    jne 3f
    inc rax
    jmp 2b
3:  cmp qword ptr [rip+dl_n], 0
    je 30f
    mov rcx, [rip+n_ids]            # (one token at the least is read)
    dec rcx
    cmp rax, rcx
    cmova rax, rcx
    mov rdi, [rbx+DS_KV]
    call dl_legal
30: cmp rax, r13
    jl 4f
    jg 31f                          # of two that share as much, one that the prompt continues
    cmp rax, [rbx+DS_N]
    je 31f
    cmp rax, [rbx+DS_P]
    jb 4f
31: mov r13, rax
    mov r12, rbx
4:  mov rax, [rbx+DS_AGE]
    test rax, rax
    jz 41f
    mov rcx, r15
    sub rcx, [rbx+DS_Q]
    jle 41f
    bts rax, 62
41: cmp rax, r11
    cmovb r14, rbx
    cmovb r11, rax
    add rbx, DS_SIZE
    dec r9
    jnz 1b
    mov [rip+n_shared], r13
    cmp qword ptr [rip+dl_n], 0
    je 5f
    test r13, r13
    jnz 8f
    jmp 7f
5:  mov rax, r13
    cmp rax, [r12+DS_N]
    je 8f
    cmp rax, [r12+DS_P]
    jae 8f
    cmp r14, r12
    je 8f
    test r13, r13
    jz 7f
    mov rsi, [r12+DS_IDS]           # the common beginning: its tokens,
    mov rdi, [r14+DS_IDS]
    mov rcx, r13
    rep movsd
    mov r8, [rip+dn_v+V_NB*8]       # and the cells of every head, keys and values
    add r8, r8
    mov r9, [rip+dn_ctx]
    imul r9, [rip+dn_dim+DM_H*8]
    add r9, r9                      # r9 = bytes from a head to the next
5:  mov rax, [r12+DS_KV]
    mov r10, [rax+r8*8-8]
    mov rax, [r14+DS_KV]
    mov r11, [rax+r8*8-8]
    mov rdx, [rip+dn_v+V_KV*8]
6:  mov rsi, r10
    mov rdi, r11
    mov rcx, r13
    imul rcx, [rip+dn_dim+DM_H*8]
    rep movsw
    add r10, r9
    add r11, r9
    dec rdx
    jnz 6b
    dec r8
    jnz 5b
7:  mov r12, r14
8:  mov rax, [rip+n_ids]            # one token at the least is read: for its logits
    dec rax
    cmp r13, rax
    cmova r13, rax
    mov [r12+DS_N], r13
    mov [rip+dn_past], r13
    cmp qword ptr [rip+dnc_tpl], DT_PLAIN
    jb 81f
    mov rax, [rip+pl_at]            # (there pl_ready has counted them)
    jmp 10f
81: mov rsi, [rip+ids]              # the last message mark: the answer's turn
    mov edx, [rip+id_im_start]
    cmp qword ptr [rip+dnc_tpl], DT_DEEP    # (an answer has another mark there than a question, as with Mistral's)
    jb 9f
    mov edx, [rip+dnc_eh]
9:  cmp [rsi+rax*4], edx
    je 10f
    dec rax
    jns 9b
    xor eax, eax
10: mov [r12+DS_P], rax
    inc qword ptr [rip+dnc_clock]
    mov rax, [rip+dnc_clock]
    mov [r12+DS_AGE], rax
    mov [r12+DS_Q], r15
    mov [rip+dnc_cur], r12
    mov rsi, [r12+DS_KV]
    lea rdi, [rip+dn_lt]
    mov rcx, [rip+dn_v+V_NB*8]
9:  mov rax, [rsi]
    mov [rdi+L_CK*8], rax
    mov rax, [rsi+8]
    mov [rdi+L_CV*8], rax
    add rsi, 16
    add rdi, 1 << L_SHIFT
    dec rcx
    jnz 9b
    mov rax, r13
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
