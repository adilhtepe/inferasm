# AArch64.  Written by tools/a64/port.py from src/zzchat.s: a change belongs there, or
# in tools/a64/hand/ (docs/arm64.md).  The registers have the names of a64/defs.inc.
#
# The chat server for the dense decoders of zzdense.s (D113): `inferasm serve` with a model
# of one of those architectures.
#
# Nothing of the server is written a second time.  The requests are read, queued and refused
# by http.s and zserve.s, and answered by chat_complete (chat.s): the settings, the stream,
# stop strings, JSON answers, the reasoning, the usage and the line on stderr.  The two
# files know the big model in a few places; each of those calls a routine of this file in
# the place of an instruction of the same length, and the routine goes on to what stood
# there unless this server runs (dnc_on):
# dnc_fibers  serve           no other fiber: one request at a time
# dnc_models  handle          the answer to GET /v1/models, by the name in the file
# dnc_find    chat_init       a control token the vocabulary may lack
# dnc_model   the answers     the name of the model
# dnc_prompt  sy_render       everything from the prompt to its logits: the template, the
# tokens, the kept conversation it goes on from, the pass.
# It goes on at chat_answer, behind the big model's own way.
# dnc_begin, dnc_next         in the place of gen_begin and gen_next: the next token
# dnc_keep, dnc_named         sy_keep, sy_complete: a decision (zzsys.s) is a prompt too, and
# ends at its logits
# The command `decide` (dnc_decide) goes the same way without a server.
#
# The template of a file is a program (Jinja), which is not run.  Six forms are written here:
# ChatML      <|im_start|>role LF text <|im_end|> LF, with the system text the template
# has for a conversation without one (Qwen2.5, Hermes)
# Qwen3's     the same with the reasoning, which most of them close when it is not asked for;
# Qwen3.5's opens it when it is
# Llama 3's   <|start_header_id|>role<|end_header_id|> LF LF text <|eot_id|>, from 3.1 on
# with the two dates in the system turn
# Granite's   <|start_of_role|>role<|end_of_role|>text<|end_of_text|> LF, with one of six
# system texts for a conversation without one, or none (D124)
# SmolLM3's   ChatML behind a system turn that says the date and whether to reason (D124)
# Granite 4.2's  ChatML with a system turn always, <think></think> before the answers to
# earlier questions, and in the last question a word on the effort when that is
# low (D126)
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
.equ DN_NUMBERS, 1                  // of dense.inc the numbers alone: the tables are zzdense.s's
.include "dense.inc"

.equ DC_CTX, 32768                  // the most tokens of a conversation; the context_length if that is less
.equ DC_KEEP, 3                     // places besides the current one without -c: a client asks for a title,
# tags and what to ask next after an answer, each a prompt of its own
.equ DC_BIG, 12 << 20               // bytes of one message: more do not fit the context
.equ DS_KV, 0                       // a place: its addresses, the keys and the values of every block,
.equ DS_IDS, 8                      // its tokens,
.equ DS_N, 16                       // how many,
.equ DS_P, 24                       // where the answer's turn begins in its last prompt,
.equ DS_AGE, 32                     // when it was used (0: never),
.equ DS_Q, 40                       // 1: by a decision
.equ DS_SIZE, 48
.equ DT_CHATML, 0
.equ DT_LLAMA3, 1                   // the lowest 16 bits of an entry of zztpl.inc: this bit, and
.equ DTB_THINK, 1                   // Qwen3's reasoning,
.equ DTB_BLANK, 2                   // of which white space alone is none
.equ DTB_DATE, 3                    // the system turn with the two dates,
.equ DTB_TODAY, 4                   // the second that of today
.equ DTB_BOS, 5                     // the template writes the token before a text
.equ DTB_EOS, 6                     // it ends a message with the token that ends a text in the file
.equ DTB_PLAIN, 7                   // reasoning that is never closed: the model opens it, or does not
.equ DTB_HOLDS, 8                   // what a tool gave is a text that holds both marks anywhere
.equ DTB_CLOSED, 9                  // the reasoning is closed, whatever is asked
.equ DTB_OPENED, 10                 // Qwen3.5's: the prompt opens it, every text is trimmed, and each
# answer behind the last question has the marks.  With it
.equ DTB_KEEPS, 2                   // every earlier answer has them,
.equ DTB_MERGES, 3                  // Unsloth's: an empty system text is none, a second one is joined
# to the first and any later one left out, and
.equ DTB_SAYS, 4                    // Qwen3.8's: the system turn begins with how much effort is
# asked for, and marks in the text of an answer are letters; with
# DTB_MERGES all the first system texts are joined, but the empty ones
.equ DTB_JSON, 7                    // what is no text in a call stands there as JSON
.equ DTB_SMOL, 11                   // SmolLM3's form, with DTB_THINK
.equ DTB_GRANITE, 12                // Granite's: with it bits 1 to 3 are the number of its system
.equ DGB_TEXT, 1                    // text (dc_gtexts, 0 = none), and
.equ DGB_BLANK, 4                   // a blank, no line feed, stands behind a turn
.equ DGB_EMPTY, 7                   // an empty system text is none
.equ DGB_TAGS, 8                    // asked to reason, it ends the system text with dc_gthink, and
.equ DGB_HEADS, 9                   // the answer has <think> and <response>, or two headings
.equ DTB_ALWAYS, 13                 // the template opens the reasoning, whatever is asked
.equ DTB_BARE, 14                   // Granite 4.2's form, with DTB_THINK; with DT_LLAMA3 as well that of DeepSeek-R1:
# with DTB_DATE the mark of an answer stands behind the question and the
# system texts are joined, with DTB_TODAY one behind it brings the mark once more
.equ DTB_TOOLS, 15                  // tools in a form of zztool.s; with that of Qwen2.5 and Qwen3
.equ DTB_TWICE, 3                   // with doubled braces in the text behind them, and
.equ DTB_OWN, 4                     // with another default system text than without tools
.equ DTB_CODER, 11                  // Qwen3-Coder's form of tools (zzcoder.s): the bit of DTB_SMOL, without DTB_THINK.
.equ DCB_WAY, 2                     // With it bits 2 and 3 are dh_way, DTB_OWN is as above, and
.equ DCB_HELP, 7                    // the default system text does not name Qwen
.equ DT_SMOL, 2                     // (dnc_tpl of the three)
.equ DT_GRANITE, 3
.equ DT_BARE, 4
.equ DT_DEEP, 5
.equ DT_MISTRAL, 6                  // Mistral's form (zzmist.s): the bits of DT_LLAMA3 and DTB_SMOL
.equ DT_PLAIN, 7                    // a form of zzplain.s
.equ DT_JINJA, 8                    // none of these: the interpreter writes it (zzzjserve.s)
.equ DT_MOST, 1 << 16               // bytes of a template that the first table looks for
.equ DT_MUCH, 4096                  // the longest default system text that is left out more than once
.equ DC_MARK, 64                    // bytes of the longest mark in it
.equ DT_TRIES, 64                   // marks that are looked at for that text
.equ DT_LONG, 16                    // a default system text of so many is left out wherever it stands
.equ DC_SLOW, 1000                  // ms: a batch of a prompt that took longer is followed by a
.equ DC_FAST, 250                   // smaller one, and by a larger one when it took less
.equ DC_LEAST, 16
.equ DN_NONE, -2                    // no token of any file
.equ SP_BEGIN, 0                    // (dnc_part) nothing but white space yet
.equ SP_THINK, 1                    // in the reasoning (in_think 1 up to here)
.equ SP_BEHIND, 2                   // behind it
.equ SP_TEXT, 3                     // in the answer proper, which has a mark at its end
.equ SP_PLAIN, 4                    // in one that has none: take_token does all
.equ BUF_BIG, 16 << 20              // (as in chat.s)
.equ STOP_N, 4                      // (as in chat.s)

.section zvars,"aw",@nobits
.balign 8
dnc_vars:
dnc_on:
    .skip 8                         // 1: this server runs
dnc_tpl:
    .skip 8                         // the form of the prompt
dnc_think:
    .skip 8                         // 1: with Qwen3's reasoning
dnc_date:
    .skip 8                         // Llama 3: 1 the dates, 2 with that of today; 3 Granite, 4 SmolLM3, 5 Mistral
dnc_bos:
    .skip 8                         // the token before a prompt, -1 = none
dnc_eh:
    .skip 8                         // <|end_header_id|>
dnc_sys:
    .skip 8                         // the system text of the template, 0 = none
dnc_pend:
    .skip 8                         // the token of the answer the model has not read, -1 = none
dnc_cur:
    .skip 8                         // the place in use
dnc_nsl:
    .skip 8                         // places
dnc_clock:
    .skip 8
dnc_port:
    .skip 8
dnc_blank:
    .skip 8                         // Qwen3: 1 = reasoning of white space alone is none
dnc_some:
    .skip 8                         // dc_hist: the answer in work has reasoning
dnc_types:
    .skip 8                         // the kinds of the tokens (i32), 0 = not in the file
dnc_plain:
    .skip 8                         // 1: no closed reasoning in the prompt (DTB_PLAIN), 2: DTB_ALWAYS
dnc_holds:
    .skip 8                         // 1: DTB_HOLDS
dnc_closed:
    .skip 8                         // 1: DTB_CLOSED
dnc_opened:
    .skip 8                         // 1: DTB_OPENED
dnc_keeps:
    .skip 8                         // 1: DTB_KEEPS
dnc_merges:
    .skip 8                         // 1: DTB_MERGES
dnc_says:
    .skip 8                         // 1: DTB_SAYS
dnc_sysn:
    .skip 8                         // the length of dnc_sys, from dc_sysmarks on
dnc_why:
    .skip 8                         // what is wrong with the request, for the command decide; 0: its prompt is too long
dnc_cli:
    .skip 8                         // 1: the command decide: one place, and nothing is said of it
dnc_eos:
    .skip 8                         // 1: eos_token has to be the mark that ends a message
dnc_gtext:
    .skip 8                         // Granite: the number of its system text, 0 = none
dnc_sep:
    .skip 8                         // what stands behind a turn of Granite's
dnc_empty:
    .skip 8                         // 1: an empty system text is none there
dnc_marks:
    .skip 8                         // Granite 3.2 and 3.3: 1 DGB_TAGS, 2 DGB_HEADS
dnc_part:
    .skip 8                         // where the answer is: SP_*
dnc_nheld:
    .skip 8                         // bytes of it that may be the beginning of a mark,
dnc_held:
    .skip 32                        // and these
dh_form:
    .skip 8                         // tools (zztool.s): 1 the form of Qwen2.5 and Qwen3, 2 Granite 4's, 3 Qwen3.5's,
# 4 Granite 4.2's, 5 Qwen3-Coder's, 6 Llama 3's, 7 to 9 Mistral's, 10 MiMo's, 11 MiniCPM5's, 0 none
dh_way:
    .skip 8                         // Qwen3-Coder's: what of a schema is shown, and how (zzcoder.s)
dh_help:
    .skip 8                         // 1: DCB_HELP
dh_twice:
    .skip 8                         // 1: DTB_TWICE
dh_own:
    .skip 8                         // 1: DTB_OWN: a request with tools must have a system text
dh_tc:
    .skip 8                         // the tokens <tool_call> and </tool_call>
dh_etc:
    .skip 8
dh_tools:
    .skip 8                         // the first tool of the request, or 0
dh_one:
    .skip 8                         // 1: one call at most
dh_json:
    .skip 8                         // 1: DTB_JSON
dh_some:
    .skip 8                         // the answer in work has a text before its calls
dh_first:
    .skip 8                         // the message whose turn no template opens when a tool gave it, or 0
dh_t:
    .skip 10*16                     // the fixed texts: address and length
l3_on:
    .skip 8                         // Llama 3's calls (zzllama.s), 1: the answer may be one, 2: it has begun and is none
l3_held:
    .skip 8                         // 1: the call in work began with a brace, not with the mark
mi_bits:
    .skip 8                         // Mistral's (zzmist.s): the row of the template,
mi_said:
    .skip 8                         // its default system text, or 0,
mi_sys:
    .skip 8                         // the tokens [SYSTEM_PROMPT] and [/SYSTEM_PROMPT], -1 = none,
mi_esys:
    .skip 8
mi_bare:
    .skip 8                         // the message whose answer has no end, or 0,
mi_ago:
    .skip 8                         // and for dc_today: 1 the day before today
mt_kind:
    .skip 8                         // the tools of Mistral's (zzmtool.s): which of its forms,
mt_marks:
    .skip 8*8                       // the tokens of its marks, -1 = text,
mt_at:
    .skip 8                         // the message before which the tools stand, 0: behind the last,
mt_due:
    .skip 8                         // 1: they are still to be written,
mt_idn:
    .skip 8                         // 1: the call in work has an id of its own,
mt_idb:
    .skip 24                        // and this is it,
mt_made:
    .skip 8                         // calls of the array so far
dnc_slots:
    .skip (N_PARK+1)*DS_SIZE
    .skip 4096-(.-dnc_vars)         // a whole page, as zzdense.s has it

# The read-only data ends where these bytes put it.  GNU ld 2.46 (dl360p) and 2.47 begin .data and
# .bss at the places in a page that tests/place.txt records with 1,840 to 4,086 bytes here
# (measured with D155); 2,960 is the middle, so a text of zmsg may grow or shrink by 1,000 bytes.
# After a larger change run check-place with both.
.pushsection zmsg, "a", @progbits
    .skip 2960
.popsection

.section zcode,"ax",@progbits
.globl stop_first, tf_text, th_ends, fl_think, fl_done // chat.s
.globl dnc_why, dnc_nheld, dnc_on, dnc_serve, dnc_fibers, dnc_models, dnc_find, dnc_model, dnc_prompt, dnc_begin, dnc_next
.globl dh_form, dh_twice, dh_own, dh_tc, dh_etc, dh_tools, dh_one, dh_some, dh_t, dnc_types, dnc_sys, dnc_sysn, dnc_pend // zztool.s
.globl dh_way, dh_help, dc_markup, dc_role, dc_head, dc_gend, dc_close, dc_content, dc_calls, dc_trim, dc_trim35, dh_first, dh_json, dc_past, dc_t_think, dc_t_ethink // zztool.s
.globl dnc_tgt, dnc_take, dnc_first // gen.s
.globl mi_bits, mi_said, mi_sys, mi_esys, mi_bare, mi_ago, dnc_tpl, dnc_date, dnc_eos, dnc_eh, dc_today, dc_civil, dc_ready, dc_long // zzmist.s
.globl mt_made, mt_kind, mt_marks, mt_at, mt_due, mt_idn, mt_idb, dnc_think, dnc_plain // zzmtool.s, zzmist.s
.globl dc_bad, dc_valid, dc_e_tok, dc_markup, dnc_tpl, dnc_bos, dnc_opened, dc_ready, dc_long, dc_bare, dc_t_tr, dc_t_etr // zzplain.s
.globl dnc_types, dnc_plain, dnc_think, dc_role, dc_no, dc_noend, tk_put, tk_text, tk_add // zzzjserve.s
.globl l3_on, l3_held, dnc_valid, dnc_tok, dnc_keep, dnc_named, dnc_decide, dnc_bos
# A program without the model (tests/serve_stub.s) links this file too, and never turns it on.
.weak dn_v, dn_lt, dn_dim, dn_ctx, dn_past, dn_lg, dn_arch, dn_batch, dn_last, dn_init, dn_whole
.weak dn_first, dn_tokid, dn_ends, gn_end, gn_nend, em_on, em_name, em_j1, em_j2, em_je1, em_je2
.weak dn_params, dn_fd, read_text, dl_n, dl_room, dl_place, dl_keep, dl_legal
.weak batch_n, find_kv, tok_find, tok_n, dm_kbos, dm_keos, jc_tok, tg_tok

dc_ktpl:
    .asciz "tokenizer.chat_template"
dc_ktypes:
    .asciz "tokenizer.ggml.token_type"
dc_t_im:
    .asciz "<|im_start|>"
dc_t_sh:
    .asciz "<|start_header_id|>"
dc_t_eh:
    .asciz "<|end_header_id|>"
dc_t_eot:
    .asciz "<|eot_id|>"
dc_t_think:
    .asciz "<think>"
dc_t_ethink:
    .asciz "</think>"
dc_t_sys:
    .asciz "<|im_start|>system"
dc_t_ime:
    .asciz "<|im_end|>"
dc_t_tr:
    .asciz "<tool_response>"
dc_t_etr:
    .asciz "</tool_response>"
dc_t_none:
    .asciz "none"
dc_t_sor:
    .asciz "<|start_of_role|>"
dc_t_eor:
    .asciz "<|end_of_role|>"
dc_t_eotx:
    .asciz "<|end_of_text|>"
dc_t_user:
    .asciz "<｜User｜>"               // DeepSeek-R1's
dc_t_asst:
    .asciz "<｜Assistant｜>"
dc_t_eos:
    .asciz "<｜end▁of▁sentence｜>"
dc_t_yes:
    .asciz "/think"                 // in a system text of SmolLM3's
dc_t_no:
    .asciz "/no_think"
dc_t_over:
    .asciz "/system_override"
dc_t_low:
    .asciz "\n\n{reasoning effort: low}" // Granite 4.2's
dc_t_xhigh:
    .ascii "Reasoning effort is set to xhigh. Please think carefully through the task, validate key assumptions, consider " // Qwen3.8's
    .asciz "plausible alternatives, and prioritize correctness, consistency, and clarity in the final answer."
dc_t_brief:
    .ascii "Reasoning effort is set to low. Keep your thinking brief and focused, moving directly to the conclusion without "
    .asciz "unnecessary elaboration."
dc_t_medium:
    .asciz "medium"
.balign 8
dt_known:
.include "zztpl.inc"
.balign 4
dt_kend:
dc_s1:
    .asciz "inferasm: serve: "
dc_s2:
    .asciz " conversations are kept, of up to "
dc_s3:
    .asciz " tokens and "
dc_s4:
    .asciz " MiB each (-c)\n"
dc_role0:
    .asciz "system"
dc_role1:
    .asciz "user"
dc_role2:
    .asciz "assistant"
dc_role3:
    .asciz "developer"
dc_role4:
    .asciz "tool"
dc_nl:
    .asciz "\n"
dc_nl2:
    .asciz "\n\n"
dc_date1:
    .asciz "\n\nCutting Knowledge Date: December 2023\nToday Date: "
dc_date2:
    .asciz "26 Jul 2024"
dc_months:
    .ascii "JanFebMarAprMayJunJulAugSepOctNovDec"
dc_longm:
    .asciz "January"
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
dc_blank:
    .asciz " "
# The system texts of Granite's templates, each in two parts: before the date, and behind it
# (nothing there: no date).
dc_gtexts:
    .asciz "Knowledge Cutoff Date: April 2024. You are Granite, developed by IBM. You are a helpful AI assistant."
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
dc_gthink:
    .ascii "\nRespond to every user query in a comprehensive and detailed way. You can write down your thoughts and reasoning process before responding."
    .ascii " In the thought process, engage in a comprehensive cycle of analysis, summarization, exploration, reassessment, reflection, backtracing, and iteration to develop well-considered thinking process."
    .ascii " In the response section, based on various attempts, explorations, and reflections from the thoughts section, systematically present the final solution that you deem correct."
    .asciz " The response should summarize the thought process. Write your thoughts "
dc_gtags:
    .asciz "between <think></think> and write your response between <response></response> for each user query."
dc_gheads:
    .asciz "after 'Here is my thought process:' and write your response after 'Here is my response:' for each user query."
sp_tags:
    .asciz "<think>"                // (SP_* each: a list that an empty text ends)
    .byte 0
    .asciz "</think>"
    .byte 0
    .asciz "<response>"
    .byte 0
    .asciz "</response>"
    .byte 0
sp_heads:
    .asciz "Here is my thought process:"
    .asciz "Here's my thought process:"
    .byte 0
    .asciz "Here is my response:"
    .asciz "Here's my response:"
    .byte 0
    .byte 0
    .byte 0
dc_kthink:
    .asciz "thinking"
# SmolLM3's system turn, and its two texts for a conversation without one.
dc_sm1:
    .asciz "## Metadata\n\nKnowledge Cutoff Date: June 2025\nToday Date: "
dc_sm2:
    .asciz "\nReasoning Mode: "
dc_sm3:
    .asciz "\n\n## Custom Instructions\n\n"
dc_sm4:
    .asciz "You are a helpful AI assistant named SmolLM, trained by Hugging Face."
dc_sm5:
    .ascii " Your role as an assistant involves thoroughly exploring questions through a systematic thinking process before providing the final precise and accurate solutions."
    .ascii " This requires engaging in a comprehensive cycle of analysis, summarizing, exploration, reassessment, reflection, backtracking, and iteration to develop well-considered thinking process."
    .asciz " Please structure your response into two main sections: Thought and Solution using the specified format: "
dc_sm6:
    .asciz " Thought section "
dc_sm7:
    .ascii " Solution section. In the Thought section, detail your reasoning process in steps."
    .ascii " Each step should include detailed considerations such as analysing questions, summarizing relevant findings, brainstorming new ideas, verifying the accuracy of the current steps, refining any errors, and revisiting previous steps."
    .ascii " In the Solution section, based on various attempts, explorations, and reflections from the Thought section, systematically present the final solution that you deem correct."
    .asciz " The Solution section should be logical, accurate, and concise and detail necessary steps needed to reach the conclusion."
dc_jm:
    .asciz ",\"model\":\""
.equ DC_JSKIP, 23                   // ,"model":"qwen4-35b-a3b in lit22, lit36 and lit40
    NAMED dc_e_none, "inferasm: serve: the model file has no chat template (docs/usage.md, With another model)\n"
    NAMED dc_e_tpl, "inferasm: serve: the chat template of the model file is none of those the server knows (docs/usage.md, With another model)\n"
    NAMED dc_e_tok, "inferasm: serve: the vocabulary has no token for a mark of the chat template\n"
    NAMED dc_e_voc, "inferasm: serve: the tokenizer of the model file has more tokens than the model has rows for\n"
    NAMED dc_e_keep, "inferasm: serve: conversations with a model of this architecture are not written to a file (-k)\n"
    NAMED dc_e_pool, "inferasm: decide: the model of the file is one for embeddings (pooling_type), which gives no answers\n"
    NAMED dc_e_ctx, "inferasm: serve: the context_length of the model is below 2\n"
dc_m_tools:
    .asciz "tools are not built for the chat template of this model"
dc_m_own:
    .asciz "with the chat template of this model a request with tools must begin with a system message"
dc_m_first:
    .asciz "with the chat template of this model a request with tools must have a message behind its system message"
dc_m_none:
    .asciz "messages must have at least one message"
dc_m_empty:
    .asciz "the chat template of this model writes nothing for these messages"
dc_m_role:
    .asciz "every message must be an object with the role system, user, assistant or, where the model has tools, tool"
dc_m_long:
    .asciz "the prompt does not fit the context of this engine\",\"code\":\"context_length_exceeded"

# ---- the start ----

# From em_serve (zzdense.s), behind dn_params: rbp = the arguments.  Does not return.
.balign 4
dnc_serve:
    PUSH x30
    adrp t1, keep_path
    ldr t0, [t1, :lo12:keep_path]
    cmp t0, #0
    LA rsi, dc_e_keep
    b.eq 199f
    POP x30
    b die
199:
    ldr rsi, [rbp, #16]             // (checked in main.s)
    bl parse_u64
    adrp t0, dnc_port
    str rax, [t0, :lo12:dnc_port]
    bl dc_start
    movz t0w, #0xcccd               // 0.8, 0.95, 0.05 and 40: what llama.cpp takes
    movk t0w, #0x3f4c, lsl #16
    adrp t1, def_temp
    str t0w, [t1, :lo12:def_temp]
    movz t0w, #0x3333               // when a request says nothing
    movk t0w, #0x3f73, lsl #16
    adrp t1, def_top_p
    str t0w, [t1, :lo12:def_top_p]
    movz t0w, #0xcccd
    movk t0w, #0x3d4c, lsl #16
    adrp t1, def_min_p
    str t0w, [t1, :lo12:def_min_p]
    mov t0w, #40
    adrp t1, def_top_k
    str t0w, [t1, :lo12:def_top_k]
    adrp t0, dnc_port
    ldr rdi, [t0, :lo12:dnc_port]
    POP x30
    b serve

# `inferasm decide <request file> <files...>`, from dn_check (zzdense.s): rbp = the arguments.
# The answer of POST /v1/systemone to the document of the file, on stdout, as sy_cmd (zzsys.s)
# has it for the big model.  Does not return.
dnc_decide:
    PUSH x30
    ldr t0, [rbp, #16]
    PUSH t0
    sub sp, sp, #16
    bl dn_params
    adrp t1, dn_v+V_POOL*8
    ldr t0, [t1, :lo12:dn_v+V_POOL*8]
    cmp t0, #0
    LA rsi, dc_e_pool
    b.eq 199f
    POP x30
    b die
199:
    mov t0, #-1                     // no layers are written (dn_dump)
    adrp t1, dn_fd
    str t0, [t1, :lo12:dn_fd]
    mov t0, #1
    adrp t1, dnc_cli
    str t0, [t1, :lo12:dnc_cli]
    bl dc_start
    mov eax, #0
    adrp t0, feed_hook              // no client that could leave, and no request to save
    str rax, [t0, :lo12:feed_hook]
    adrp t0, req_dir
    str rax, [t0, :lo12:req_dir]
    add sp, sp, #16
    POP rdi
    bl read_text
    mov r12, rax
    mov rsi, rax
    bl js_valid
    cmp eax, #1
    LA rsi, sy_m_file
    b.eq 199f
    POP x30
    b die
199:
    mov rsi, r12
    bl js_ws
    mov rdi, rsi
    mov esi, #1
    bl sy_complete
    POP x30
    b exit_ok

# What both begin with, behind dn_params: the template, the model, its marks and the places.
# Clobbers every register but rsp.
dc_start:
    PUSH x30
    bl dc_template
    adrp t0, dn_v+V_CTX*8
    ldr rax, [t0, :lo12:dn_v+V_CTX*8]
    mov ecx, #DC_CTX
    cmp rax, #0
    csel rax, rcx, rax, eq
    cmp rax, rcx
    csel rax, rcx, rax, hi
    cmp rax, #2
    LA rsi, dc_e_ctx
    b.hs 199f
    POP x30
    b die
199:
    adrp t0, dn_ctx
    str rax, [t0, :lo12:dn_ctx]
    sub rax, rax, #1                // zserve.s: so many tokens surely fit, those of the
    adrp t0, dnc_sys                // template's own system text aside
    ldr rsi, [t0, :lo12:dnc_sys]
    mov edx, #0
    cbz rsi, 1f
    bl cstr_len
1:  mov ecx, #1
    subs rax, rax, rdx
    csel rax, rcx, rax, le
    adrp t1, dh_form                // Qwen3-Coder's list has a key twice, and repr() makes four bytes of one:
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #5
    b.ne 2f                         // at most four of the prompt for each that is counted there
    lsr rax, rax, #2
    cmp rax, #0
    csel rax, rcx, rax, eq
2:  adrp t1, dh_form                // (MiniCPM5's calls have repr(), too)
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #11
    b.ne 3f
    lsr rax, rax, #2
    cmp rax, #0
    csel rax, rcx, rax, eq
3:  adrp t0, sv_most
    str rax, [t0, :lo12:sv_most]
    bl dn_whole
    bl dn_init
    bl dn_ends
    LA t0, tok_n                    // a token without a row would end the server at the request
    ldr rax, [t0]
    adrp t1, dn_dim+DM_V*8          // that has it; a row without a token is never chosen
    ldr t0, [t1, :lo12:dn_dim+DM_V*8]
    cmp rax, t0
    LA rsi, dc_e_voc
    b.ls 199f
    POP x30
    b die
199:
    adrp t0, n_vocab
    str rax, [t0, :lo12:n_vocab]
    mov t0, #1                      // a pass computes no logits: dn_last does, for one token
    adrp t1, em_on
    str t0, [t1, :lo12:em_on]
    mov t0, #1
    adrp t1, dnc_on
    str t0, [t1, :lo12:dnc_on]
    bl chat_init
    bl dc_tokens
    bl dc_kinds
    bl dc_sysmarks
    bl dh_start
    b dc_places

# ---- the form of the template ----

# The form of the prompt, from the table of the templates that are known (src/zztpl.inc) ->
# dnc_tpl, dnc_think, dnc_blank, dnc_plain, dnc_date, dnc_eos, dnc_sys, dnc_bos.  Ends the program
# when the template of the file is not among them.  Clobbers every register but rbp and rsp.
dc_template:
    PUSH x30
    LA rsi, dc_ktpl
    bl find_kv
    cmp rax, #0
    LA rsi, dc_e_none
    b.ne 199f
    POP x30
    b die
199:
    ldr t0w, [rax, #K_TYPE]
    cmp t0w, #8
    b.eq 199f
    POP x30
    b .Ldt_bad
199:
    ldr rax, [rax, #K_VAL]
    ldr r13, [rax]
    cmp r13, #65536
    b.ls 199f
    POP x30
    b pl_known
199:
    add r12, rax, #8                // the template: r12 .. r13
    add r13, r13, r12
    bl dc_default                   // r14 .. rbx = its default system text, r15 = the quote around it
    bl mi_default                   // (Mistral's: r12 .. r13 without it)
    movz r8, #0x2325                // the hash: FNV-1a, with a byte 1 for that text
    movk r8, #0x8422, lsl #16
    movk r8, #0x9ce4, lsl #32
    movk r8, #0xcbf2, lsl #48
    movz r9, #0x1b3
    movk r9, #0x100, lsl #32
    mov rsi, r12
    mov r11, r14
    mov r10d, #0                    // r10 = the bytes of the text when it is left out wherever it
                                    // stands: a long one that has no quote in it
    cbz r14, 1f
    mov rdi, rbx
    sub rdi, rdi, r14
    cmp rdi, #DT_LONG
    b.lo 1f
    cmp rdi, #4096
    b.hi 1f
    mov rcx, r14
11: ldrb t0w, [rcx]
    cmp t0w, #'"'
    b.eq 1f
    ldrb t0w, [rcx]
    cmp t0w, #'\''
    b.eq 1f
    add rcx, rcx, #1
    cmp rcx, rbx
    b.lo 11b
    mov r10, rdi
1:  cmp rsi, r11                    // r11 = where it stands, until it is behind
    b.eq 3f
    cbz r10, 4f
    mov rax, r13
    sub rax, rax, rsi
    cmp rax, r10
    b.lo 4f
    mov ecx, #0
2:  ldrb t0w, [rsi, rcx]
    bfi rax, t0, #0, #8
    uxtb t0w, eax
    ldrb t1w, [r14, rcx]
    cmp t0w, t1w
    b.ne 4f
    add rcx, rcx, #1
    cmp rcx, r10
    b.lo 2b
3:  mov r11d, #0                    // behind the text (which may be empty)
    mov rax, rbx
    sub rax, rax, r14
    add rsi, rsi, rax
    mov eax, #1
    b 5f
4:  cmp rsi, r13
    b.hs 6f
    ldrb eax, [rsi]
    add rsi, rsi, #1
5:  eor r8, r8, rax
    mul r8, r8, r9
    b 1b
6:  LA rsi, dt_known
    LA rdx, dt_kend
7:  cmp rsi, rdx
    b.lo 199f                       // (zzplain.s)
    POP x30
    b pl_known
199:
    ldr rax, [rsi]
    uxth ecx, eax                   // what is known of it
    eor rax, rax, r8
    add rsi, rsi, #8
    lsr rax, rax, #16
    cmp rax, #0
    b.ne 7b
    tbnz ecx, #12, 10f
    mov eax, ecx
    mov t0w, #(DT_LLAMA3 | 1 << DTB_SMOL)
    and eax, eax, t0w
    cmp eax, #(DT_LLAMA3 | 1 << DTB_SMOL)
    b.eq 12f
    and eax, eax, #DT_LLAMA3
    adrp t0, dnc_tpl
    str rax, [t0, :lo12:dnc_tpl]
    tbz ecx, #11, 71f
    tbz ecx, #1, 11f
    mov t0, #DT_SMOL
    adrp t1, dnc_tpl
    str t0, [t1, :lo12:dnc_tpl]
    mov t0, #4
    adrp t1, dnc_date
    str t0, [t1, :lo12:dnc_date]
71: tbz ecx, #14, 73f
    mov t0, #DT_BARE
    adrp t1, dnc_tpl
    str t0, [t1, :lo12:dnc_tpl]
    tbz ecx, #0, 73f
    mov t0, #DT_DEEP                // (dnc_date: 0 to 2, its DTB_DATE and DTB_TODAY)
    adrp t1, dnc_tpl
    str t0, [t1, :lo12:dnc_tpl]
73: ubfx t0w, ecx, #DTB_ALWAYS, #1
    cmp wzr, t0w
    adrp t1, dnc_plain
    ldr t0, [t1, :lo12:dnc_plain]
    cinc t0, t0, lo
    adrp t2, dnc_plain
    str t0, [t2, :lo12:dnc_plain]
    ubfx t0w, ecx, #DTB_ALWAYS, #1
    cmp wzr, t0w
    adrp t1, dnc_plain
    ldr t0, [t1, :lo12:dnc_plain]
    cinc t0, t0, lo
    adrp t2, dnc_plain
    str t0, [t2, :lo12:dnc_plain]
    ubfx t0w, ecx, #DTB_THINK, #1
    cmp wzr, t0w
    adrp t1, dnc_think
    ldr t0, [t1, :lo12:dnc_think]
    cinc t0, t0, lo
    adrp t2, dnc_think
    str t0, [t2, :lo12:dnc_think]
    ubfx t0w, ecx, #DTB_BLANK, #1
    cmp wzr, t0w
    adrp t1, dnc_blank
    ldr t0, [t1, :lo12:dnc_blank]
    cinc t0, t0, lo
    adrp t2, dnc_blank
    str t0, [t2, :lo12:dnc_blank]
    ubfx t0w, ecx, #DTB_PLAIN, #1
    cmp wzr, t0w
    adrp t1, dnc_plain
    ldr t0, [t1, :lo12:dnc_plain]
    cinc t0, t0, lo
    adrp t2, dnc_plain
    str t0, [t2, :lo12:dnc_plain]
    ubfx t0w, ecx, #DTB_EOS, #1
    cmp wzr, t0w
    adrp t1, dnc_eos
    ldr t0, [t1, :lo12:dnc_eos]
    cinc t0, t0, lo
    adrp t2, dnc_eos
    str t0, [t2, :lo12:dnc_eos]
    ubfx t0w, ecx, #DTB_HOLDS, #1
    cmp wzr, t0w
    adrp t1, dnc_holds
    ldr t0, [t1, :lo12:dnc_holds]
    cinc t0, t0, lo
    adrp t2, dnc_holds
    str t0, [t2, :lo12:dnc_holds]
    ubfx t0w, ecx, #DTB_CLOSED, #1
    cmp wzr, t0w
    adrp t1, dnc_closed
    ldr t0, [t1, :lo12:dnc_closed]
    cinc t0, t0, lo
    adrp t2, dnc_closed
    str t0, [t2, :lo12:dnc_closed]
    tbz ecx, #10, 75f
    mov eax, #0
    adrp t0, dnc_blank              // (these bits say something else here)
    str rax, [t0, :lo12:dnc_blank]
    adrp t0, dnc_plain
    str rax, [t0, :lo12:dnc_plain]
    add eax, eax, #1
    adrp t0, dnc_opened
    str rax, [t0, :lo12:dnc_opened]
    ubfx t0w, ecx, #DTB_KEEPS, #1
    cmp wzr, t0w
    adrp t1, dnc_keeps
    ldr t0, [t1, :lo12:dnc_keeps]
    cinc t0, t0, lo
    adrp t2, dnc_keeps
    str t0, [t2, :lo12:dnc_keeps]
    ubfx t0w, ecx, #DTB_MERGES, #1
    cmp wzr, t0w
    adrp t1, dnc_merges
    ldr t0, [t1, :lo12:dnc_merges]
    cinc t0, t0, lo
    adrp t2, dnc_merges
    str t0, [t2, :lo12:dnc_merges]
    ubfx t0w, ecx, #DTB_SAYS, #1
    cmp wzr, t0w
    adrp t1, dnc_says
    ldr t0, [t1, :lo12:dnc_says]
    cinc t0, t0, lo
    adrp t2, dnc_says
    str t0, [t2, :lo12:dnc_says]
    ubfx t0w, ecx, #DTB_JSON, #1
    cmp wzr, t0w
    adrp t1, dh_json
    ldr t0, [t1, :lo12:dh_json]
    cinc t0, t0, lo
    adrp t2, dh_json
    str t0, [t2, :lo12:dh_json]
    tbz ecx, #15, 72f
    mov t0, #3
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
    b 72f
75: tbnz ecx, #0, 74f
    tbz ecx, #15, 74f
    mov t0, #4
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_BARE
    b.eq 72f
    mov t0, #1
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
    ubfx t0w, ecx, #DTB_TWICE, #1
    cmp wzr, t0w
    adrp t1, dh_twice
    ldr t0, [t1, :lo12:dh_twice]
    cinc t0, t0, lo
    adrp t2, dh_twice
    str t0, [t2, :lo12:dh_twice]
    ubfx t0w, ecx, #DTB_OWN, #1
    cmp wzr, t0w
    adrp t1, dh_own
    ldr t0, [t1, :lo12:dh_own]
    cinc t0, t0, lo
    adrp t2, dh_own
    str t0, [t2, :lo12:dh_own]
    b 72f
74:
                                    // Llama 3's (the others that come here have no tools)
    tbz ecx, #15, 76f
    mov t0, #6
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
76: ubfx t0w, ecx, #DTB_DATE, #1
    cmp wzr, t0w
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cinc t0, t0, lo
    adrp t2, dnc_date
    str t0, [t2, :lo12:dnc_date]
    ubfx t0w, ecx, #DTB_TODAY, #1
    cmp wzr, t0w
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cinc t0, t0, lo
    adrp t2, dnc_date
    str t0, [t2, :lo12:dnc_date]
72: PUSH rcx
    cbz r14, 8f
    bl dc_said
8:  POP rcx
    ubfx t0w, ecx, #DTB_BOS, #1
    cmp wzr, t0w
    adrp t1, pl_own
    ldr t0, [t1, :lo12:pl_own]
    cinc t0, t0, lo
    adrp t2, pl_own
    str t0, [t2, :lo12:pl_own]
    POP x30
    b pl_first
12: bl mi_known                     // Mistral's (the other bits say something else here)
    b 72b
11: mov t0, #5                      // Qwen3-Coder's (the other bits say something else here)
    adrp t1, dh_form
    str t0, [t1, :lo12:dh_form]
    mov eax, ecx
    lsr eax, eax, #DCB_WAY
    and eax, eax, #3
    adrp t0, dh_way
    str rax, [t0, :lo12:dh_way]
    ubfx t0w, ecx, #DCB_HELP, #1
    cmp wzr, t0w
    adrp t1, dh_help
    ldr t0, [t1, :lo12:dh_help]
    cinc t0, t0, lo
    adrp t2, dh_help
    str t0, [t2, :lo12:dh_help]
    ubfx t0w, ecx, #DTB_OWN, #1
    cmp wzr, t0w
    adrp t1, dh_own
    ldr t0, [t1, :lo12:dh_own]
    cinc t0, t0, lo
    adrp t2, dh_own
    str t0, [t2, :lo12:dh_own]
    ubfx t0w, ecx, #DTB_EOS, #1
    cmp wzr, t0w
    adrp t1, dnc_eos
    ldr t0, [t1, :lo12:dnc_eos]
    cinc t0, t0, lo
    adrp t2, dnc_eos
    str t0, [t2, :lo12:dnc_eos]
    b 72b
10: mov t0, #DT_GRANITE             // (the other bits say something else here)
    adrp t1, dnc_tpl
    str t0, [t1, :lo12:dnc_tpl]
    mov t0, #3
    adrp t1, dnc_date
    str t0, [t1, :lo12:dnc_date]
    mov eax, ecx
    lsr eax, eax, #DGB_TEXT
    and eax, eax, #7
    adrp t0, dnc_gtext
    str rax, [t0, :lo12:dnc_gtext]
    LA rax, dc_nl
    LA rdx, dc_blank
    ubfx t0w, ecx, #DGB_BLANK, #1
    cmp wzr, t0w
    csel rax, rdx, rax, lo
    adrp t0, dnc_sep
    str rax, [t0, :lo12:dnc_sep]
    ubfx t0w, ecx, #DGB_EMPTY, #1
    cmp wzr, t0w
    adrp t1, dnc_empty
    ldr t0, [t1, :lo12:dnc_empty]
    cinc t0, t0, lo
    adrp t2, dnc_empty
    str t0, [t2, :lo12:dnc_empty]
    mov eax, ecx
    lsr eax, eax, #DGB_TAGS
    and eax, eax, #3
    adrp t0, dnc_marks
    str rax, [t0, :lo12:dnc_marks]
    mov eax, ecx
    lsr eax, eax, #DTB_TOOLS
    add eax, eax, eax
    adrp t0, dh_form                // 2 or 0
    str rax, [t0, :lo12:dh_form]
    ubfx t0w, ecx, #DTB_EOS, #1
    cmp wzr, t0w
    adrp t1, dnc_eos
    ldr t0, [t1, :lo12:dnc_eos]
    cinc t0, t0, lo
    adrp t2, dnc_eos
    str t0, [t2, :lo12:dnc_eos]
    b 72b
# A file whose chat template is not known.  Does not return.
dc_bad:
.Ldt_bad:
    LA rsi, dc_e_tpl
    b die

# The default system text of the template r12 .. r13: what stands between <|im_start|>system and
# its line feed and the next <|im_end|>, all in one literal, or outside of every tag.  Fine-tuned
# models change it more than anything else, so the hash leaves it out.  That is safe since all
# before it is in the hash: whether a literal is open there is the same as in the template that
# was compared, and the text does not end it.  The same as default() of tools/chat_templates.py.
# -> r14 .. rbx = the text, r14 = 0 without one; r15 = the quote before the mark, or 0.  Clobbers
# rax, rcx, rdx, rsi, rdi, r8, r9.
dc_default:
    PUSH x30
    mov rbx, r12
    mov r9d, #DT_TRIES
1:  subs r9d, r9d, #1               // (each may look through the whole template)
    b.mi 9f
    mov rsi, rbx
    mov rdx, r13
    LA rdi, dc_t_sys
    bl mem_find
    cbz rax, 9f
    add rbx, rax, #1
    mov r15d, #0                    // the quote
    cmp rax, r12
    b.eq 2f
    ldrb ecx, [rax, #-1]
    cmp ecx, #'\''
    b.eq 11f
    cmp ecx, #'"'
    b.ne 2f
11: mov r15d, ecx
2:  add r14, rax, #18
    mov rcx, r13
    sub rcx, rcx, r14
    cmp rcx, #2
    b.lo 9f
    ldrb t0w, [r14]
    cmp t0w, #10
    b.eq 3f
    ldrh t0w, [r14]                 // \n
    mov t1w, #0x6e5c
    cmp t0w, t1w
    b.ne 1b
    add r14, r14, #1
3:  add r14, r14, #1
    mov rsi, r14
    mov rdx, r13
    LA rdi, dc_t_ime
    bl mem_find
    cbz rax, 9f
    mov rcx, r14
4:  cmp rcx, rax
    b.hs 8f
    ldrb edx, [rcx]
    cmp edx, #0xff                  // (in pbuf it marks a token)
    b.eq 1b
    cbz edx, 1b
    cmp edx, #13                    // (Jinja makes a line feed of it)
    b.eq 1b
    cbz r15d, 6f
    cmp edx, r15d
    b.eq 1b
    cmp edx, #'\\'
    b.ne 5f
    add rcx, rcx, #1
    ldrb edx, [rcx]                 // (at the most the < of the mark)
    cmp edx, #'n'
    b.eq 5f
    cmp edx, #'\\'
    b.eq 5f
    cmp edx, #'\''
    b.eq 5f
    cmp edx, #'"'
    b.ne 1b
5:  add rcx, rcx, #1
    b 4b
6:  cmp edx, #'\''
    b.eq 1b
    cmp edx, #'"'
    b.eq 1b
    cmp edx, #'\\'
    b.eq 1b
    cmp edx, #'{'
    b.eq 1b
    cmp edx, #'}'
    b.eq 1b
    b 5b
8:  mov rbx, rax
    POP x30
    ret
9:  mov r14d, #0
    POP x30
    ret

# The text r14 .. rbx without the escapes of a literal, r15 = its quote -> dnc_sys.  Clobbers all
# caller-saved registers.
dc_said:
    PUSH x30
    mov rdi, rbx
    sub rdi, rdi, r14
    add rdi, rdi, #1
    bl alloc
    adrp t0, dnc_sys
    str rax, [t0, :lo12:dnc_sys]
    mov rsi, r14
1:  cmp rsi, rbx
    b.hs 9f
    ldrb ecx, [rsi]
    add rsi, rsi, #1
    cmp ecx, #'\\'
    b.ne 2f
    cbz r15d, 2f
    ldrb ecx, [rsi]
    add rsi, rsi, #1
    cmp ecx, #'n'
    b.ne 2f
    mov ecx, #10
2:  strb ecx, [rax]
    add rax, rax, #1
    b 1b
9:  POP x30
    ret

# The marks in that text are tokens, as every mark a template writes: dnc_sys again, with byte 0xff
# and the id for each (pb_special), and dnc_sysn.  A mark of more than DC_MARK bytes, and every mark
# where the file does not say the kinds of its tokens, stays text.  Behind dc_kinds.  Clobbers all caller-saved
# registers, r13 and r14.
dc_sysmarks:
    PUSH x30
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.ne 199f
    POP x30
    b pl_tokens
199:
    b.ls 199f
    POP x30
    b jv_tokens
199:
    adrp t0, dnc_sys
    ldr rsi, [t0, :lo12:dnc_sys]
    cbz rsi, 1f
    bl cstr_len
    bl dc_markup
    adrp t0, dnc_sys
    str rax, [t0, :lo12:dnc_sys]
    adrp t0, dnc_sysn
    str rdx, [t0, :lo12:dnc_sysn]
1:  POP x30
    ret

# The same for the text of rdx bytes at rsi -> rax = the new one, rdx = its length.
# Clobbers all caller-saved registers.
dc_markup:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    mov r12, rsi
    add r13, r12, rdx               // r12 .. r13 = what is left
    add rdi, rdx, rdx, lsl #2
    add rdi, rdi, #1
    bl alloc
    mov rbx, rax                    // rbx = the new text, r14 = its end
    mov r14, rax
1:  cmp r12, r13
    b.hs 5f
    mov r15, r13                    // the longest mark that stands here
    sub r15, r15, r12
    mov eax, #DC_MARK
    cmp r15, rax
    csel r15, rax, r15, hi
2:  mov rsi, r12
    mov rdx, r15
    bl tok_find
    cmn rax, #1
    b.eq 3f
    adrp t0, dnc_types
    ldr rcx, [t0, :lo12:dnc_types]
    cbz rcx, 4f
    ldr ecx, [rcx, rax, lsl #2]     // 2, 3 or 4: unknown, control, defined by the user
    sub ecx, ecx, #2
    cmp ecx, #2
    b.hi 3f
    mov t0w, #0xff
    strb t0w, [r14]
    str eax, [r14, #1]
    add r14, r14, #5
    add r12, r12, r15
    b 1b
3:  subs r15, r15, #1
    b.ne 2b
4:  ldrb eax, [r12]
    strb eax, [r14]
    add r12, r12, #1
    add r14, r14, #1
    b 1b
5:  mov rax, rbx
    mov rdx, r14
    sub rdx, rdx, rbx
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The tokens of the template's marks.  chat_init has looked up those of ChatML.  id_im_start
# begins a message and id_im_end ends it, and an answer, in every form.
# Clobbers all caller-saved registers.
dc_tokens:
    PUSH x30
    mov eax, #-1                    // nothing opens a tool call, but in a request with tools
    LA t0, id_tc
    swpal eax, eax, [t0]
    adrp t0, dh_tc
    str rax, [t0, :lo12:dh_tc]
    mov eax, #-1
    LA t0, id_etc
    swpal eax, eax, [t0]
    adrp t0, dh_etc
    str rax, [t0, :lo12:dh_etc]
    adrp t1, dnc_tpl                // (pl_tokens, jv_tokens)
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.hs 3f
    PUSH rbx
    PUSH r12
    LA rsi, dc_t_sh
    LA rbx, dc_t_eh
    LA r12, dc_t_eot
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_LLAMA3
    b.eq 10f
    LA rsi, dc_t_sor
    LA rbx, dc_t_eor
    LA r12, dc_t_eotx
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_GRANITE
    b.eq 10f
    LA rsi, dc_t_user               // (dnc_eh is the mark of an answer here)
    LA rbx, dc_t_asst
    LA r12, dc_t_eos
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_DEEP
    b.eq 10f
    LA rsi, mi_t_inst               // (and that of a question's end, behind which the answer begins, here)
    LA rbx, mi_t_einst
    LA r12, mi_t_eos
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_MISTRAL
    b.eq 10f
    POP r12
    POP rbx
    b 1f
10: bl .Ldc_find
    adrp t0, id_im_start
    str eax, [t0, :lo12:id_im_start]
    mov rsi, rbx
    bl .Ldc_find
    mov rsi, r12
    POP r12
    POP rbx
    cmn rax, #1
    b.ne 199f
    POP x30
    b 9f
199:
    adrp t0, dnc_eh
    str rax, [t0, :lo12:dnc_eh]
    bl .Ldc_find
    adrp t0, id_im_end
    str eax, [t0, :lo12:id_im_end]
    adrp t1, dnc_tpl                // into the list of what ends an answer, by which dnc_next and the
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_DEEP
    b.lo 1f                         // grammars go (dm_ends has the marks of the other forms)
    bl mi_tokens
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
    cmp rcx, #DN_NEND
    b.hs 1f
    LA rdx, gn_end
    str eax, [rdx, rcx, lsl #2]
    adrp t1, gn_nend
    ldr t0, [t1, :lo12:gn_nend]
    add t0, t0, #1
    adrp t2, gn_nend
    str t0, [t2, :lo12:gn_nend]
1:  adrp t1, id_im_start
    ldr t0w, [t1, :lo12:id_im_start]
    cmn t0w, #1
    b.ne 199f
    POP x30
    b 9f
199:
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    cmn eax, #1
    b.ne 199f
    POP x30
    b 9f
199:
    adrp t1, dnc_eos
    ldr t0, [t1, :lo12:dnc_eos]
    cbz t0, 11f
    PUSH rax
    LA rsi, dm_keos
    bl dn_tokid
    POP rcx
    cmp rax, rcx
    b.eq 199f
    POP x30
    b .Ldt_bad
199:
11: adrp t1, dnc_think
    ldr t0, [t1, :lo12:dnc_think]
    cbz t0, 2f
    adrp t1, id_think
    ldr t0w, [t1, :lo12:id_think]
    cmn t0w, #1
    b.ne 199f
    POP x30
    b 9f
199:
    adrp t1, id_ethink
    ldr t0w, [t1, :lo12:id_ethink]
    cmn t0w, #1
    b.ne 199f
    POP x30
    b 9f
199:
    POP x30
    ret
2:  mov t0w, #-1
    adrp t1, id_think
    str t0w, [t1, :lo12:id_think]
    adrp t1, dnc_marks
    ldr t0, [t1, :lo12:dnc_marks]
    cbz t0, 21f
    mov t0w, #-2                    // (what dnc_next gives take_token to leave out)
    adrp t1, id_think
    str t0w, [t1, :lo12:id_think]
21: mov t0w, #-1
    adrp t1, id_ethink
    str t0w, [t1, :lo12:id_ethink]
3:  POP x30
    ret
.Ldc_find:
    PUSH x30
    bl cstr_len
    POP x30
    b tok_find
# A vocabulary without a mark that the template needs.  Does not return.
dc_noend:
9:  LA rsi, dc_e_tok
    b die

# The kinds of the tokens in the file: 1 is text, 6 a byte, any other a mark -> dnc_types, for
# dnc_tok.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dc_kinds:
    PUSH x30
    LA rsi, dc_ktypes
    bl find_kv
    cbz rax, 9f
    ldr t0w, [rax, #K_TYPE]         // an array of i32
    cmp t0w, #9
    b.ne 9f
    ldr rax, [rax, #K_VAL]
    ldr t0w, [rax]
    cmp t0w, #5
    b.ne 9f
    LA t0, tok_n
    ldr rcx, [t0]
    ldr t0, [rax, #4]
    cmp t0, rcx
    b.ne 9f
    add rax, rax, #12
    adrp t0, dnc_types
    str rax, [t0, :lo12:dnc_types]
9:  POP x30
    ret

# The places for conversations: the first has the caches dn_init made.  Clobbers all
# caller-saved registers.
dc_places:
    PUSH rbx
    PUSH r12
    PUSH r13
    adrp t0, n_park
    ldr rax, [t0, :lo12:n_park]
    mov ecx, #DC_KEEP
    cmp rax, #0
    csel rax, rcx, rax, eq
    add rax, rax, #1
    adrp t1, dnc_cli                // (the command has no next request)
    ldr t0, [t1, :lo12:dnc_cli]
    cmp t0, #0
    mov ecx, #1
    csel rax, rcx, rax, ne
    adrp t0, dnc_nsl
    str rax, [t0, :lo12:dnc_nsl]
    LA rbx, dnc_slots
    adrp t0, dnc_cur
    str rbx, [t0, :lo12:dnc_cur]
    mov r12d, #0
1:  adrp t0, dn_v+V_NB*8
    ldr rdi, [t0, :lo12:dn_v+V_NB*8]
    lsl rdi, rdi, #4
    bl alloc
    str rax, [rbx]
    adrp t0, dn_ctx
    ldr rdi, [t0, :lo12:dn_ctx]
    lsl rdi, rdi, #2
    bl alloc
    str rax, [rbx, #DS_IDS]
    cbnz r12, 3f
    LA rsi, dn_lt                   // the first
    ldr rdi, [rbx]
    adrp t0, dn_v+V_NB*8
    ldr rcx, [t0, :lo12:dn_v+V_NB*8]
2:  ldr rax, [rsi, #(L_CK*8)]
    str rax, [rdi]
    ldr rax, [rsi, #(L_CV*8)]
    str rax, [rdi, #8]
    add rsi, rsi, #(1 << L_SHIFT)
    add rdi, rdi, #16
    subs rcx, rcx, #1
    b.ne 2b
    b 5f
3:  mov r13d, #0
4:  mov rdi, r13                    // (two for each block)
    lsr rdi, rdi, #1
    bl dl_room
    bl alloc
    ldr rcx, [rbx]
    str rax, [rcx, r13, lsl #3]
    add r13, r13, #1
    adrp t0, dn_v+V_NB*8
    ldr rax, [t0, :lo12:dn_v+V_NB*8]
    add rax, rax, rax
    cmp r13, rax
    b.lo 4b
5:  add rbx, rbx, #DS_SIZE
    add r12, r12, #1
    adrp t1, dnc_nsl
    ldr t0, [t1, :lo12:dnc_nsl]
    cmp r12, t0
    b.lo 1b
    adrp t1, dnc_cli
    ldr t0, [t1, :lo12:dnc_cli]
    cbnz t0, 6f
    LA rsi, dc_s1                   // what they may take of the memory: an address space that is
    bl dc_say                       // filled as conversations grow, and not given back
    mov rax, r12
    bl dc_sayn
    LA rsi, dc_s2
    bl dc_say
    adrp t0, dn_ctx
    ldr rax, [t0, :lo12:dn_ctx]
    bl dc_sayn
    LA rsi, dc_s3
    bl dc_say
    bl dl_place
    lsr rax, rax, #20
    bl dc_sayn
    LA rsi, dc_s4
    bl dc_say
6:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The text rsi, or the number rax, to stderr.  Clobber all caller-saved registers.
dc_sayn:
    PUSH x30
    sub sp, sp, #32
    mov rdi, sp
    bl fmt_u64
    strb wzr, [rdi]
    mov rsi, sp
    bl dc_say
    add sp, sp, #32
    POP x30
    ret
dc_say:
    PUSH x30
    bl cstr_len
    mov edi, #2
    SYSCALL SYS_write
    POP x30
    ret

# ---- where the other files come in ----

# In serve (http.s), in the place of its call of fb_init.
# Clobbers all caller-saved registers.
dnc_fibers:
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, fb_init
    ret

# In handle (http.s), in the place of the load of j_models: -> rsi = what is left to say.
# Clobbers rax, rcx, rdx, rdi, r8, r9.
dnc_models:
    PUSH x30
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cmp t0, #0
    LA rsi, j_models
    b.eq 1f
    LA rsi, em_j1
    bl rb_cstr
    bl em_name
    LA rsi, em_j2
1:  POP x30
    ret

# In chat_init, in the place of its call of tok_find: a token this server's vocabulary lacks
# has the number 0xffffffff, and the start goes on -> rax.
# Clobbers rcx, rdi, r8, r9, r10, r11.
dnc_find:
    PUSH x30
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, 199f
    POP x30
    b tok_find
199:
    bl tok_find
    mov eax, eax
    POP x30
    ret

# In sse_begin and chat_complete, in the place of rb_cstr: rsi = one of the literals that
# begin with the name of the big model.  Clobbers all caller-saved registers.
dnc_model:
    PUSH x30
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, 199f
    POP x30
    b rb_cstr
199:
    PUSH rsi
    LA rsi, dc_jm
    bl rb_cstr
    bl em_name
    POP rsi
    add rsi, rsi, #DC_JSKIP
    POP x30
    b rb_cstr

# In sy_complete (zzsys.s), in the place of rb_cstr: rsi = the beginning of the answer to a
# decision, which has the name of the big model as its first value.  Clobbers all caller-saved
# registers.
.equ DC_SNAME, 10                   // {"model":" of sy_r1,
.equ DC_SSKIP, DC_SNAME+13          // and with qwen4-35b-a3b
dnc_named:
    PUSH x30
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, 199f
    POP x30
    b rb_cstr
199:
    PUSH rsi
    mov edx, #DC_SNAME
    bl rb_mem
    bl em_name
    POP rsi
    add rsi, rsi, #DC_SSKIP
    POP x30
    b rb_cstr

# From sy_keep (zzsys.s), behind the answer to a question, rcx = where its text begins: its
# place goes back to where the text began.  The next prompt with this question goes on
# there and reads its text alone; one that shares less leaves the place as it is and takes
# another (dc_match): a free one, that of the question asked longest ago, and only when all
# hold conversations that of one.  Clobbers rax.
dnc_keep:
    adrp t0, dnc_cur
    ldr rax, [t0, :lo12:dnc_cur]
    str rcx, [rax, #DS_N]
    str rcx, [rax, #DS_P]
    ret

# In chat_complete, in the place of its call of gen_begin.  Clobbers rax, rcx, rsi, rdi.
dnc_begin:
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, gen_begin
    mov t0, #-1
    adrp t1, dnc_pend
    str t0, [t1, :lo12:dnc_pend]
    LA t0, tok_n                    // (dnc_tok knows the marks one by one)
    ldr rax, [t0]
    adrp t0, jc_spec
    str rax, [t0, :lo12:jc_spec]
    ret

# In sy_valid (zzsys.s), for a request in the queue, in the place of js_valid: rsi = its
# document -> eax = 1 when it is one that dnc_prompt does not refuse: only then it may be sent
# the head of a stream before its turn.  Whether a prompt has no token (dc_ready) shows when it is
# written; of Mistral's templates, in a file without a token before a text, a question gives one, and
# without a question the answer here is 0, as it is with a plain one that writes nothing where an answer begins.
# Clobbers rcx, rdx, rsi, rdi, r8, r9.
dnc_valid:
    PUSH x30
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, 199f
    POP x30
    b js_valid
199:
    PUSH rsi
    bl js_valid
    POP rsi
    cmp eax, #1
    b.ne 9f
    PUSH rbx
    mov rbx, rsi
    bl dc_refuse
    mov eax, #0
    cbnz rcx, 8f
    adrp t1, dnc_tpl                // (what the template says shows when it is asked)
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_JINJA
    b.eq 8f
    adrp t1, dnc_bos
    ldr t0, [t1, :lo12:dnc_bos]
    cmn t0, #1
    b.ne 7f
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.eq pl_valid
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_MISTRAL
    b.ne 7f
    mov rsi, rbx
    bl js_ws
    LA rdi, k_messages
    bl js_get
    mov rsi, rax
    bl js_first
1:  cbz rax, 8f
    mov rbx, rax
    bl dc_role
    cmp eax, #1                     // the user
    b.eq 8f
    mov rsi, rbx
    bl js_next
    b 1b
dc_valid:
7:  mov eax, #1
8:  POP rbx
9:  POP x30
    ret

# In jc_ok (gen.s), in the place of its call of jc_tok: may token edi come next in a JSON
# answer (sb_tok: with its schema)?  jc_spec is a bound on the ids, and in these vocabularies a mark may have any: it is
# asked about as if the bound were 0.  -> eax.  Clobbers all caller-saved registers.
dnc_tok:
    PUSH x30
.Ldnc_tok_in:
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, 199f
    POP x30
    b sb_tok
199:
    mov eax, edi
    adrp t0, dnc_types
    ldr rcx, [t0, :lo12:dnc_types]
    cbz rcx, 1f
    ldr ecx, [rcx, rax, lsl #2]
    cmp ecx, #1
    b.eq 1f
    cmp ecx, #6
    b.ne 3f
1:  LA rsi, gn_end
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
2:  subs rcx, rcx, #1
    b.pl 199f
    POP x30
    b sb_tok
199:
    ldr t0w, [rsi, rcx, lsl #2]
    cmp t0w, eax
    b.ne 2b
3:  adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    PUSH t0
    adrp t0, jc_spec
    str xzr, [t0, :lo12:jc_spec]
    bl sb_tok
    POP t0
    adrp t1, jc_spec
    str t0, [t1, :lo12:jc_spec]
    POP x30
    ret

# The same for its call of tg_tok, the grammar of calls: in a call no mark may come.  (jt_tok of
# zzcall.s asks dh_tok when the calls are not JSON; jt_take and jt_first ask tg_take and tg_first.)  -> eax = 1: it may.
# Clobbers all caller-saved registers.
dnc_tgt:
    PUSH x30
    adrp t1, sb_on                  // (the answer has a schema: zzzschema.s)
    ldr t0, [t1, :lo12:sb_on]
    cbnz t0, .Ldnc_tok_in
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, 199f
    POP x30
    b sg_tok
199:
    mov eax, edi
    adrp t0, dnc_types
    ldr rcx, [t0, :lo12:dnc_types]
    cbnz rcx, 199f
    POP x30
    b jt_tok
199:
    ldr ecx, [rcx, rax, lsl #2]
    cmp ecx, #1
    b.eq 1f
    cmp ecx, #6
    b.ne 3f
1:  LA rsi, gn_end                  // (what ends an answer is a mark whatever its kind, as in dnc_tok)
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
2:  subs rcx, rcx, #1
    b.pl 199f
    POP x30
    b jt_tok
199:
    ldr t0w, [rsi, rcx, lsl #2]
    cmp t0w, eax
    b.ne 2b
3:  adrp t1, jc_spec
    ldr t0, [t1, :lo12:jc_spec]
    PUSH t0
    adrp t0, jc_spec                // (what ends an answer or a call is looked at before it)
    str xzr, [t0, :lo12:jc_spec]
    bl jt_tok
    POP t0
    adrp t1, jc_spec
    str t0, [t1, :lo12:jc_spec]
    POP x30
    ret

# In jc_take (gen.s), in the place of its jump to tg_take: token edi was chosen.
# Clobbers all caller-saved registers.
dnc_take:
    adrp t1, sb_on
    ldr t0, [t1, :lo12:sb_on]
    cbnz t0, sb_take
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, sg_take
    b jt_take

# In sample_logits (gen.s), in the place of its call of tg_first: the bytes that may come next inside
# a tool call.  The sampler asks for the first byte of a token before it asks jc_ok, but not of
# those from jc_spec on.  Here a mark may have any id: each gets the first byte 255, and that is always
# in the set, so jc_ok is asked about all of them.  Clobbers all caller-saved registers.
dnc_first:
    PUSH x30
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbz t0, 4f
    LA t1, tok_fb                   // 0: the first time, tg_first makes the table
    ldr t0, [t1]
    PUSH t0
    adrp t1, sb_on
    ldr t0, [t1, :lo12:sb_on]
    cbnz t0, 5f
    bl jt_first
    b 6f
5:  bl sb_first
6:  adrp t1, tg_fs+31
    ldrb t0w, [t1, :lo12:tg_fs+31]
    orr t0w, t0w, #0x80
    adrp t2, tg_fs+31
    strb t0w, [t2, :lo12:tg_fs+31]
    POP rax
    cbnz rax, 9f
    adrp t0, dnc_types
    ldr rsi, [t0, :lo12:dnc_types]
    cbz rsi, 9f
    LA t0, tok_fb
    ldr rdi, [t0]
    adrp t0, n_vocab
    ldr rcx, [t0, :lo12:n_vocab]
1:  add t0, rsi, rcx, lsl #2
    ldr eax, [t0, #-4]
    cmp eax, #1
    b.eq 2f
    cmp eax, #6
    b.eq 2f
    mov t0w, #0xff
    add t1, rdi, rcx
    strb t0w, [t1, #-1]
2:  subs rcx, rcx, #1
    b.ne 1b
    LA rsi, gn_end
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
3:  subs rcx, rcx, #1
    b.mi 9f
    ldr eax, [rsi, rcx, lsl #2]
    mov t0w, #0xff
    strb t0w, [rdi, rax]
    b 3b
4:  adrp t1, sb_on
    ldr t0, [t1, :lo12:sb_on]
    cbnz t0, 199f
    POP x30
    b sg_first
199:
    POP x30
    b sb_first
9:  POP x30
    ret

# In chat_complete, in the place of its call of gen_next: -> rax = the next token of the
# answer, id_im_end for each that ends one, -1 when the context is full.  The token before
# it is read first: the last one of an answer never is.  Clobbers all caller-saved registers.
dnc_next:
    PUSH x30
    adrp t1, dnc_on
    ldr t0, [t1, :lo12:dnc_on]
    cbnz t0, 199f
    POP x30
    b gen_next
199:
    PUSH rbx
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    adrp t1, dh_one                 // one call was allowed, and it is there
    ldr t0, [t1, :lo12:dh_one]
    cbz t0, 5f
    adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    cbnz t0, 8f
5:  bl l3_step
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    adrp t1, stop_hit
    ldr t0, [t1, :lo12:stop_hit]
    cbnz t0, 8f
    adrp t0, dnc_pend
    ldr rbx, [t0, :lo12:dnc_pend]
    cmn rbx, #1
    b.eq 1f                         // the first: the logits of the prompt
    adrp t0, dn_past
    ldr rax, [t0, :lo12:dn_past]
    adrp t1, dn_ctx
    ldr t0, [t1, :lo12:dn_ctx]
    cmp rax, t0
    mov rax, #-1
    b.hs 8f
    LA rdi, dnc_pend
    mov esi, #1
    bl dc_read
1:  bl lp_sample                    // sample, noted for logprobs (zzlogp.s)
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 15f
    mov rbx, rax
    bl hy_take                      // (a mark between the parts of an answer is read, and nobody gets it)
    cmn eax, #2
    b.ne 15f
    adrp t0, dnc_pend
    str rbx, [t0, :lo12:dnc_pend]
    b 9f
15: LA rsi, gn_end
    adrp t0, gn_nend
    ldr rcx, [t0, :lo12:gn_nend]
2:  subs rcx, rcx, #1
    b.mi 3f
    ldr t0w, [rsi, rcx, lsl #2]
    cmp t0w, eax
    b.ne 2b
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
8:  PUSH rax                        // the end: what is held was no mark
    bl dnc_rest
    POP rax
    adrp t1, stop_hit
    ldr t0, [t1, :lo12:stop_hit]
    cbz t0, 9f
    adrp t0, id_im_end              // (but a stop string, which ends an answer in a full context, too)
    ldr eax, [t0, :lo12:id_im_end]
    b 9f
3:  adrp t0, dnc_pend
    str rax, [t0, :lo12:dnc_pend]
    bl l3_open
    adrp t1, dnc_marks
    ldr t0, [t1, :lo12:dnc_marks]
    cbz t0, 4f
    adrp t1, dnc_part
    ldr t0, [t1, :lo12:dnc_part]
    cmp t0, #SP_PLAIN
    b.eq 9f
    bl dnc_split
    mov eax, #-2
    b 9f
4:  cmn rbx, #1
    b.ne 9f
    adrp t1, in_think               // asked to reason, the model opens the reasoning itself;
    ldr t0w, [t1, :lo12:in_think]
    cmp t0w, #1
    b.ne 9f                         // an answer that begins otherwise has none
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_JINJA
    b.ne 45f
    adrp t1, pl_open                // (a template that is run opens it in one prompt and not in another: jv_open)
    ldr t0, [t1, :lo12:pl_open]
    cbnz t0, 9f
    b 46f
45: adrp t1, dnc_opened
    ldr t0, [t1, :lo12:dnc_opened]
    cbnz t0, 9f                     // (unless the prompt has opened it)
    adrp t1, dnc_plain
    ldr t0, [t1, :lo12:dnc_plain]
    cmp t0, #2
    b.eq 9f
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_BARE
    b.eq 9f
46: adrp t1, id_think
    ldr t0w, [t1, :lo12:id_think]
    cmp eax, t0w
    b.eq 9f
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    LA rcx, lit28
    adrp t0, fl_lit
    str rcx, [t0, :lo12:fl_lit]
9:  POP rbx
    POP x30
    ret

# The model reads the rsi tokens at rdi, which go to the current place, and the logits
# behind the last of them are the current ones.  Clobbers all caller-saved registers.
dc_read:
    PUSH x30
    bl dc_feed
    bl dn_last
    adrp t0, dn_lg
    ldr rax, [t0, :lo12:dn_lg]
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
    POP x30
    ret
# The same without the logits.
dc_feed:
    PUSH x30
    PUSH rdi
    PUSH rsi
    mov rcx, rsi
    mov rsi, rdi
    adrp t0, dnc_cur
    ldr rax, [t0, :lo12:dnc_cur]
    ldr rdi, [rax, #DS_IDS]
    adrp t0, dn_past
    ldr rdx, [t0, :lo12:dn_past]
    add rdi, rdi, rdx, lsl #2
    REP_MOVSD
    POP rsi
    POP rdi
    bl dn_batch
    adrp t0, dnc_cur
    ldr rax, [t0, :lo12:dnc_cur]
    adrp t0, dn_past
    ldr rcx, [t0, :lo12:dn_past]
    str rcx, [rax, #DS_N]
    POP x30
    ret

# ---- a prompt ----

# From sy_render (zzsys.s), with the return address of its call on the stack: from the
# request in `body`, whose settings are read, to the logits behind its prompt.
dnc_prompt:
    PUSH x30
    add sp, sp, #16                 // chat_complete's frame: five registers
    mov eax, #0
    adrp t0, pb_over
    str rax, [t0, :lo12:pb_over]
    adrp t0, n_resumed
    str rax, [t0, :lo12:n_resumed]
    adrp t0, dnc_part
    str rax, [t0, :lo12:dnc_part]
    adrp t0, dnc_nheld
    str rax, [t0, :lo12:dnc_nheld]
    adrp t0, l3_on
    str rax, [t0, :lo12:l3_on]
    adrp t0, l3_held
    str rax, [t0, :lo12:l3_held]
    adrp t0, jv_unasked
    str rax, [t0, :lo12:jv_unasked]
    bl sy_is
    b.ne .Ldc_decide
    bl dh_begin
    adrp t1, dnc_marks
    ldr t0, [t1, :lo12:dnc_marks]
    cbz t0, 12f
    bl dc_gasked
    mov eax, #SP_PLAIN
    mov ecx, #0                     // SP_BEGIN
    adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cmp t0w, #0
    csel eax, ecx, eax, ne
    adrp t0, dnc_part
    str rax, [t0, :lo12:dnc_part]
    mov eax, #0
    b 1f
12: adrp t1, jv_thinks
    ldr t0, [t1, :lo12:jv_thinks]
    cbz t0, 14f
    bl dc_gasked                    // (a template of zzzjserve.s that knows the name "thinking")
14: mov eax, #0
    adrp t1, dnc_closed
    ldr t0, [t1, :lo12:dnc_closed]
    cmp t0, rax
    b.ne 10f
    adrp t1, dnc_think
    ldr t0, [t1, :lo12:dnc_think]
    cmp t0, rax
    b.ne 1f
10: adrp t0, th_eff                 // no reasoning, whatever was asked
    str eax, [t0, :lo12:th_eff]
    adrp t0, in_think
    str eax, [t0, :lo12:in_think]
    LA rax, lit28
    adrp t0, fl_lit
    str rax, [t0, :lo12:fl_lit]
1:  adrp t1, dnc_plain              // such a model may reason without being asked: what it puts
    ldr t0, [t1, :lo12:dnc_plain]
    cmp t0, rax
    b.eq 11f                        // between the marks is reasoning
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cmp t0, rax
    b.ne 11f
    adrp t1, tc_force               // (a call that must be made comes at once)
    ldr t0, [t1, :lo12:tc_force]
    cmp t0, rax
    b.eq 13f
    adrp t1, id_tc
    ldr t0w, [t1, :lo12:id_tc]
    cmn t0w, #1
    b.ne 11f
13: adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cmp t0w, eax
    b.ne 11f
    add eax, eax, #1
    adrp t0, th_eff
    str eax, [t0, :lo12:th_eff]
    adrp t0, in_think
    str eax, [t0, :lo12:in_think]
    adrp t0, jv_unasked
    str rax, [t0, :lo12:jv_unasked]
    LA rax, th_key
    adrp t0, fl_lit
    str rax, [t0, :lo12:fl_lit]
11: adrp t0, body
    ldr rsi, [t0, :lo12:body]
    bl dc_refuse
    cbnz rcx, .Ldc_no
    adrp t0, pbuf
    ldr r15, [t0, :lo12:pbuf]
    adrp t0, dnc_bos
    ldr rax, [t0, :lo12:dnc_bos]
    cmn rax, #1
    b.eq 2f
    bl pb_special
2:  adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_messages
    bl js_get
    mov rsi, rax
    bl js_first
    mov rbx, rax                    // rbx = the message in work
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_LLAMA3
    b.eq .Ldc_llama
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_GRANITE
    b.eq .Ldc_granite
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_SMOL
    b.eq .Ldc_smol
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_BARE
    b.eq .Ldc_bare
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_DEEP
    b.eq .Ldc_deep
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_MISTRAL
    b.eq mi_prompt
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.eq pl_prompt
    b.hi jv_prompt

    mov eax, #0                     // ---- ChatML, and Qwen3's
    adrp t0, dh_first
    str rax, [t0, :lo12:dh_first]
    bl dq_first
    adrp t1, dnc_opened
    ldr t0, [t1, :lo12:dnc_opened]
    cbz t0, 29f
    adrp t0, dh_first
    str rbx, [t0, :lo12:dh_first]
    adrp t0, dh_tools
    ldr rax, [t0, :lo12:dh_tools]
    adrp t1, dnc_merges
    ldr t0, [t1, :lo12:dnc_merges]
    orr rax, rax, t0
    adrp t1, dnc_says
    ldr t0, [t1, :lo12:dnc_says]
    orr rax, rax, t0
    cmp rax, #0
    b.eq 30f
    bl dc_sys35
    cbz rbx, .Ldc_turn
    b 3f
29: adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 30f
    bl dh_system
    cbz rbx, .Ldc_turn
    b 3f
30: bl dc_role
    cbz eax, 3f
    adrp t1, dnc_sys
    ldr t0, [t1, :lo12:dnc_sys]
    cbz t0, 3f
    mov eax, #0                     // no system turn: the one of the template
    bl dc_open
    bl pb_guard
    adrp t0, dnc_sys
    ldr rsi, [t0, :lo12:dnc_sys]
    adrp t0, dnc_sysn
    ldr rcx, [t0, :lo12:dnc_sysn]
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    bl dc_close
3:  mov rsi, rbx                    // r14 = the last question, or the last message without one:
    mov r14, rbx                    // reasoning is given back behind it only
    mov r12d, #0
31: bl dc_rolev
    cmp eax, #1
    b.ne 32f
    bl dc_answer                    // (what a tool gave is no question)
    b.eq 32f
    mov r12, rsi
32: mov r14, rsi
    bl js_next
    mov rsi, rax
    cbnz rax, 31b
    cmp r12, #0
    csel r14, r12, r14, ne
4:  bl dc_role
    cmp eax, #3
    b.ne 41f
    bl dh_results
    b 53f
41: cbnz eax, 43f
    adrp t1, dnc_merges
    ldr t0, [t1, :lo12:dnc_merges]
    cbnz t0, 52f                    // (a later system text is left out)
43: mov r13d, eax                   // r13 = the role
    bl dc_open
    mov r12, r15                    // r12 = the text
    bl dc_content
    bl dc_trim35
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    cmp r13d, #2
    b.ne 5f
    mov eax, #0
    cmp r15, r12
    cset t0w, ne
    bfi rax, t0, #0, #8
    adrp t0, dh_some
    str rax, [t0, :lo12:dh_some]
    adrp t1, dnc_think
    ldr t0, [t1, :lo12:dnc_think]
    cbz t0, 42f
    bl dc_hist
42: bl dh_calls
5:  bl dc_close
52: mov rsi, rbx
    bl js_next
    mov rbx, rax
53: cbnz rbx, 4b
.Ldc_turn:
    mov eax, #2                     // the answer begins
    bl dc_open
.Ldc_begun:
    adrp t1, dnc_think
    ldr t0, [t1, :lo12:dnc_think]
    cbz t0, .Ldc_ready
    adrp t1, dnc_plain
    ldr t0, [t1, :lo12:dnc_plain]
    cmp t0, #1
    b.eq .Ldc_ready
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbz t0w, 6f
    adrp t0, dnc_plain
    ldr rax, [t0, :lo12:dnc_plain]
    adrp t1, dnc_opened
    ldr t0, [t1, :lo12:dnc_opened]
    orr rax, rax, t0
    cmp rax, #0
    b.eq .Ldc_ready
    adrp t0, id_think               // opened for the model
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    LA rsi, dc_nl
    bl pb_cstr
    b .Ldc_ready
6:  adrp t0, id_think               // no reasoning: it is opened and closed
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    LA rsi, dc_nl2
    bl pb_cstr
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    LA rsi, dc_nl2
    bl pb_cstr
    b .Ldc_ready

.Ldc_llama:
                                    // ---- Llama 3's
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cbz t0, 7f
    LA rsi, dc_role0                // the system turn is always there, with the dates
    bl dc_head
    LA rsi, dc_date1
    adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 5f
    LA rsi, dc_nl2
    bl pb_cstr
    bl l3_env
    LA rsi, dc_date1+2              // (its line feeds are there)
5:  bl pb_cstr
    bl dc_today
    LA rsi, dc_nl2
    bl pb_cstr
    bl dc_role
    b.ne 6f
    mov r12, r15
    bl dc_content
    mov rdi, r12
    bl dc_trim
    mov rsi, rbx
    bl js_next
    mov rbx, rax
6:  adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    bl l3_tools
7:  cbz rbx, 8f
    bl l3_turn                      // a call, or what a tool gave
    b.eq 71f
    bl dc_role
    bl dc_rname
    bl dc_head
    LA rsi, dc_nl2
    bl pb_cstr
    mov r12, r15
    bl dc_content
    mov rdi, r12
    bl dc_trim
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
71: adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 7b
8:
.Ldc_turn3:
    LA rsi, dc_role2
    bl dc_head
    LA rsi, dc_nl2
    bl pb_cstr
    b .Ldc_ready

.Ldc_granite:
                                    // ---- Granite's
    adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 2f
    bl dh_system
    b 4f
2:  bl dc_role
    b.ne 3f
    adrp t1, dnc_empty
    ldr t0, [t1, :lo12:dnc_empty]
    cbz t0, 1f
    mov r12, r15
    bl dc_content
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    cmp r15, r12
    mov r15, r12
    b.ne 1f
    mov rsi, rbx                    // an empty one: as if it were not there
    bl js_next
    mov rbx, rax
3:  bl dc_gsys                      // no system turn: the one of the template
4:  cbz rbx, .Ldc_turng
1:  bl dc_role
    cmp eax, #3
    b.ne 5f
    bl dh_results
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    b 4b
5:  mov r13d, eax
    bl dc_rname
    bl dc_head
    mov r12, r15
    bl dc_content
    cmp r13d, #2
    b.ne 6f
    mov eax, #0
    cmp r15, r12
    cset t0w, ne
    bfi rax, t0, #0, #8
    adrp t0, dh_some
    str rax, [t0, :lo12:dh_some]
    bl dh_calls
6:  bl dc_gend
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 1b
.Ldc_turng:
    LA rsi, dc_role2
    bl dc_head
    b .Ldc_ready

.Ldc_smol:
                                    // ---- SmolLM3's
    mov r12, r15                    // the system text, or nothing
    bl dc_role
    b.ne 1f
    bl dc_content
1:  bl dc_smhead
2:  adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    bl dc_role
    mov r13d, eax
    b.eq 4f                         // (a system text behind the first message is left out)
    bl dc_open
    mov r12, r15
    cmp r13d, #2
    b.ne 3f
    bl dc_smnone
    mov r12, r15
    bl dc_content
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    mov rsi, r12                    // an answer begins without its line feeds
31: cmp rsi, r15
    b.hs 32f
    ldrb t0w, [rsi]
    cmp t0w, #10
    b.ne 32f
    add rsi, rsi, #1
    b 31b
32: mov rcx, r15
    sub rcx, rcx, rsi
    mov rdi, r12
    REP_MOVSB
    mov r15, rdi
    bl dc_close
    b 4f
3:  bl dc_content
    bl dc_close
4:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 2b
.Ldc_turns:
    mov eax, #2
    bl dc_open
    bl dc_smnone
    b .Ldc_ready

.Ldc_bare:
                                    // ---- Granite 4.2's
    adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 11f
    bl dh_system
    b 12f
11: mov eax, #0                     // the system turn, with nothing in it when there is no text
    bl dc_open
    bl dc_role
    b.ne 1f
    bl dc_content
    mov rsi, rbx
    bl js_next
    mov rbx, rax
1:  bl dc_close
12: adrp t0, dh_first
    str rbx, [t0, :lo12:dh_first]
    mov r14d, #0                    // r14 = the last question, or 0
    mov rsi, rbx
2:  cbz rsi, 3f
    bl dc_rolev
    cmp eax, #1
    csel r14, rsi, r14, eq
    bl js_next
    mov rsi, rax
    b 2b
3:  cbz rbx, .Ldc_turnb
    bl dc_role
    cmp eax, #3
    b.ne 31f
    bl dh_results
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    b 3b
31: mov r13d, eax
    bl dc_open
    cmp r13d, #2
    b.ne 4f
    bl dc_calls
    b.eq 32f
    bl dh_past
    b 5f
32: bl dc_past
    b 5f
4:  bl dc_content
    cmp rbx, r14
    b.ne 5f
    adrp t1, th_eff                 // low
    ldr t0w, [t1, :lo12:th_eff]
    cmp t0w, #1
    b.ne 5f
    LA rsi, dc_t_low
    bl pb_cstr
5:  adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    bl dc_close
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    b 3b
.Ldc_turnb:
    mov eax, #2
    bl dc_open
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbz t0w, 6f
    LA rsi, dc_nl                   // opened for the model
    bl pb_cstr
    b .Ldc_ready
6:  bl pb_special
    b .Ldc_ready

.Ldc_deep:
                                    // ---- DeepSeek-R1's: no text is trimmed, no turn has a line feed
    mov r12, rbx
    mov r13d, #0                    // the system text, wherever it stands: the last one, or all of
1:  bl dc_role                      // them with an empty line between two
    b.ne 3f
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cbz t0, 2f
    cbz r13, 11f
    LA rsi, dc_nl2
    bl pb_cstr
11: bl dc_content
2:  mov r13, rbx
3:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 1b
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cbnz t0, 4f
    cbz r13, 4f
    mov rbx, r13
    bl dc_content
4:  mov rbx, r12
    mov r14d, #0                    // 1: the mark of the answer that is asked for is there
5:  adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    bl dc_role
    b.ne 6f
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cmp t0, #2
    b.ne 8f
    mov r14d, #0
    b 8f
6:  cmp eax, #2
    b.eq 7f
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    bl dc_content
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cbz t0, 8f
    adrp t0, dnc_eh
    ldr eax, [t0, :lo12:dnc_eh]
    bl pb_special
    mov r14d, #1
    b 8f
7:  mov r14d, #0
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cbnz t0, 71f
    adrp t0, dnc_eh
    ldr eax, [t0, :lo12:dnc_eh]
    bl pb_special
71: mov r12, r15                    // of an answer what lies behind its last </think>
    bl dc_content
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    mov r13, r12
72: mov rsi, r13
    mov rdx, r15
    LA rdi, dc_t_ethink
    bl mem_find
    cbz rax, 73f
    add r13, rax, #8
    b 72b
73: mov rsi, r13
    mov rcx, r15
    sub rcx, rcx, r13
    mov rdi, r12
    REP_MOVSB
    mov r15, rdi
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
8:  mov rsi, rbx
    bl js_next
    mov rbx, rax
    cbnz rax, 5b
    cbnz r14d, .Ldc_begun
.Ldc_turnd:
    adrp t0, dnc_eh
    ldr eax, [t0, :lo12:dnc_eh]
    bl pb_special
    b .Ldc_begun

# A decision: the prompt the template gives for a system turn (what is asked, and the
# options) and a user turn (the text), without reasoning, up to where the answer begins.
.Ldc_decide:
    adrp t0, tc_force               // (keys of a chat request mean nothing here: dh_force)
    str xzr, [t0, :lo12:tc_force]
    mov t0w, #-1
    adrp t1, id_tc
    str t0w, [t1, :lo12:id_tc]
    mov t0w, #-1
    adrp t1, id_etc
    str t0w, [t1, :lo12:id_etc]
    adrp t0, th_eff
    str wzr, [t0, :lo12:th_eff]
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    adrp t0, pbuf
    ldr r15, [t0, :lo12:pbuf]
    adrp t0, dnc_bos
    ldr rax, [t0, :lo12:dnc_bos]
    cmn rax, #1
    b.eq 1f
    bl pb_special
1:  adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_LLAMA3
    b.eq 2f
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_GRANITE
    b.eq 4f
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_SMOL
    b.eq 5f
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_BARE
    b.eq 6f
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_DEEP
    b.eq 7f
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_MISTRAL
    b.eq mi_decide
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.eq pl_decide
    b.hi jv_decide
    mov eax, #0
    bl dc_open
    mov r12, r15
    bl sy_ask
    bl dc_trim35
    bl dc_close
    mov eax, #1
    bl dc_open
    mov r12, r15
    bl sy_about
    bl dc_trim35
    bl dc_close
    b .Ldc_turn
2:  LA rsi, dc_role0
    bl dc_head
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cbz t0, 3f
    LA rsi, dc_date1
    bl pb_cstr
    bl dc_today
3:  LA rsi, dc_nl2
    bl pb_cstr
    mov r12, r15                    // (this template trims both texts)
    bl sy_ask
    mov rdi, r12
    bl dc_trim
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    LA rsi, dc_role1
    bl dc_head
    LA rsi, dc_nl2
    bl pb_cstr
    mov r12, r15
    bl sy_about
    mov rdi, r12
    bl dc_trim
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    b .Ldc_turn3
4:  LA rsi, dc_role0
    bl dc_head
    bl sy_ask
    bl dc_gend
    LA rsi, dc_role1
    bl dc_head
    bl sy_about
    bl dc_gend
    b .Ldc_turng
5:  mov r12, r15
    bl sy_ask
    bl dc_smhead
    mov eax, #1
    bl dc_open
    bl sy_about
    bl dc_close
    b .Ldc_turns
6:  mov eax, #0
    bl dc_open
    bl sy_ask
    bl dc_close
    mov eax, #1
    bl dc_open
    bl sy_about
    bl dc_close
    b .Ldc_turnb
7:  bl sy_ask
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    bl sy_about
    b .Ldc_turnd

dc_ready:
.Ldc_ready:
                                    // ---- its tokens
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, .Ldc_long
    bl pl_once
    bl prompt_tokens
    bl dh_force
    adrp t1, dn_ctx
    ldr t0, [t1, :lo12:dn_ctx]
    cmp rax, t0
    b.hs .Ldc_long
    LA rcx, dc_m_empty
                                    // (Nemo's form writes nothing for a system text alone, and the
    cbz rax, .Ldc_no                // file may name no token to stand before a text)
    bl pl_ready
    bl dc_match
    mov rbx, rax                    // rbx = the tokens that need not be read again
    bl rq_save                      // -L (n_shared is set)
    bl rq_cached
    mov edx, #2
    adrp t1, dnc_tpl                // (and Mistral's)
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_DEEP
    b.lo 0f
    sub edx, edx, #1
    adrp t1, dnc_tpl                // (there pl_ready has found it)
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.lo 0f
    sub edx, edx, #1
0:  bl sy_begun                     // (a decision: where its text begins)
    mov r14, #-1                    // r14 = with linear attention the place its states are put
    adrp t1, dl_n                   // aside at, where a batch has to end
    ldr t0, [t1, :lo12:dl_n]
    cbz t0, 1f
    mov r14, rcx
    cmn r14, #1
    b.ne 1f
    adrp t0, dnc_cur
    ldr r14, [t0, :lo12:dnc_cur]
    ldr r14, [r14, #DS_P]
1:  adrp t0, batch_n                // r12 = tokens at a time: fewer when that takes long, for
    ldr r12, [t0, :lo12:batch_n]
2:  adrp t1, dnc_cli                // (the command has no client)
    ldr t0, [t1, :lo12:dnc_cli]
    cbnz t0, 20f
    bl ka_check                     // between two batches the server looks whether the client
                                    // has left, tells a stream of the request and answers /health
    cbnz rax, .Ldc_gone
20: cmp rbx, r14
    b.ne 22f
    bl dl_keep
22: bl now_ms
    mov r13, rax
    adrp t0, n_ids
    ldr rsi, [t0, :lo12:n_ids]
    sub rsi, rsi, rbx
    cmp rsi, r12
    csel rsi, r12, rsi, hi
    mov rax, r14
    subs rax, rax, rbx
    b.ls 23f
    cmp rsi, rax
    csel rsi, rax, rsi, hi
23: adrp t0, ids
    ldr rdi, [t0, :lo12:ids]
    add rdi, rdi, rbx, lsl #2
    add rbx, rbx, rsi
    bl dc_feed
    bl now_ms
    sub rax, rax, r13
    cmp rax, #DC_SLOW
    b.lo 21f
    cmp r12, #DC_LEAST
    b.ls 3f
    lsr r12, r12, #1
    b 3f
21: cmp rax, #DC_FAST
    b.hs 3f
    add r12, r12, r12
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    cmp r12, t0
    adrp t1, batch_n
    ldr t0, [t1, :lo12:batch_n]
    csel r12, t0, r12, hi
3:  adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    cmp rbx, t0
    b.lo 2b
    bl dn_last
    adrp t0, dn_lg
    ldr rax, [t0, :lo12:dn_lg]
    adrp t0, cur_logits
    str rax, [t0, :lo12:cur_logits]
    adrp t0, pe_logits              // (sy_answer reads them there)
    str rax, [t0, :lo12:pe_logits]
    b chat_answer

.Ldc_gone:
                                    // as chat_complete has it
    bl now_ms
    adrp t0, t_prompt
    str rax, [t0, :lo12:t_prompt]
    bl log_request
    b .Ldc_out
dc_long:
.Ldc_long:
    LA rcx, dc_m_long
    b 1f
dc_no:
.Ldc_no:
                                    // rcx = what is wrong: status 400
    adrp t0, dnc_why
    str rcx, [t0, :lo12:dnc_why]
1:  adrp t1, dnc_cli                // (sy_complete says so itself)
    ldr t0, [t1, :lo12:dnc_cli]
    cbnz t0, .Ldc_out
    PUSH rcx
    bl rb_reset
    LA rsi, em_je1
    bl rb_cstr
    POP rsi
    bl rb_cstr
    LA rsi, em_je2
    bl rb_cstr
    LA rdi, st_400
    bl http_reply
.Ldc_out:
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret

# Is the request with the document rsi one this server refuses, whatever the length of its
# prompt?  -> rcx = what is wrong, or 0.  Clobbers rax, rdx, rsi, rdi, r8, r9.
dc_refuse:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov r13d, #0                    // 1: the first message must be a system text
    bl js_ws
    mov r12, rsi
    LA rdi, k_tool_choice           // (in a request at work "none" has made the tools unreadable,
    bl js_get                       // in one that waits it has not)
    cbz rax, 1f
    mov rsi, rax
    LA rdi, dc_t_none
    bl js_is_str
    b.eq 2f
1:  mov rsi, r12
    LA rdi, k_tools
    bl js_get
    mov rsi, rax
    bl js_first
    cbz rax, 2f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbz t0, 6f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cmp t0, #6
    b.ne 11f
    mov rsi, r12
    bl l3_first
    LA rcx, dc_m_first
    cbz rax, 9f
11: adrp t0, dh_own
    ldr r13, [t0, :lo12:dh_own]
2:  mov rsi, r12
    LA rdi, k_messages
    bl js_get
    mov rsi, rax
    bl js_first
    LA rcx, dc_m_none
    cbz rax, 9f
3:  mov rbx, rax
    bl dc_role
    LA rcx, dc_m_role
    b.mi 9f
    b.eq 31f
    LA rcx, dc_m_own
    cbnz r13d, 9f
31: mov r13d, #0
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbnz t0, 32f
    bl dc_calls
    b.ne 6f
32: mov rsi, rbx
    bl js_next
    cbnz rax, 3b
    mov ecx, #0
    b 9f
6:  LA rcx, dc_m_tools
9:  POP r13
    POP r12
    POP rbx
    POP x30
    ret

# The role of the message rbx (dc_rolev: rsi) -> eax: 0 system, 1 user, 2 assistant, 3 tool (with a
# template that has the form of zztool.s), or -1, and the flags of eax.  "developer" is the newer name of "system".  Clobbers
# rcx, rdx, rdi, r8, r9, and dc_role rsi.
dc_role:
    mov rsi, rbx
dc_rolev:
    PUSH x30
    PUSH rsi
    LA rdi, k_role
    bl js_get
    cbz rax, 8f
    mov rsi, rax
    LA rdi, dc_role0
    bl js_is_str
    b.eq 3f
    LA rdi, dc_role3
    bl js_is_str
    b.eq 3f
    LA rdi, dc_role1
    bl js_is_str
    b.eq 4f
    LA rdi, dc_role2
    bl js_is_str
    b.eq 5f
    adrp t1, dh_form
    ldr t0, [t1, :lo12:dh_form]
    cbz t0, 8f
    LA rdi, dc_role4
    bl js_is_str
    b.ne 8f
    mov eax, #3
    b 6f
8:  mov eax, #-1
    b 6f
3:  mov eax, #0
    b 6f
4:  mov eax, #1
    b 6f
5:  mov eax, #2
6:  POP rsi
    cmp eax, #0
    POP x30
    ret

# eax = a role -> rsi = its name.
dc_rname:
    LA rsi, dc_role0
    cbz eax, 1f
    LA rsi, dc_role1
    cmp eax, #1
    b.eq 1f
    LA rsi, dc_role2
1:  ret

# Has the message rbx tool calls?  -> ZF set when not, else rax = the first.  Clobbers rcx, rdx, rsi, rdi, r8, r9.
dc_calls:
    PUSH x30
    mov rsi, rbx
    LA rdi, k_tool_calls
    bl js_get
    mov rsi, rax
    bl js_first
    cmp rax, #0
    POP x30
    ret

# Append the content of the message rbx: a text, or the texts of an array.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r15.
dc_content:
    PUSH x30
    mov rsi, rbx
    LA rdi, k_content
    bl js_get
    mov rsi, rax
    adrp t1, dnc_empty
    ldr t0, [t1, :lo12:dnc_empty]
    cbnz t0, 199f
    POP x30
    b pb_content
199:
                                    // Granite 4: with a line feed before every part that is a text,
    cbnz rsi, 199f                  // but where nothing stands before it (else as pb_content)
    POP x30
    b pb_content
199:
    ldrb t0w, [rsi]
    cmp t0w, #'['
    b.eq 199f
    POP x30
    b pb_content
199:
    PUSH rbx
    PUSH r12
    mov r12, r15
    bl js_first
1:  mov rbx, rax
    cbz rax, 5f
    mov rsi, rax
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.eq 3f
    LA rdi, k_type
    bl js_get
    cbz rax, 2f
    mov rsi, rax
    LA rdi, k_text
    bl js_is_str
    b.ne 4f
2:  mov rsi, rbx
    LA rdi, k_text
    bl js_get
    mov rsi, rax
    cbz rsi, 4f
    ldrb t0w, [rsi]
    cmp t0w, #'"'
    b.ne 4f
3:  cmp r15, r12
    b.eq 31f
    PUSH rsi
    LA rsi, dc_nl
    bl pb_cstr
    POP rsi
31: bl pb_str
4:  mov rsi, rbx
    bl js_next
    b 1b
5:  POP r12
    POP rbx
    POP x30
    ret

# The text from rdi to r15 without the white space around it, unless the prompt is too long
# already (then r15 may lie before rdi).  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dc_trim:
    PUSH x30
.Ldc_trim_in:
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 9f
    mov rsi, rdi
    mov rcx, r15
    bl dc_bare
    sub rcx, rcx, rsi
    cmp rsi, rdi
    b.eq 1f
    REP_MOVSB
    mov r15, rdi
9:  POP x30
    ret
1:  add r15, rsi, rcx
    POP x30
    ret

# The same for the text from r12 on, with the template that trims every text.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r15.
dc_trim35:
    adrp t1, dnc_opened
    ldr t0, [t1, :lo12:dnc_opened]
    cbz t0, 1f
    mov rdi, r12
    b dc_trim
1:  ret

# The text from rsi to rcx without the white space around it, that of Python's strip: -> rsi,
# rcx.  Clobbers rax, rdx, r8, r9.
dc_bare:
1:  PUSH x30
.Ldc_bare_in:
    bl dc_white
    cbz eax, 2f
    add rsi, rsi, rax
    b .Ldc_bare_in
2:  mov r9, rsi                     // r9 = the start
3:  mov edx, #1                     // a white character of 1, 2 or 3 bytes before the end?
4:  mov rsi, rcx
    sub rsi, rsi, rdx
    cmp rsi, r9
    b.lo 5f
    PUSH rdx
    bl dc_white
    POP rdx
    cmp eax, edx
    b.ne 41f
    mov rcx, rsi
    b 3b
41: add edx, edx, #1
    cmp edx, #4
    b.lo 4b
5:  mov rsi, r9
    POP x30
    ret

# The white space at rsi, below rcx -> rax = its bytes, 0 = none.  Clobbers rdx, r8.
dc_white:
    mov eax, #0
    cmp rsi, rcx
    b.hs 9f
    ldrb edx, [rsi]
    cmp edx, #' '
    b.eq 1f
    sub r8d, edx, #9                // 9 .. 13 and 28 .. 31
    cmp r8d, #4
    b.ls 1f
    sub r8d, edx, #28
    cmp r8d, #3
    b.ls 1f
    add r8, rsi, #2
    cmp r8, rcx
    b.hi 9f
    ldrh edx, [rsi]
    mov t0w, #0x85c2                // U+0085, U+00A0
    cmp edx, t0w
    b.eq 2f
    mov t0w, #0xa0c2
    cmp edx, t0w
    b.eq 2f
    add r8, r8, #1
    cmp r8, rcx
    b.hi 9f
    ldrb r8d, [rsi, #2]
    mov t0w, #0x80e2                // U+2000 .. 200A, 2028, 2029, 202F
    cmp edx, t0w
    b.ne 4f
    cmp r8d, #0x8a
    b.ls 3f
    cmp r8d, #0xa8
    b.eq 3f
    cmp r8d, #0xa9
    b.eq 3f
    cmp r8d, #0xaf
    b.eq 3f
    ret
4:  mov t0w, #0x81e2                // U+205F
    cmp edx, t0w
    b.ne 5f
    cmp r8d, #0x9f
    b.eq 3f
    ret
5:  mov t0w, #0x9ae1                // U+1680, U+3000
    cmp edx, t0w
    b.eq 6f
    mov t0w, #0x80e3
    cmp edx, t0w
    b.ne 9f
6:  cmp r8d, #0x80
    b.ne 9f
3:  add eax, eax, #1
2:  add eax, eax, #1
1:  add eax, eax, #1
9:  ret

# Is the user's message rsi what a tool gave, as Qwen3's template looks at it: a text between
# <tool_response> and </tool_response>, or one that holds both?  -> ZF set = yes.  Keeps rsi, which dc_rolev left;
# clobbers the other caller-saved registers and r13.
dc_answer:
    PUSH x30
    adrp t1, dnc_think
    ldr t0, [t1, :lo12:dnc_think]
    cmp t0, #1
    b.ne 9f                         // (nobody asks: ZF clear)
    PUSH rbx
    PUSH rsi
    mov rbx, rsi
    mov r13, r15                    // the text goes behind the prompt for a moment
    bl dc_content
    PUSH r12
    mov r12, r13
    bl dc_trim35
    POP r12
    mov rcx, r15
    mov r15, r13
    adrp t1, pb_over                // (too long: the text went to the beginning again, before r13)
    ldr t0, [t1, :lo12:pb_over]
    cmp t0, #0
    b.ne 8f
    adrp t1, dnc_holds
    ldr t0, [t1, :lo12:dnc_holds]
    cbnz t0, 7f
    sub rcx, rcx, r13
    cmp rcx, #16
    b.lo 8f
    add rsi, r13, rcx
    sub rsi, rsi, #16
    LA rdi, dc_t_etr
    mov ecx, #16
    REPE_CMPSB
    b.ne 8f
    mov rsi, r13
    LA rdi, dc_t_tr
    mov ecx, #15
    REPE_CMPSB
8:  POP rsi
    POP rbx
9:  POP x30
    ret
7:  mov rdx, rcx
    mov rsi, r13
    LA rdi, dc_t_tr
    bl mem_find
    cbz rax, 6f
    mov rsi, r13
    LA rdi, dc_t_etr
    bl mem_find
6:  cmp rax, #1                     // ZF from "found": 0 -> -1
    csetm eax, lo
    cmp eax, #0
    b 8b

# A turn of ChatML begins (eax = the role), and ends.  Clobber rax, rcx, rsi.
dc_open:
    PUSH x30
    PUSH rax
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    POP rax
    bl dc_rname
    bl pb_cstr
    LA rsi, dc_nl
    POP x30
    b pb_cstr
# The end of a turn, behind the prompt at r15, which grows.  Clobbers rax, rcx, rsi.
dc_close:
    PUSH x30
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    LA rsi, dc_nl
    POP x30
    b pb_cstr

# The system turn of a template of Qwen3.5's kind with tools, or with DTB_MERGES or DTB_SAYS, rbx = the first
# message: the effort, the tools, the system text, with an empty line between two of them, and no turn
# when there is none of the three -> rbx = the message behind it, or 0.  Clobbers all caller-saved registers.
dc_sys35:
    PUSH x30
    PUSH r12
    PUSH r13
    PUSH r14
    mov r13, r15                    // r13 = where the turn begins, r14 = its text
    mov eax, #0
    bl dc_open
    mov r14, r15
    adrp t1, dnc_says
    ldr t0, [t1, :lo12:dnc_says]
    cbz t0, 1f
    adrp t0, th_eff
    ldr eax, [t0, :lo12:th_eff]
    cbz eax, 1f
    LA rsi, dc_t_brief
    cmp eax, #2
    b.lo 11f
    b.hi 10f
    bl dc_medium                    // (which counts as high for the big model, and has no text here)
    b.eq 1f
10: LA rsi, dc_t_xhigh
11: bl pb_cstr
1:  adrp t1, dh_tools
    ldr t0, [t1, :lo12:dh_tools]
    cbz t0, 2f
    bl .Ldc_apart
    bl dh_list
2:  bl dc_role
    b.ne 6f
    bl .Ldc_apart
    mov r12, r15
    bl dc_content
    bl dc_trim35
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    adrp t1, dnc_merges
    ldr t0, [t1, :lo12:dnc_merges]
    cbz t0, 5f
3:
                                    // a second one behind a line feed; or as many as there are, and an
    cbz rbx, 5f                     // empty one has no line
    bl dc_role
    b.ne 5f
    PUSH r12
    PUSH r15
    adrp t1, dnc_says
    ldr t0, [t1, :lo12:dnc_says]
    cbz t0, 31f
    cmp r15, r12
    b.eq 32f
31: LA rsi, dc_nl
    bl pb_cstr
32: mov r12, r15
    bl dc_content
    bl dc_trim35
    POP rax
    adrp t1, dnc_says
    ldr t0, [t1, :lo12:dnc_says]
    cbz t0, 33f
    cmp r15, r12
    csel r15, rax, r15, eq
33: POP r12
    mov rsi, rbx
    bl js_next
    mov rbx, rax
    adrp t1, dnc_says
    ldr t0, [t1, :lo12:dnc_says]
    cbnz t0, 3b
5:  cmp r15, r12
    b.ne 6f
    cmp r15, r14                    // nothing: without the empty line before it
    b.eq 6f
    sub r15, r15, #2
6:  cmp r15, r14
    b.eq 7f
    bl dc_close
    b 8f
7:  mov r15, r13
8:  POP r14
    POP r13
    POP r12
    POP x30
    ret
.Ldc_apart:
                                    // an empty line, if something stands before it
    PUSH x30
    cmp r15, r14
    b.eq 9f
    LA rsi, dc_nl2
    POP x30
    b pb_cstr

# Is the effort that the request at work names "medium"?  Asked when th_eff is 2.  The places are those of
# req_think (chat.s), of which the last has the last word; a name that it does not know is as if it were not there.  -> ZF set = yes.  Clobbers all caller-saved registers.
dc_medium:
    PUSH x30
    PUSH r12
    PUSH r13
    mov r12d, #1                    // 0: yes
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_reasoning
    LA r13, k_nested_effort
    bl js_get
    mov rsi, rax
    bl 1f
    LA r13, k_effort
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    bl 1f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_ctk
    bl js_get
    mov rsi, rax
    bl 1f
    cmp r12d, #0
    POP r13
    POP r12
    POP x30
    ret
1:  PUSH x30
    cbz rsi, 2f
    ldrb t0w, [rsi]
    cmp t0w, #'{'
    b.ne 2f
    mov rdi, r13
    bl js_get
    cbz rax, 2f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 2f
    mov rsi, rax
    LA r8, th_tab
3:  ldrb t0w, [r8]
    cmp t0w, #0xff
    b.eq 2f
    add rdi, r8, #1
    bl js_is_str
    b.eq 5f
4:  add r8, r8, #1
    ldrb t0w, [r8]
    cbnz t0w, 4b
    add r8, r8, #1
    b 3b
5:  LA rdi, dc_t_medium
    bl js_is_str
    cset t0w, ne
    bfi r12, t0, #0, #8
2:  POP x30
    ret

# A turn of Granite's ends.  Clobbers rax, rcx, rsi.
dc_gend:
    PUSH x30
.Ldc_gend_in:
    adrp t0, id_im_end
    ldr eax, [t0, :lo12:id_im_end]
    bl pb_special
    adrp t0, dnc_sep
    ldr rsi, [t0, :lo12:dnc_sep]
    POP x30
    b pb_cstr

# The system turn of a Granite template for a conversation without one, if it has one.
# Clobbers all caller-saved registers.
dc_gsys:
    PUSH x30
    adrp t1, dnc_gtext
    ldr t0, [t1, :lo12:dnc_gtext]
    cbz t0, 9f
    LA rsi, dc_role0
    bl dc_head
    LA rsi, dc_gtexts
    adrp t0, dnc_gtext
    ldr rax, [t0, :lo12:dnc_gtext]
    add rax, rax, rax               // the texts before it, in two parts each
    sub rax, rax, #2
    b 2f
1:  bl cstr_len
    add rsi, rsi, rdx
    add rsi, rsi, #1
    sub rax, rax, #1
2:  cbnz rax, 1b
    PUSH rsi
    bl pb_cstr
    POP rsi
    bl cstr_len
    add rsi, rsi, rdx
    add rsi, rsi, #1
    ldrb t0w, [rsi]
    cbz t0w, 3f
    PUSH rsi
    bl dc_today
    POP rsi
    bl pb_cstr
3:  adrp t1, dnc_marks
    ldr t0, [t1, :lo12:dnc_marks]
    cbz t0, 4f
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbz t0w, 4f
    LA rsi, dc_gthink
    bl pb_cstr
    LA rsi, dc_gtags
    LA rax, dc_gheads
    adrp t1, dnc_marks
    ldr t0, [t1, :lo12:dnc_marks]
    cmp t0, #2
    csel rsi, rax, rsi, eq
    bl pb_cstr
4:  b .Ldc_gend_in
9:  POP x30
    ret

# Granite 3.2 and 3.3: "thinking" in chat_template_kwargs, the name their templates have for
# it, has the last word on whether the model shall reason, but for an answer that must be JSON.
# Clobbers all caller-saved registers.
dc_gasked:
    PUSH x30
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbnz t0, 9f
    adrp t1, tc_force
    ldr t0, [t1, :lo12:tc_force]
    cbnz t0, 9f
    adrp t0, body
    ldr rsi, [t0, :lo12:body]
    LA rdi, k_ctk
    bl js_get
    cbz rax, 9f
    ldrb t0w, [rax]
    cmp t0w, #'{'
    b.ne 9f
    mov rsi, rax
    LA rdi, dc_kthink
    bl js_get
    cbz rax, 9f
    mov ecx, #0
    LA rdx, lit28
    ldrb t0w, [rax]
    cmp t0w, #'f'
    b.eq 1f
    ldrb t0w, [rax]
    cmp t0w, #'t'
    b.ne 9f
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, 9f
    add ecx, ecx, #1
    LA rdx, th_key
1:  adrp t0, th_eff
    str ecx, [t0, :lo12:th_eff]
    adrp t0, in_think
    str ecx, [t0, :lo12:in_think]
    adrp t0, fl_lit
    str rdx, [t0, :lo12:fl_lit]
9:  POP x30
    ret

# An answer of Granite 3.2 or 3.3 that was asked to reason.  Its marks are no tokens but text,
# cut into tokens in any way, so they are looked for byte by byte: a byte is held back as long
# as it and those behind it may be the beginning of a mark.  White space before a part is left
# out.  An answer that begins with no mark is one without reasoning, and keeps it.
# From dnc_next, in the place of take_token (chat.s): eax = the token.  Clobbers all
# caller-saved registers.
dnc_split:
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    mov edi, eax
    bl tok_piece
    mov rbx, rax                    // rbx .. r12 = its text
    add r12, rax, rdx
1:  cmp rbx, r12
    b.hs 7f
    ldrb eax, [rbx]
    add rbx, rbx, #1
    adrp t0, dnc_nheld
    ldr rcx, [t0, :lo12:dnc_nheld]
    cbnz rcx, 2f
    cmp eax, #' '
    b.hi 2f
    adrp t1, dnc_part
    ldr t0, [t1, :lo12:dnc_part]
    cbz t0, 11f
    adrp t0, ct_p
    ldr rdx, [t0, :lo12:ct_p]
    adrp t1, ct_split
    ldr t0, [t1, :lo12:ct_split]
    cmp rdx, t0
    b.eq 1b                         // (white space before a part)
    b 2f
11: sub rsi, rbx, #1                // that before the first is text when no mark follows
    mov ecx, #1
    bl tk_put
    b 1b
2:  LA rdx, dnc_held
    strb eax, [rdx, rcx]
    add rcx, rcx, #1
    adrp t0, dnc_nheld
    str rcx, [t0, :lo12:dnc_nheld]
3:  bl sp_match
    cmp eax, #0
    b.eq 1b                         // may become one
    b.mi 4f
    adrp t0, dnc_part               // a mark
    ldr rax, [t0, :lo12:dnc_part]
    mov rcx, r12
    sub rcx, rcx, rbx
    bl lp_mark
    adrp t0, dnc_nheld
    str xzr, [t0, :lo12:dnc_nheld]
    adrp t1, dnc_part
    ldr t0, [t1, :lo12:dnc_part]
    add t0, t0, #1
    adrp t2, dnc_part
    str t0, [t2, :lo12:dnc_part]
    cmp eax, #SP_THINK
    b.hi 31f
    b.eq 30f
    adrp t0, ct_split               // (the white space before it)
    ldr rax, [t0, :lo12:ct_split]
    adrp t0, ct_p
    str rax, [t0, :lo12:ct_p]
    b 1b
30: bl th_end
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    b 1b
31: cmp eax, #SP_BEHIND
    b.eq 1b
    mov t0, #1                      // the end of the answer proper: of the whole, too
    adrp t1, stop_hit
    str t0, [t1, :lo12:stop_hit]
    b 8f
4:  adrp t1, dnc_part
    ldr t0, [t1, :lo12:dnc_part]
    tbz t0, #0, 5f
    adrp t1, dnc_nheld              // none: the first byte is text, and the rest is looked at again
    ldr t0, [t1, :lo12:dnc_nheld]
    sub t0, t0, #1
    adrp t2, dnc_nheld
    str t0, [t2, :lo12:dnc_nheld]
    mov rcx, r12
    sub rcx, rcx, rbx
    adrp t0, lp_rest
    str rcx, [t0, :lo12:lp_rest]
    LA rsi, dnc_held
    mov ecx, #1
    adrp t1, dnc_part
    ldr t0, [t1, :lo12:dnc_part]
    cmp t0, #SP_THINK
    b.eq 41f
    bl tk_text
    adrp t1, stop_hit
    ldr t0, [t1, :lo12:stop_hit]
    cbnz t0, 8f
    b 42f
41: bl tk_put
42: adrp t0, dnc_nheld
    ldr rcx, [t0, :lo12:dnc_nheld]
    cbz rcx, 1b
    LA rdi, dnc_held
    add rsi, rdi, #1
    REP_MOVSB
    b 3b
5:  mov rcx, r12
    sub rcx, rcx, rbx
    adrp t0, lp_rest
    str rcx, [t0, :lo12:lp_rest]
    bl sp_plain                     // the answer proper, which nothing ends
    adrp t0, lp_rest
    str xzr, [t0, :lo12:lp_rest]
    mov rsi, rbx
    mov rcx, r12
    sub rcx, rcx, rbx
    bl tk_add
    b 9f
7:  adrp t0, lp_rest
    str xzr, [t0, :lo12:lp_rest]
    adrp t0, dnc_part
    ldr eax, [t0, :lo12:dnc_part]
    cmp eax, #SP_THINK
    b.ne 71f
    bl fl_reason
    b 9f
71: cmp eax, #SP_TEXT
    b.ne 9f
8:  bl flush_content
9:  adrp t0, lp_rest
    str xzr, [t0, :lo12:lp_rest]
    POP r13
    POP r12
    POP rbx
    adrp t0, n_new                  // the last token of the answer?
    ldr rax, [t0, :lo12:n_new]
    add rax, rax, #1
    adrp t1, max_new
    ldr t0, [t1, :lo12:max_new]
    cmp rax, t0
    b.lo 91f
    adrp t1, stop_hit
    ldr t0, [t1, :lo12:stop_hit]
    cbz t0, .Ldnc_rest_in
91: POP x30
    ret

# The rcx bytes at rsi go to the content buffer, when there is room.  Clobbers rax, rcx, rsi, rdi.
tk_put:
    adrp t0, ct_p
    ldr rdi, [t0, :lo12:ct_p]
    mov rax, rdi
    adrp t1, content
    ldr t0, [t1, :lo12:content]
    sub rax, rax, t0
    add rax, rax, rcx
    mov t0, #(BUF_BIG-16)
    cmp rax, t0
    b.hs 1f
    REP_MOVSB
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
1:  ret

# The text ends at r9: with a stop string, none of whose bytes was sent?  -> rax = where it
# begins, 0 for none.  Of several that end there the longest counts.  Clobbers rcx, rdx, rsi,
# rdi, r8.
stop_ends:
    mov edx, #0
    mov r8d, #0
1:  LA rax, stop_len
    ldr rcx, [rax, r8, lsl #3]
    cbz rcx, 4f                     // (there are no more)
    mov rsi, r9
    sub rsi, rsi, rcx
    adrp t1, ct_sent
    ldr t0, [t1, :lo12:ct_sent]
    cmp rsi, t0
    b.lo 3f
    mov rax, r8
    lsl rax, rax, #8
    LA rdi, stop_s
    add rdi, rdi, rax
2:  ldrb eax, [rsi]
    ldrb t0w, [rdi]
    cmp eax, t0w
    b.ne 3f
    add rsi, rsi, #1
    add rdi, rdi, #1
    subs rcx, rcx, #1
    b.ne 2b
    LA rax, stop_len
    mov rcx, r9
    ldr t0, [rax, r8, lsl #3]
    sub rcx, rcx, t0
    cbz rdx, 21f
    cmp rcx, rdx
    b.hs 3f
21: mov rdx, rcx
3:  add r8, r8, #1
    cmp r8, #STOP_N
    b.lo 1b
4:  mov rax, rdx
    ret

# The answer ends at rax, before a stop string.
stop_cut:
    adrp t0, ct_p
    str rax, [t0, :lo12:ct_p]
    mov t0, #1
    adrp t1, stop_hit
    str t0, [t1, :lo12:stop_hit]
    adrp t0, stop_hold
    str xzr, [t0, :lo12:stop_hold]
    ret

# stop_find (chat.s) jumps here: is there a stop string in what was not sent?  Of several the
# one that is complete first ends the answer.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
stop_first:
    PUSH x30
    adrp t1, pl_lead                // the begin of the text, without the blank that is not of it (zzplain.s)
    ldr t0, [t1, :lo12:pl_lead]
    cbz t0, 8f
    adrp t0, ct_sent
    ldr rsi, [t0, :lo12:ct_sent]
    adrp t0, ct_p
    ldr rcx, [t0, :lo12:ct_p]
    subs rcx, rcx, rsi
    b.ls 9f
    adrp t0, pl_lead
    str xzr, [t0, :lo12:pl_lead]
    ldrb t0w, [rsi]
    cmp t0w, #' '
    b.ne 8f
    mov rdi, rsi
    add rsi, rsi, #1
    sub rcx, rcx, #1
    REP_MOVSB
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
8:  adrp t1, stop_len
    ldr t0, [t1, :lo12:stop_len]
    cbz t0, 9f
    adrp t0, ct_sent
    ldr r9, [t0, :lo12:ct_sent]
1:  add r9, r9, #1
    adrp t1, ct_p
    ldr t0, [t1, :lo12:ct_p]
    cmp r9, t0
    b.hi 9f
    bl stop_ends
    cbz rax, 1b
    POP x30
    b stop_cut
9:  POP x30
    ret

# In tool_finish (chat.s): the text of a call that is none stands in the content now, to rdi.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
tf_text:
    adrp t0, ct_p
    str rdi, [t0, :lo12:ct_p]
    b stop_first

# What of the reasoning can be sent -> rsi = its first byte that was not, rdx = the end.
# th_ends (also for rb_tail, chat.s): the end rdx of the text at rsi without an unfinished
# character and white space, in any order, so that nothing is left to take away: what a
# stream has sent is then always the beginning of what one document has.
# Clobber rax, rcx, r8.
th_trim:
    adrp t0, ct_sent
    ldr rsi, [t0, :lo12:ct_sent]
    adrp t0, ct_p
    ldr rdx, [t0, :lo12:ct_p]
# -> rdx = that end.  Clobbers rax, rcx, r8.
th_ends:
    PUSH x30
.Lth_ends_in:
    PUSH rdx
    bl utf8_cut
1:  cmp rdx, rsi
    b.ls 2f
    ldrb t0w, [rdx, #-1]
    cmp t0w, #' '
    b.hi 2f
    sub rdx, rdx, #1
    b 1b
2:  POP rax
    cmp rax, rdx
    b.ne .Lth_ends_in
    POP x30
    ret

# fl_reason (chat.s) jumps here.  Clobbers all caller-saved registers.
fl_think:
    PUSH x30
    adrp t1, stop_hold
    ldr t0, [t1, :lo12:stop_hold]
    PUSH t0
    bl th_trim
    adrp t0, ct_p
    ldr rax, [t0, :lo12:ct_p]
    sub rax, rax, rdx
    adrp t0, stop_hold
    str rax, [t0, :lo12:stop_hold]
    bl flush_content
    POP t0
    adrp t1, stop_hold
    str t0, [t1, :lo12:stop_hold]
    POP x30
    ret

# gen_done (chat.s) jumps here: an answer that ended in its reasoning has no content, and
# what is left out of the reasoning is not sent either.  One whose client left is no answer to keep.
# Clobbers all caller-saved registers.
fl_done:
    PUSH x30
    adrp t1, client_gone
    ldr t0, [t1, :lo12:client_gone]
    cbz t0, 3f
    bl am_drop
3:  adrp t0, stop_hold
    str xzr, [t0, :lo12:stop_hold]
    adrp t1, stop_hit               // (one in the text of a call that the end closed)
    ldr t0, [t1, :lo12:stop_hit]
    cbz t0, 2f
    adrp t1, n_tc
    ldr t0, [t1, :lo12:n_tc]
    cbnz t0, 2f
    LA rax, fr_stop
    adrp t0, finish
    str rax, [t0, :lo12:finish]
2:  adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cmp t0w, #1
    b.ne 1f
    bl th_trim
    adrp t0, ct_p
    str rdx, [t0, :lo12:ct_p]
    adrp t0, ct_split
    str rdx, [t0, :lo12:ct_split]
1:  POP x30
    ret

# The same for the answer proper, which ends before a stop string.  They are looked for behind
# every byte: of several the one that is complete first counts, however the text is cut.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
tk_text:
    PUSH x30
    PUSH rbx
    PUSH r12
    mov rbx, rsi
    mov r12, rcx
1:  cbz r12, 9f
    adrp t1, stop_hit
    ldr t0, [t1, :lo12:stop_hit]
    cbnz t0, 9f
    mov rsi, rbx
    mov ecx, #1
    bl tk_put
    add rbx, rbx, #1
    sub r12, r12, #1
    adrp t0, ct_p
    ldr r9, [t0, :lo12:ct_p]
    bl stop_ends
    cbz rax, 1b
    bl stop_cut
9:  POP r12
    POP rbx
    POP x30
    ret

# And to the client.  Clobbers all caller-saved registers.
tk_add:
    PUSH x30
.Ltk_add_in:
    bl tk_text
    POP x30
    b flush_content

# What is held is text, and so is all that follows.  Clobbers all caller-saved registers.
sp_plain:
    PUSH x30
.Lsp_plain_in:
    adrp t1, in_think
    ldr t0w, [t1, :lo12:in_think]
    cmp t0w, #1
    b.ne 1f
    adrp t0, ct_split               // there was no mark at all: the white space at the beginning
    ldr rsi, [t0, :lo12:ct_split]
    adrp t0, ct_p                   // is no reasoning, but the first of the text
    ldr rcx, [t0, :lo12:ct_p]
    sub rcx, rcx, rsi
    adrp t0, ct_p
    str rsi, [t0, :lo12:ct_p]
    PUSH rsi
    PUSH rcx
    bl th_end
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    POP rcx
    POP rsi
    bl tk_add
1:  mov t0, #SP_PLAIN
    adrp t1, dnc_part
    str t0, [t1, :lo12:dnc_part]
    LA rsi, dnc_held
    mov ecx, #0
    LA t0, dnc_nheld
    swpal rcx, rcx, [t0]
    b .Ltk_add_in

# The answer has ended, and what is held was no mark.  Clobbers all caller-saved registers.
dnc_rest:
    PUSH x30
.Ldnc_rest_in:
    adrp t1, hy_on
    ldr t0, [t1, :lo12:hy_on]
    cbz t0, 199f
    POP x30
    b hy_rest
199:
    adrp t1, dnc_marks
    ldr t0, [t1, :lo12:dnc_marks]
    cbz t0, 9f
    adrp t1, dnc_part
    ldr t0, [t1, :lo12:dnc_part]
    cbz t0, .Lsp_plain_in
    adrp t1, dnc_nheld
    ldr t0, [t1, :lo12:dnc_nheld]
    cbz t0, 9f
    adrp t1, dnc_part
    ldr t0, [t1, :lo12:dnc_part]
    cmp t0, #SP_THINK
    b.ne .Lsp_plain_in
    LA rsi, dnc_held
    mov ecx, #0
    LA t0, dnc_nheld
    swpal rcx, rcx, [t0]
    bl tk_put
    POP x30
    b fl_reason
9:  POP x30
    ret

# The bytes held against the marks that may stand here -> eax = 1 one of them, 0 the beginning
# of one, -1 neither.  Clobbers rcx, rdx, rsi, rdi, r8.
sp_match:
    LA rsi, sp_tags
    LA rax, sp_heads
    adrp t1, dnc_marks
    ldr t0, [t1, :lo12:dnc_marks]
    cmp t0, #2
    csel rsi, rax, rsi, eq
    adrp t0, dnc_part
    ldr rcx, [t0, :lo12:dnc_part]
1:
                                    // past the lists before
    cbz rcx, 3f
2:  ldrb eax, [rsi], #1
    cbnz eax, 21f
    sub rcx, rcx, #1
    b 1b
21: ldrb eax, [rsi], #1
    cbnz eax, 21b
    b 2b
3:  adrp t0, dnc_nheld
    ldr r8, [t0, :lo12:dnc_nheld]
    LA rdi, dnc_held
4:  ldrb t0w, [rsi]
    cbz t0w, 7f
    mov ecx, #0
5:  cmp rcx, r8
    b.hs 6f
    ldrb eax, [rsi, rcx]
    ldrb t0w, [rdi, rcx]
    cmp eax, t0w
    b.ne 8f
    add rcx, rcx, #1
    b 5b
6:  mov eax, #0
    ldrb t0w, [rsi, rcx]
    cmp t0w, #0
    cset t0w, eq
    bfi rax, t0, #0, #8
    ret
7:  mov eax, #-1
    ret
8:  ldrb eax, [rsi], #1
    cbnz eax, 8b
    b 4b

# SmolLM3: the reasoning, opened and closed, where the request has none.  Clobbers rax, rcx, rsi.
dc_smnone:
    PUSH x30
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, 1f
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    LA rsi, dc_nl2
    bl pb_cstr
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    LA rsi, dc_nl
    POP x30
    b pb_cstr
1:  POP x30
    ret

# Granite 4.2: the text of the earlier answer rbx, r14 = the last question of the talk (0:
# none).  The reasoning it came with stands before an answer behind that question; every other
# one has <think></think> there, and nothing of what lies before its last </think>.  Where a
# text has one of the two marks alone, or both behind the last question, the template leaves
# it as it is, and so they are letters.  -> r12 = where the text begins behind the reasoning.
# Clobbers all caller-saved registers and r13.
dc_past:
    PUSH x30
    mov r13d, #0
    mov rsi, rbx
    LA rdi, k_reasoning_content
    bl js_get
    cbz rax, 1f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 1f
    mov r13, rax                    // r13 = the reasoning, or 0: a text of white space is none
    mov rsi, rax
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    mov rcx, rdi
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl dc_bare
    cmp rsi, rcx
    b.lo 1f
    mov r13d, #0
1:  adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    cbz r13, 3f
    cmp rbx, r14
    b.lo 2f
    LA rsi, dc_nl                   // behind the last question: the reasoning
    bl pb_cstr
    mov rsi, r13
    bl pb_str
    LA rsi, dc_nl
    bl pb_cstr
    bl .Ldc_end
    LA rsi, dc_nl
    bl pb_cstr
    bl dc_content
    b 6f
2:  bl .Ldc_end                     // before it a line feed is left of it
    LA rsi, dc_nl
    bl pb_cstr
    bl dc_content
    b 5f
3:  bl .Ldc_end
    bl dc_content
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 9f
    LA rdi, dc_t_think
    bl .Ldc_has
    cset eax, ne
    mov r13d, eax
    LA rdi, dc_t_ethink
    bl .Ldc_has
    cset eax, ne
    adds r13d, r13d, eax
    b.eq 6f                         // neither mark
    cmp r13d, #2
    b.ne 4f
    cmp rbx, r14
    b.lo 5f
4:  sub r15, r12, #10               // the text alone, where the two tokens stood
    mov r12, r15
    bl dc_content
    mov rdi, r12
    b .Ldc_trim_in
5:  adrp t1, pb_over                // what lies behind the last </think>
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 9f
    mov r13, r12
51: mov rsi, r13
    mov rdx, r15
    LA rdi, dc_t_ethink
    bl mem_find
    cbz rax, 52f
    add r13, rax, #8
    b 51b
52: mov rsi, r13
    mov rcx, r15
    sub rcx, rcx, r13
    mov rdi, r12
    REP_MOVSB
    mov r15, rdi
6:  adrp t1, pb_over                // without the white space at its end
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 9f
    mov rsi, r12
    mov rcx, r15
    bl dc_bare
    cmp rsi, rcx                    // (all of it is white)
    csel rcx, r12, rcx, eq
    mov r15, rcx
9:  POP x30
    ret
.Ldc_end:
                                    // the token </think>, r12 = where the text behind it begins
    PUSH x30
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    mov r12, r15
    POP x30
    ret

# SmolLM3's system turn in the place of the text r12 .. r15, the system text of the request (or
# nothing).  /think or /no_think in it has the last word on the reasoning, but for an answer that
# must be JSON and for a decision, which have none; /system_override leaves out all but the text.  As in the template the
# turn is ended by nothing unless the text says /system_override.  Clobbers all caller-saved registers.
dc_smhead:
    PUSH x30
    adrp t1, pb_over
    ldr t0, [t1, :lo12:pb_over]
    cbnz t0, 9f
    mov rax, r15
    sub rax, rax, r12
    cmp rax, #12582912
    b.hi 8f
    PUSH r13
    PUSH r14
    LA rdi, dc_t_no
    bl .Ldc_has
    b.ne 1f
    LA rdi, dc_t_yes
    bl .Ldc_has
    b.eq 2f
    bl sy_is                        // it asks for reasoning
    b.ne 2f
    adrp t1, jc_on
    ldr t0, [t1, :lo12:jc_on]
    cbnz t0, 2f
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbnz t0w, 2f
    mov t0w, #1
    adrp t1, th_eff
    str t0w, [t1, :lo12:th_eff]
    mov t0w, #1
    adrp t1, in_think
    str t0w, [t1, :lo12:in_think]
    LA rax, th_key
    b 11f
1:  adrp t0, th_eff                 // it asks for none
    str wzr, [t0, :lo12:th_eff]
    adrp t0, in_think
    str wzr, [t0, :lo12:in_think]
    LA rax, lit28
11: adrp t0, fl_lit
    str rax, [t0, :lo12:fl_lit]
2:  LA rdi, dc_t_over
    bl .Ldc_has
    cset t0w, ne
    bfi rax, t0, #0, #8
    uxtb r13d, eax                  // r13 = 1: the text alone
    mov rsi, r12                    // the text goes to tmp .. r14
    mov rcx, r15
    sub rcx, rcx, r12
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    REP_MOVSB
    mov r14, rdi
    mov r15, r12
    LA rdi, dc_t_no
    bl dc_drop
    LA rdi, dc_t_yes
    bl dc_drop
    bl .Ldc_right
    mov eax, #0
    bl dc_open
    cbz r13d, 3f
    LA rdi, dc_t_over
    bl dc_drop
    bl .Ldc_right
    bl .Ldc_given
    bl dc_close
    b 7f
3:  LA rsi, dc_sm1
    bl pb_cstr
    bl dc_today
    LA rsi, dc_sm2
    bl pb_cstr
    LA rsi, dc_t_yes
    LA rax, dc_t_no
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cmp t0w, #0
    csel rsi, rax, rsi, eq
    bl pb_cstr
    LA rsi, dc_sm3
    bl pb_cstr
    adrp t1, tmp
    ldr t0, [t1, :lo12:tmp]
    cmp r14, t0
    b.eq 4f
    bl .Ldc_given
    b 6f
4:  LA rsi, dc_sm4
    bl pb_cstr
    adrp t1, th_eff
    ldr t0w, [t1, :lo12:th_eff]
    cbz t0w, 6f
    LA rsi, dc_sm5
    bl pb_cstr
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    LA rsi, dc_sm6
    bl pb_cstr
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    LA rsi, dc_sm7
    bl pb_cstr
6:  LA rsi, dc_nl2
    bl pb_cstr
7:  POP r14
    POP r13
9:  POP x30
    ret
8:  mov t0, #1
    adrp t1, pb_over
    str t0, [t1, :lo12:pb_over]
    POP x30
    ret
.Ldc_has:
                                    // is the text rdi in r12 .. r15?  ZF clear = yes
    PUSH x30
    mov rsi, r12
    mov rdx, r15
    bl mem_find
    cmp rax, #0
    POP x30
    ret
.Ldc_given:
                                    // tmp .. r14 to the prompt
    PUSH x30
    bl pb_guard
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    mov rcx, r14
    sub rcx, rcx, rsi
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    POP x30
    ret
.Ldc_right:
                                    // tmp .. r14 without the white space at its end
    PUSH x30
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    mov rcx, r14
    bl dc_bare
    cmp rsi, rcx                    // (all of it is white)
    adrp t1, tmp
    ldr t0, [t1, :lo12:tmp]
    csel rcx, t0, rcx, eq
    mov r14, rcx
    POP x30
    ret

# The text tmp .. r14 without the text rdi in it, wherever that stands, as Python's replace -> r14 = its new end.
# Clobbers rax, rcx, rdx, rsi, rdi, r8, r9, r10.
dc_drop:
    PUSH x30
    mov rsi, rdi
    bl cstr_len
    mov r10, rdx                    // r10 = its length
    adrp t0, tmp                    // r9 = the end of what is kept
    ldr r9, [t0, :lo12:tmp]
    mov rsi, r9
1:  PUSH rsi
    mov rdx, r14
    bl mem_find
    POP rsi
    mov rcx, rax
    cmp rax, #0
    csel rcx, r14, rcx, eq
    sub rcx, rcx, rsi               // up to the next of them, or to the end
    PUSH rdi
    mov rdi, r9
    REP_MOVSB
    mov r9, rdi
    POP rdi
    cbz rax, 2f
    add rsi, rax, r10
    b 1b
2:  mov r14, r9
    POP x30
    ret

# The header of a turn of Llama 3 or Granite, rsi = the role's name.  Clobbers rax, rcx, rsi.
dc_head:
    PUSH x30
    PUSH rsi
    adrp t0, id_im_start
    ldr eax, [t0, :lo12:id_im_start]
    bl pb_special
    POP rsi
    bl pb_cstr
    adrp t0, dnc_eh
    ldr rax, [t0, :lo12:dnc_eh]
    POP x30
    b pb_special

# The day rax since 1970-01-01 -> rdi = the day of its month, r8 = the month, 0 January .. 11 December, r9 = the year.  Clobbers rax, rcx,
# rdx, rsi.
dc_civil:
    add rax, rax, #716800           // days since 0000-03-01
    add rax, rax, #2668
    mov edx, #0
    movz ecx, #0x3ab1
    movk ecx, #0x2, lsl #16
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    mov t0, #400                    // r9 = the year, rdx = the day of its 400 years
    mul r9, rax, t0
    mov rdi, rdx
    mov rsi, rdx                    // year of them: (d - d/1460 + d/36524 - d/146096) / 365
    mov rax, rdi
    mov edx, #0
    mov ecx, #1460
    udiv rax, rax, rcx
    sub rsi, rsi, rax
    mov rax, rdi
    mov edx, #0
    mov ecx, #36524
    udiv rax, rax, rcx
    add rsi, rsi, rax
    mov rax, rdi
    mov edx, #0
    movz ecx, #0x3ab0
    movk ecx, #0x2, lsl #16
    udiv rax, rax, rcx
    sub rsi, rsi, rax
    mov rax, rsi
    mov edx, #0
    mov ecx, #365
    udiv rax, rax, rcx
    add r9, r9, rax
    mov t0, #365                    // the day of the year from 1 March:
    mul rcx, rax, t0
    sub rdi, rdi, rcx               // d - (365 y + y/4 - y/100)
    mov rcx, rax
    lsr rcx, rcx, #2
    sub rdi, rdi, rcx
    mov edx, #0
    mov ecx, #100
    udiv rax, rax, rcx
    add rdi, rdi, rax
    add rax, rdi, rdi, lsl #2       // month from March: (5 d + 2) / 153
    add rax, rax, #2
    mov edx, #0
    mov ecx, #153
    udiv rax, rax, rcx
    mov r8, rax                     // r8 = 0 March .. 11 February
    mov t0, #153
    mul rax, rax, t0
    add rax, rax, #2
    mov edx, #0
    mov ecx, #5
    udiv rax, rax, rcx
    sub rdi, rdi, rax
    add rdi, rdi, #1                // rdi = the day of the month
    add r8, r8, #2
    cmp r8, #12
    b.lo 1f
    sub r8, r8, #12
    add r9, r9, #1
1:  ret

# "Today Date" of the template: today (UTC), as "28 Dec 2026", or the date it has for a
# program without a clock; Granite's "December 28, 2026", SmolLM3's "28 December 2026" and Mistral's "2026-12-28", or the day before that.  Clobbers rax, rcx, rdx, rsi, rdi, r8, r9.
dc_today:
    PUSH x30
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cmp t0, #2
    LA rsi, dc_date2
    b.hs 199f
    POP x30
    b pb_cstr
199:
    adrp t0, created
    ldr rax, [t0, :lo12:created]
    mov edx, #0
    movz ecx, #0x5180
    movk ecx, #0x1, lsl #16
    udiv rax, rax, rcx
    adrp t1, mi_ago
    ldr t0, [t1, :lo12:mi_ago]
    sub rax, rax, t0
    bl dc_civil
    sub sp, sp, #32
    mov rax, rdi
    mov edx, #0
    mov ecx, #10
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add eax, eax, #'0'
    add edx, edx, #'0'
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cmp t0, #2
    b.hi 2f
    strb eax, [sp]
    strb edx, [sp, #1]
    mov t0w, #' '
    strb t0w, [sp, #2]
    LA rcx, dc_months
    add rax, r8, r8, lsl #1
    ldrh edx, [rcx, rax]
    strh edx, [sp, #3]
    add t0, rcx, rax
    ldrb edx, [t0, #2]
    strb edx, [sp, #5]
    mov t0w, #' '
    strb t0w, [sp, #6]
    add rdi, sp, #7
11: mov rax, r9
    bl fmt_u64
    strb wzr, [rdi]
    mov rsi, sp
    bl pb_cstr
    add sp, sp, #32
    POP x30
    ret
2:  adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cmp t0, #5
    b.eq 7f
    uxtb ecx, edx                   // the month with its whole name (at the most 18 bytes and a 0)
    lsl ecx, ecx, #8
    bfi ecx, eax, #0, #8            // cx = the two digits of the day
    LA rsi, dc_longm
    b 4f
3:  add rsi, rsi, #1
    ldrb t0w, [rsi, #-1]
    cbnz t0w, 3b
    sub r8, r8, #1
4:  cbnz r8, 3b
    mov rdi, sp
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cmp t0, #3
    b.eq 5f
    strh ecx, [rdi]
    mov t0w, #' '
    strb t0w, [rdi, #2]
    add rdi, rdi, #3
5:  ldrb eax, [rsi]
    cbz eax, 6f
    strb eax, [rdi]
    add rsi, rsi, #1
    add rdi, rdi, #1
    b 5b
6:  mov t0w, #' '
    strb t0w, [rdi]
    add rdi, rdi, #1
    adrp t1, dnc_date
    ldr t0, [t1, :lo12:dnc_date]
    cmp t0, #3
    b.ne 11b
    strh ecx, [rdi]
    mov t0w, #0x202c                // ", "
    strh t0w, [rdi, #2]
    add rdi, rdi, #4
    b 11b
7:  strb eax, [sp, #8]              // 2026-12-30, as Mistral's have it
    strb edx, [sp, #9]
    strb wzr, [sp, #10]
    mov rax, r9                     // (four digits)
    mov rdi, sp
    PUSH r8
    bl fmt_u64
    POP r8
    mov t0w, #'-'
    strb t0w, [sp, #4]
    add rax, r8, #1
    mov edx, #0
    mov ecx, #10
    udiv t0, rax, rcx
    msub rdx, t0, rcx, rax
    mov rax, t0
    add t0w, eax, #'0'
    bfi rax, t0, #0, #8
    add t0w, edx, #'0'
    bfi rdx, t0, #0, #8
    strb eax, [sp, #5]
    strb edx, [sp, #6]
    mov t0w, #'-'
    strb t0w, [sp, #7]
    mov rsi, sp
    bl pb_cstr
    add sp, sp, #32
    POP x30
    ret

# The answer of an earlier turn, as Qwen3's template gives it back: the text from r12 to
# r15, rbx = its message, r14 = the last question.  Its reasoning is reasoning_content, or
# what stands in the text before </think>.  An answer before the last question loses it.
# Clobbers all caller-saved registers and r13.
dc_hist:
    PUSH x30
    mov rax, r15
    sub rax, rax, r12
    cmp rax, #12582912
    b.hi 8f
    PUSH xzr                        // [rsp] = the bytes of the reasoning
    adrp t0, dnc_some
    str xzr, [t0, :lo12:dnc_some]
    mov r13, r12                    // r13 = the content
    mov rsi, rbx
    LA rdi, k_reasoning_content
    bl js_get
    cbz rax, 1f
    ldrb t0w, [rax]
    cmp t0w, #'"'
    b.ne 1f
    mov rsi, rax
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    bl js_str
    mov rcx, rdi
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    bl dc_asked
    bl dc_strip
    b 5f
1:  adrp t1, dnc_says
    ldr t0, [t1, :lo12:dnc_says]
    cbnz t0, 6f
    strb wzr, [r15]
    mov rsi, r12
    mov rdx, r15
    LA rdi, dc_t_ethink
    bl mem_find
    cbz rax, 6f
    mov rcx, rax                    // rcx = the end of the reasoning,
    mov r9, r12                     // r9 = its start: behind the last <think> before that
2:  mov rsi, r9
    mov rdx, rcx
    PUSH rcx
    LA rdi, dc_t_think
    bl mem_find
    POP rcx
    cbz rax, 3f
    add r9, rax, #7
    b 2b
3:  add r13, rcx, #8                // the content: behind the last </think>
4:  mov rsi, r13
    mov rdx, r15
    PUSH rcx
    LA rdi, dc_t_ethink
    bl mem_find
    POP rcx
    cbz rax, 41f
    add r13, rax, #8
    b 4b
41: cmp r13, r15                    // without the line feeds before it
    b.hs 42f
    ldrb t0w, [r13]
    cmp t0w, #10
    b.ne 42f
    add r13, r13, #1
    b 41b
42: mov rsi, r9
    bl dc_strip
    add rcx, rcx, rsi
    bl dc_asked
    sub rcx, rcx, rsi
5:  str rcx, [sp]                   // rsi, rcx = the reasoning without line feeds around it
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    cmp rsi, rdi
    b.eq 51f
    REP_MOVSB                       // (to a lower address or another buffer)
51:
6:  mov eax, #0
    cmp r13, r15
    cset t0w, lo
    bfi rax, t0, #0, #8
    adrp t0, dh_some                // (as the text is before it loses line feeds below)
    str rax, [t0, :lo12:dh_some]
    adrp t1, dnc_keeps
    ldr t0, [t1, :lo12:dnc_keeps]
    cbnz t0, 61f
    cmp rbx, r14                    // before the last question: the content alone
    b.ls 7f
    adrp t1, dnc_opened
    ldr t0, [t1, :lo12:dnc_opened]
    cbnz t0, 61f                    // (one template has them in every answer behind it)
    adrp t1, dnc_some
    ldr t0, [t1, :lo12:dnc_some]
    cbnz t0, 61f
    mov rsi, rbx                    // behind it: the last message always has the marks
    bl js_next
    cbnz rax, 7f
61: cmp r13, r15
    b.hs 62f
    ldrb t0w, [r13]
    cmp t0w, #10
    b.ne 62f
    add r13, r13, #1
    b 61b
62: mov rcx, r15                    // the content behind the reasoning in tmp, then both to
    sub rcx, rcx, r13               // the prompt between the marks
    PUSH rcx
    mov rsi, r13
    adrp t0, tmp
    ldr rdi, [t0, :lo12:tmp]
    ldr t0, [sp, #16]
    add rdi, rdi, t0
    REP_MOVSB
    mov r15, r12
    adrp t0, id_think
    ldr eax, [t0, :lo12:id_think]
    bl pb_special
    LA rsi, dc_nl
    bl pb_cstr
    adrp t0, tmp
    ldr rsi, [t0, :lo12:tmp]
    ldr rcx, [sp, #16]
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    PUSH rsi
    LA rsi, dc_nl
    bl pb_cstr
    adrp t0, id_ethink
    ldr eax, [t0, :lo12:id_ethink]
    bl pb_special
    LA rsi, dc_nl2
    bl pb_cstr
    POP rsi
    POP rcx
    mov rdi, r15
    REP_MOVSB
    mov r15, rdi
    add sp, sp, #16
    POP x30
    ret
7:  mov rsi, r13
    mov rcx, r15
    sub rcx, rcx, r13
    mov rdi, r12
    cmp rsi, rdi
    b.eq 71f
    REP_MOVSB
    mov r15, rdi
71: add sp, sp, #16
    POP x30
    ret
8:  mov t0, #1                      // so long a text does not fit
    adrp t1, pb_over
    str t0, [t1, :lo12:pb_over]
    POP x30
    ret

# Has the answer reasoning, by its text from rsi to rcx?  -> dnc_some.  One version of the
# template asks whether the text is empty, another whether it is white.  Clobbers rax, rdx, r8, r9.
dc_asked:
    PUSH x30
    PUSH rsi
    PUSH rcx
    adrp t1, dnc_blank
    ldr t0, [t1, :lo12:dnc_blank]
    cbz t0, 1f
    bl dc_bare
1:  mov eax, #0
    cmp rsi, rcx
    cset t0w, lo
    bfi rax, t0, #0, #8
    adrp t0, dnc_some
    str rax, [t0, :lo12:dnc_some]
    POP rcx
    POP rsi
    POP x30
    ret

# The text from rsi to rcx without the line feeds around it, or with one template without the
# white space -> rsi, rcx = its length.  Clobbers rax, rdx, r8, r9.
dc_strip:
    PUSH x30
    adrp t1, dnc_opened
    ldr t0, [t1, :lo12:dnc_opened]
    cbz t0, 1f
    bl dc_bare
1:  cmp rsi, rcx
    b.hs 3f
    ldrb t0w, [rcx, #-1]
    cmp t0w, #10
    b.ne 2f
    sub rcx, rcx, #1
    b 1b
2:  ldrb t0w, [rsi]
    cmp t0w, #10
    b.ne 3f
    add rsi, rsi, #1
    b 2b
3:  sub rcx, rcx, rsi
    POP x30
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
    PUSH x30
    PUSH rbx
    PUSH r12
    PUSH r13
    PUSH r14
    PUSH r15
    bl sy_is
    cset eax, ne
    mov r15d, eax                   // r15 = 1: a decision
    adrp t0, ids
    ldr r8, [t0, :lo12:ids]
    LA rbx, dnc_slots
    adrp t0, dnc_nsl
    ldr r9, [t0, :lo12:dnc_nsl]
    mov r12, rbx                    // r12 = the best place, r13 = what it shares
    mov r13, #-1
    mov r14, rbx                    // r14 = the oldest, r11 = its age.  For a decision a place with a
    mov r11, #-1                    // conversation is younger than any other
1:  ldr rcx, [rbx, #DS_N]
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    cmp rcx, t0
    adrp t1, n_ids
    ldr t0, [t1, :lo12:n_ids]
    csel rcx, t0, rcx, hi
    ldr rsi, [rbx, #DS_IDS]
    mov eax, #0
2:  cmp rax, rcx
    b.hs 3f
    ldr edx, [rsi, rax, lsl #2]
    ldr t0w, [r8, rax, lsl #2]
    cmp edx, t0w
    b.ne 3f
    add rax, rax, #1
    b 2b
3:  adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cbz t0, 30f
    adrp t0, n_ids                  // (one token at the least is read)
    ldr rcx, [t0, :lo12:n_ids]
    sub rcx, rcx, #1
    cmp rax, rcx
    csel rax, rcx, rax, hi
    ldr rdi, [rbx]
    bl dl_legal
30: cmp rax, r13
    b.lt 4f
    b.gt 31f                        // of two that share as much, one that the prompt continues
    ldr t0, [rbx, #DS_N]
    cmp rax, t0
    b.eq 31f
    ldr t0, [rbx, #DS_P]
    cmp rax, t0
    b.lo 4f
31: mov r13, rax
    mov r12, rbx
4:  ldr rax, [rbx, #DS_AGE]
    cbz rax, 41f
    mov rcx, r15
    ldr t0, [rbx, #DS_Q]
    subs rcx, rcx, t0
    b.le 41f
    orr rax, rax, #0x4000000000000000
41: cmp rax, r11
    csel r14, rbx, r14, lo
    csel r11, rax, r11, lo
    add rbx, rbx, #DS_SIZE
    subs r9, r9, #1
    b.ne 1b
    adrp t0, n_shared
    str r13, [t0, :lo12:n_shared]
    adrp t1, dl_n
    ldr t0, [t1, :lo12:dl_n]
    cbz t0, 5f
    cbnz r13, 8f
    b 7f
5:  mov rax, r13
    ldr t0, [r12, #DS_N]
    cmp rax, t0
    b.eq 8f
    ldr t0, [r12, #DS_P]
    cmp rax, t0
    b.hs 8f
    cmp r14, r12
    b.eq 8f
    cbz r13, 7f
    ldr rsi, [r12, #DS_IDS]         // the common beginning: its tokens,
    ldr rdi, [r14, #DS_IDS]
    mov rcx, r13
    REP_MOVSD
    adrp t0, dn_v+V_NB*8            // and the cells of every head, keys and values
    ldr r8, [t0, :lo12:dn_v+V_NB*8]
    add r8, r8, r8
    adrp t0, dn_ctx
    ldr r9, [t0, :lo12:dn_ctx]
    adrp t1, dn_dim+DM_H*8
    ldr t0, [t1, :lo12:dn_dim+DM_H*8]
    mul r9, r9, t0
    add r9, r9, r9                  // r9 = bytes from a head to the next
5:  ldr rax, [r12]
    add t0, rax, r8, lsl #3
    ldr r10, [t0, #-8]
    ldr rax, [r14]
    add t0, rax, r8, lsl #3
    ldr r11, [t0, #-8]
    adrp t0, dn_v+V_KV*8
    ldr rdx, [t0, :lo12:dn_v+V_KV*8]
6:  mov rsi, r10
    mov rdi, r11
    mov rcx, r13
    adrp t1, dn_dim+DM_H*8
    ldr t0, [t1, :lo12:dn_dim+DM_H*8]
    mul rcx, rcx, t0
    REP_MOVSW
    add r10, r10, r9
    add r11, r11, r9
    subs rdx, rdx, #1
    b.ne 6b
    subs r8, r8, #1
    b.ne 5b
7:  mov r12, r14
8:  adrp t0, n_ids                  // one token at the least is read: for its logits
    ldr rax, [t0, :lo12:n_ids]
    sub rax, rax, #1
    cmp r13, rax
    csel r13, rax, r13, hi
    str r13, [r12, #DS_N]
    adrp t0, dn_past
    str r13, [t0, :lo12:dn_past]
    adrp t1, dnc_tpl
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_PLAIN
    b.lo 81f
    adrp t0, pl_at                  // (there pl_ready has counted them)
    ldr rax, [t0, :lo12:pl_at]
    b 10f
81: adrp t0, ids                    // the last message mark: the answer's turn
    ldr rsi, [t0, :lo12:ids]
    adrp t0, id_im_start
    ldr edx, [t0, :lo12:id_im_start]
    adrp t1, dnc_tpl                // (an answer has another mark there than a question, as with Mistral's)
    ldr t0, [t1, :lo12:dnc_tpl]
    cmp t0, #DT_DEEP
    b.lo 9f
    adrp t0, dnc_eh
    ldr edx, [t0, :lo12:dnc_eh]
9:  ldr t0w, [rsi, rax, lsl #2]
    cmp t0w, edx
    b.eq 10f
    subs rax, rax, #1
    b.pl 9b
    mov eax, #0
10: str rax, [r12, #DS_P]
    adrp t1, dnc_clock
    ldr t0, [t1, :lo12:dnc_clock]
    add t0, t0, #1
    adrp t2, dnc_clock
    str t0, [t2, :lo12:dnc_clock]
    adrp t0, dnc_clock
    ldr rax, [t0, :lo12:dnc_clock]
    str rax, [r12, #DS_AGE]
    str r15, [r12, #DS_Q]
    adrp t0, dnc_cur
    str r12, [t0, :lo12:dnc_cur]
    ldr rsi, [r12]
    LA rdi, dn_lt
    adrp t0, dn_v+V_NB*8
    ldr rcx, [t0, :lo12:dn_v+V_NB*8]
9:  ldr rax, [rsi]
    str rax, [rdi, #(L_CK*8)]
    ldr rax, [rsi, #8]
    str rax, [rdi, #(L_CV*8)]
    add rsi, rsi, #16
    add rdi, rdi, #(1 << L_SHIFT)
    subs rcx, rcx, #1
    b.ne 9b
    mov rax, r13
    POP r15
    POP r14
    POP r13
    POP r12
    POP rbx
    POP x30
    ret
