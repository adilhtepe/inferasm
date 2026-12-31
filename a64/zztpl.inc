# AArch64.  Written by tools/a64/port.py from src/zztpl.inc.
# The chat templates the server knows (src/zzchat.s, D113), written by tools/chat_templates.py:
# 429 hashes of 48 bits, each with 16 bits that say what the form of the prompt is.  A name is
# that of the most downloaded repository with the template, for those of 100,000 and more.
    .quad 0x005a5fcf1edd0402
    .quad 0x0062f2f973b20020
    .quad 0x0071d6b07d89a002
    .quad 0x0072b8b04bc9840a
    .quad 0x00c1ae7e83480802
    .quad 0x011d95a6ba548002  // bartowski/Qwen_Qwen3-8B-GGUF
    .quad 0x0490f8d003720021
    .quad 0x052151874ffd8010
    .quad 0x05221ab2ac5d8010
    .quad 0x053c0345f9390000
    .quad 0x056de8b55a3f1088  // tests/dnchat_check.py: Granite 4
    .quad 0x068c71f4e90c0021
    .quad 0x06abcbf278538865
    .quad 0x06d175778e7e0000
    .quad 0x0728e05857208002
    .quad 0x07a9286a1f210039
    .quad 0x07fdc497db01ae61
    .quad 0x08131dc6c5650865
    .quad 0x08f5e225d89a0802  // tests/dnchat_check.py: SmolLM3
    .quad 0x09281de34bd20000
    .quad 0x0a01800d6ec30000
    .quad 0x0a906b6c3f8b8800  // unsloth/Qwen3-Coder-30B-A3B-Instruct-GGUF
    .quad 0x0aa998a60c310000  // limloop/MN-12B-LucidFaun-RP-RU-GGUF
    .quad 0x0aaef265a4ae881c  // tests/dntool_check.py: Coder, JSON lists
    .quad 0x0ac29b9538e28039  // bartowski/Llama-3.2-3B-Instruct-GGUF
    .quad 0x0ae406bd6fd80021
    .quad 0x0b219ac78f970061
    .quad 0x0cabcc19a9f89080  // taronaeo/Granite-4.1-8B-BE-GGUF
    .quad 0x0e60067a55370021  // bartowski/L3-8B-Stheno-v3.2-GGUF
    .quad 0x0f0e220511601000
    .quad 0x0f2ff9a287658865
    .quad 0x104a4b13144d8029  // bartowski/Meta-Llama-3.1-70B-Instruct-GGUF
    .quad 0x1197f89dab7b8865  // tests/dntool_check.py: Mistral, A
    .quad 0x121f975036470000
    .quad 0x12d50e9f86738002
    .quad 0x12f6ef9860d01104
    .quad 0x139065b138d60869  // mradermacher/Mistral-Nemo-2407-12B-Thinking-Claude-Gemini-GPT5.2-Uncensored-HERETIC-GGUF
    .quad 0x13a1446947430082  // tests/dnchat_check.py: Qwen3, not closed
    .quad 0x13af95b9c8308402
    .quad 0x146005f80cde8002
    .quad 0x14b5377ff1fb8010  // bartowski/QwQ-32B-Preview-GGUF
    .quad 0x152674b519338010
    .quad 0x159bbf5d6bee8406  // mradermacher/Ornith-1.5-9B-uncensored-GGUF
    .quad 0x1648168b80030000
    .quad 0x165f9970a0a00875  // tests/dnchat_check.py: Mistral, one date, its text turned
    .quad 0x16a79f5a6d1b8000  // bartowski/Qwen2.5-7B-Instruct-GGUF
    .quad 0x16df8fc8bc7d8002  // unsloth/Qwen3-1.7B-GGUF
    .quad 0x16fc3d8513879088  // tests/dntool_check.py: Granite 4
    .quad 0x187a4849ca690000
    .quad 0x19a0b6907b990825  // tests/dnchat_check.py: Mistral
    .quad 0x1b503dcd39200000
    .quad 0x1c48649505eb840a
    .quad 0x1d5a4c6ba4b48002  // tests/dntool_check.py: Qwen3
    .quad 0x1dc6bea9c8f60000
    .quad 0x20783e9d9416ac61
    .quad 0x209d604d7c3a1004
    .quad 0x20af8d50232e8402
    .quad 0x2102d2c0ef680020  // tests/dnchat_check.py: 64 marks
    .quad 0x213b61a780b988e5  // bartowski/mistralai_Devstral-Small-2-24B-Instruct-2512-GGUF
    .quad 0x21da52a426e18c65  // lmstudio-community/Devstral-Small-2507-GGUF, its text turned
    .quad 0x21e4e8469ad140ab  // tests/dnchat_check.py: DeepSeek-R1-0528
    .quad 0x23855c6077e38402
    .quad 0x23b518f1ab3e0835  // tests/dnchat_check.py: Mistral, an empty default that is none, its text turned
    .quad 0x25c53352722a8102  // Qwen/Qwen3-4B-GGUF
    .quad 0x26ae73662fbc8039
    .quad 0x26dd310cc9a90000
    .quad 0x280ceee220a58496
    .quad 0x289bbd6e4bbf8010
    .quad 0x28d4a94ae01d0000
    .quad 0x29da796d3dee0416
    .quad 0x29f0cc211e1d88e5  // unsloth/Ministral-3-8B-Instruct-2512-GGUF, its text turned
    .quad 0x29fb81d749318002  // openbmb/MiniCPM-o-4_5-gguf
    .quad 0x2aada27458ba0845  // c4tdr0ut/TEST-Q, its text turned
    .quad 0x2bdb6446f8d30000
    .quad 0x2bfdb7aa97548002  // Qwen/Qwen3-Embedding-0.6B-GGUF
    .quad 0x2c7323363f3e8865  // bartowski/mistralai_Devstral-Small-2-24B-Instruct-2512-GGUF, its text turned
    .quad 0x2d625bf39ada8402
    .quad 0x2d9d10c6da86082d  // tests/dnchat_check.py: Mistral, SPM, the first alone
    .quad 0x2da5eccea9600802  // ggml-org/SmolLM3-3B-GGUF
    .quad 0x2db8fd8317750000
    .quad 0x2df99330401f8010
    .quad 0x2ec5e58555f68482  // tests/dntool_check.py: Qwen3.5, JSON values
    .quad 0x2f9dbe7983da8092
    .quad 0x2fb13bb989dc8e65  // bartowski/mistralai_Mistral-Small-3.2-24B-Instruct-2506-GGUF
    .quad 0x2fdbf226f2fca865  // mradermacher/Neural-v1.1-24B-GGUF, its text turned
    .quad 0x3082833c4b5f0865  // bartowski/mistralai_Mistral-Small-3.1-24B-Instruct-2503-GGUF, its text turned
    .quad 0x30f25cd43b088a65
    .quad 0x3140a41367a38010
    .quad 0x315a7fa46cfc40bb  // tests/dnchat_check.py: DeepSeek-R1-0528, Unsloth's
    .quad 0x31b4fe9fbbb988e5  // asura625/tpn005-k2, its text turned
    .quad 0x31e33d74e4c60000  // Mungert/OpenReasoning-Nemotron-32B-GGUF
    .quad 0x31fbfef64c528008  // Qwen/Qwen2.5-1.5B-Instruct-GGUF
    .quad 0x3206d614bd9d88e5  // unsloth/Ministral-3-8B-Reasoning-2512-GGUF, its text turned
    .quad 0x32844fd43eab0021
    .quad 0x32b1368470340000
    .quad 0x32ed7ba71f718082
    .quad 0x35b09d9946b98010
    .quad 0x35c78ab8d7d58000
    .quad 0x364c3119b48f0865  // mradermacher/Eldrinox-24B-v1-i1-GGUF, its text turned
    .quad 0x368f4c34b8558039
    .quad 0x36cf91f726f50925  // tests/dnchat_check.py: Mistral, Unsloth's
    .quad 0x36f274c37b240000
    .quad 0x3751fe8ea4848000  // janhq/Jan-v3.5-4B-gguf
    .quad 0x37abf7ce47420416
    .quad 0x385a3c9555918002
    .quad 0x385d0f595d150845  // c4tdr0ut/TEST-Q
    .quad 0x38c986fe2c950000
    .quad 0x397641a5de2b0021  // tests/dnchat_check.py: Llama 3
    .quad 0x397f4e6b43dd0000
    .quad 0x3cd60d7495548865
    .quad 0x3d2420993ec98039  // tests/dntool_check.py: Llama 3.2
    .quad 0x3da2a7a65443a002
    .quad 0x3ebd0efcf5ca8010
    .quad 0x3f2eab76f5bb0000
    .quad 0x3f42354482240000
    .quad 0x3f4c5c9e729a8402
    .quad 0x3ffdcf3b3eae0000
    .quad 0x407bbcdeb6278402  // jinaai/jina-embeddings-v5.1-omni-small-text-matching-GGUF
    .quad 0x4156e2e4dd6b0000
    .quad 0x41699ae9fe4b0865
    .quad 0x41ff7a517fba0825  // tests/dnchat_check.py: Mistral, an empty default
    .quad 0x420e772d4309ac61
    .quad 0x4218cd0962e80865  // zerofata/MS3.2-PaintedFantasy-v4.1-24B-GGUF, its text turned
    .quad 0x424f1ab50ac40869  // tests/dnchat_check.py: Nemo, blanks
    .quad 0x42d49ec2a23fac61  // bartowski/Mistral-Nemo-Instruct-2407-GGUF
    .quad 0x42f87400de630825  // tests/dnchat_check.py: Mistral, SPM
    .quad 0x43dc6588d2198482
    .quad 0x460e5e34f2a38002
    .quad 0x463d664d3088888c
    .quad 0x47284223f9b98e65  // tests/dntool_check.py: Mistral, nine
    .quad 0x476ad79bd8698009
    .quad 0x47c06089cf568865  // mradermacher/Tiamat-24B-Magistral-PaperWitch-heresy-i1-GGUF, its text turned
    .quad 0x4800521016850082
    .quad 0x49bbd7e89b988804
    .quad 0x4a99b26513ea8002
    .quad 0x4abe05ee7f438019
    .quad 0x4c91e53b42b20000
    .quad 0x4e97690f50ba8e65  // bartowski/mistralai_Mistral-Small-3.2-24B-Instruct-2506-GGUF, its text turned
    .quad 0x4eecf9040c080000
    .quad 0x4f059336a878848e
    .quad 0x4f22a132bd25a865  // tests/dntool_check.py: Mistral, last nine
    .quad 0x4f23775ed1190000  // bartowski/TheDrummer_Big-Alice-28B-v1-GGUF
    .quad 0x4fb7fde7e91b8402
    .quad 0x50368080b97a8000  // tests/dntool_check.py: Qwen2.5, SPM
    .quad 0x515df9e5e2da0000
    .quad 0x51d59a727d4a041e  // tests/dnchat_check.py: Qwen3.8, merged
    .quad 0x52642d07ab060020  // tests/dnchat_check.py: ChatML, SPM
    .quad 0x534cbc76aaaa1106
    .quad 0x53552e4eae25848a  // mradermacher/DeepSeek-V4-Pro-Qwen3.5-4B-UNCENSORED-heretic-GGUF
    .quad 0x546ba1ef6e690002
    .quad 0x54ecc047f0c88a65  // tests/dntool_check.py: Mistral, says how
    .quad 0x56140b7775310825  // tests/dnchat_check.py: Mistral, an empty default, its text turned
    .quad 0x56b9efae1d1c8102  // tests/dntool_check.py: Qwen3, held marks
    .quad 0x573de85860c6840e  // ornith-ai/Ornith-1.5-9B-GGUF
    .quad 0x577b931d55e08e65  // bartowski/mistralai_Mistral-Small-3.2-24B-Instruct-2506-GGUF, its text turned
    .quad 0x5831f4351c070802
    .quad 0x591af3937f030825  // tests/dnchat_check.py: Mistral, a default text
    .quad 0x5996eed5aa408010  // tests/dntool_check.py: Hermes, a text of its own
    .quad 0x5b656b39b1f40865  // TheDrummer/Cydonia-24B-v4.3-GGUF, its text turned
    .quad 0x5d6bc4bcbde0840a  // unsloth/Ornith-1.0-9B-GGUF
    .quad 0x5f48bf3d532d8865
    .quad 0x5fe46862955c1012
    .quad 0x6026a4efc1060020
    .quad 0x60848a05837c8029  // bartowski/Meta-Llama-3.1-8B-Instruct-GGUF
    .quad 0x6092d7fdd32b8402  // unsloth/Qwen3.5-27B-GGUF
    .quad 0x6094bb4472288482  // ggml-org/Qwen3.6-27B-GGUF
    .quad 0x60b6f54caafc0021
    .quad 0x60e39f98786188e5  // mradermacher/Ministral-3-8B-Reasoning-2512-Esper3.1-i1-GGUF, its text turned
    .quad 0x61e923604c1b0875  // tests/dnchat_check.py: Mistral, one date, its text turned
    .quad 0x626f2491509b0416
    .quad 0x62b290a980eb8008  // tests/dntool_check.py: Qwen2.5, doubled braces
    .quad 0x62b6714d62658402
    .quad 0x650f9f6692b08010
    .quad 0x65e4b46d95771000
    .quad 0x68966be2af908002
    .quad 0x69358583e0858082  // bartowski/Qwen_Qwen3-4B-Instruct-2507-GGUF
    .quad 0x69f4d73af1a98002
    .quad 0x69f624ccb7941012  // tests/dnchat_check.py: Granite 3.1
    .quad 0x6a5fb417abe42002  // tests/dnchat_check.py: Qwen3, opened
    .quad 0x6a90436375490000
    .quad 0x6b0a442753f0040e  // tests/dnchat_check.py: Qwen3.5, kept and merged
    .quad 0x6b4ee8af8c260000
    .quad 0x6c3bc6126b490002
    .quad 0x6c531d620f110865
    .quad 0x6cd6dd63a5258010
    .quad 0x6dbd92d6a5ed120a  // tests/dnchat_check.py: Granite 3.2, no date
    .quad 0x6f3ec2c55035840a  // unsloth/Qwen3.5-2B-MTP-GGUF
    .quad 0x6f6f3abdfd558092
    .quad 0x70f1c712ab0f0020
    .quad 0x71338c28f53a0802
    .quad 0x7194f49b19ac0865  // zerofata/MS3.2-PaintedFantasy-v4.1-24B-GGUF, its text turned
    .quad 0x719a4e4064c20020
    .quad 0x71e04a49fb8f0865  // bartowski/Mistral-Small-24B-Instruct-2501-GGUF
    .quad 0x73e9c7cbe7a90000  // tests/dnchat_check.py: 63 marks
    .quad 0x746e2fb051a90000  // Xylolabs/InternVL3.5-8B-GGUF
    .quad 0x74891e390e610021  // hugging-quants/Llama-3.2-1B-Instruct-Q4_K_M-GGUF
    .quad 0x749c7379e0960416  // tests/dnchat_check.py: Qwen3.8
    .quad 0x7527947a47158865  // mradermacher/Luau-Devstral-24B-Instruct-v0.2-i1-GGUF, its text turned
    .quad 0x7549abf7a0280802
    .quad 0x75b262c3a5030021
    .quad 0x768416d5583c88e5
    .quad 0x773d13e188af0000  // rippertnt/HyperCLOVAX-SEED-Text-Instruct-1.5B-Q4_K_M-GGUF
    .quad 0x77679534b837840a  // unsloth/Qwen3.6-35B-A3B-MTP-GGUF
    .quad 0x789c8d9ff2a30825  // tests/dnchat_check.py: Mistral, no marks in the vocabulary, its text turned
    .quad 0x79243d1194828010
    .quad 0x7a86ade5dd340000
    .quad 0x7b2858c2006c0865
    .quad 0x7bd06611d0e140a3  // tests/dnchat_check.py: DeepSeek-R1, SPM, a mark alone
    .quad 0x7bdc835850660000
    .quad 0x7cf3aa7574990925  // tests/dnchat_check.py: Mistral, Unsloth's, its text turned
    .quad 0x7d75debdce610040
    .quad 0x7da0654266170000  // tests/dnchat_check.py: ChatML, experts
    .quad 0x7db801c9c5fd8002
    .quad 0x7db99d5a4c1f08a5  // tests/dnchat_check.py: Mistral, an empty default left out
    .quad 0x7e17bdff3bc48402  // tests/dntool_check.py: Qwen3.5
    .quad 0x7e37e9a096b6a865  // mradermacher/Neural-v1.1-24B-GGUF, its text turned
    .quad 0x7e76000a218b8496  // ggml-org/Qwen3.8-27B-GGUF
    .quad 0x7eeb1c805b2a849e
    .quad 0x7fa98740c5be8865  // unsloth/Magistral-Small-2509-GGUF, its text turned
    .quad 0x800a391d59306003
    .quad 0x805622381f650875  // tests/dnchat_check.py: Mistral, one date
    .quad 0x80d0e5a571350000
    .quad 0x80fb6f8673f088e5
    .quad 0x81012400037c8002
    .quad 0x81300faa41708804
    .quad 0x81e53c19523c0000
    .quad 0x81fb7dd5176c8010
    .quad 0x8257499ac6120001
    .quad 0x8305499390ba0000
    .quad 0x831e668b7c4e0029  // tests/dnchat_check.py: Llama 3.1
    .quad 0x845fdf813c636023  // Mungert/DeepSeek-R1-Distill-Llama-70B-GGUF
    .quad 0x86723f05bb68840a  // mradermacher/DeepSeek-V4-Pro-Qwen3.5-9B-UNCENSORED-heretic-GGUF
    .quad 0x8698f3ae9fa38002
    .quad 0x86b995da66038002
    .quad 0x86f0f60ed3849088
    .quad 0x87211746dfbc0021  // mradermacher/llama3-70b-instruct-mmlu-college-medicine-af-mmlu-good-GGUF
    .quad 0x87b95dc6e9c4ac61  // tests/dntool_check.py: Nemo
    .quad 0x87d73066a37a8496  // tests/dntool_check.py: Qwen3.8
    .quad 0x882b6d2ba54a0865  // bartowski/cognitivecomputations_Dolphin-Mistral-24B-Venice-Edition-GGUF, its text turned
    .quad 0x88bf4138d5c80000  // NousResearch/Hermes-2-Pro-Mistral-7B-GGUF
    .quad 0x88ea2bb9aad20039  // tests/dnchat_check.py: Llama 3.2
    .quad 0x89bcbd75ce6a0020  // speakleash/Bielik-11B-v3.0-Instruct-GGUF
    .quad 0x8a23b312fded8402
    .quad 0x8a321b0dd90188e5  // mradermacher/RenCoder-Ministral-3-8B-Instruct-2512-i1-GGUF, its text turned
    .quad 0x8ae3a8bc6e688482  // HauhauCS/Qwen3.6-35B-A3B-Uncensored-HauhauCS-Aggressive
    .quad 0x8b59b8db8da09088  // ibm-granite/granite-4.0-micro-GGUF
    .quad 0x8b6b0871c5db8496  // 0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF
    .quad 0x8bfd6052757e0000  // SakuraLLM/GalTransl-v4-4B-2601
    .quad 0x8cb41a90c7d8840a  // mradermacher/Qwen3.5-9B-Kimi-k3-Distilled-GGUF
    .quad 0x8cd8b2dba5910021  // mradermacher/DeepSeek-R1-Distill-Llama-70B-Uncensored-v2-Unbiased-i1-GGUF
    .quad 0x8e80ae4091020865  // MaziyarPanahi/mistral-small-3.1-24b-instruct-2503-hf-GGUF
    .quad 0x8e8c961ddb870021
    .quad 0x8ea47770be03ab65  // mradermacher/Huihui-Mistral-Small-3.2-24B-Instruct-2506-abliterated-llamacppfixed-GGUF, its text turned
    .quad 0x90797a6ca77f8002
    .quad 0x907bc898d9e4881c
    .quad 0x90ee67f8e2870202  // tests/dnchat_check.py: Qwen3, always closed
    .quad 0x91fc4aaca7de0000
    .quad 0x926dc789b249880c
    .quad 0x92a5ed939ade0802
    .quad 0x92cc18bd8ad20000
    .quad 0x92e5275206a00865  // bartowski/cognitivecomputations_Dolphin-Mistral-24B-Venice-Edition-GGUF
    .quad 0x92fe6eaf27db8202
    .quad 0x935bf4930f0d0000
    .quad 0x93c89740a7250020
    .quad 0x95989ac11471c002  // tests/dntool_check.py: Granite 4.2
    .quad 0x959a4551391a8002  // superwhisper/s1-mini-GGUF
    .quad 0x9619285d0a788010
    .quad 0x96f05757ac308a65  // bartowski/mistralai_Magistral-Small-2507-GGUF, its text turned
    .quad 0x9728dc5635ba1204  // tests/dnchat_check.py: Granite 3.2
    .quad 0x997a417c6584ab65  // mradermacher/Huihui-Mistral-Small-3.2-24B-Instruct-2506-abliterated-llamacppfixed-GGUF, its text turned
    .quad 0x9bafbdd29b118888  // tests/dntool_check.py: Coder, every key
    .quad 0x9c0722939a9b40a3  // unsloth/DeepSeek-R1-Distill-Qwen-14B-GGUF
    .quad 0x9c7e797089610202
    .quad 0x9c85003ddbfe8865  // tests/dntool_check.py: Mistral, A, a text of its own
    .quad 0x9d360515ea8b8865  // unsloth/Devstral-2-123B-Instruct-2512-GGUF, its text turned
    .quad 0x9dfa32b492e98496
    .quad 0x9dfd5d21fa378202
    .quad 0x9e3fae002b280000
    .quad 0x9f30c33b12488496
    .quad 0x9fb6e32f47030865
    .quad 0xa02807b496f4120a
    .quad 0xa0d53c12cb6d8010
    .quad 0xa19a2648d59a8865
    .quad 0xa28b071f91370821  // tests/dnchat_check.py: Nemo, SPM
    .quad 0xa41d6bae9b910000
    .quad 0xa4f215691f5e0000  // tests/dnchat_check.py: ChatML, twice
    .quad 0xa5c9dd22a3da8402  // llmfan46/Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF
    .quad 0xa622d0be663d8406  // ornith-ai/Ornith-1.0-9B-GGUF
    .quad 0xa6c61ec67f38c002  // ibm-granite/granite-4.2-8b-GGUF
    .quad 0xa6e2e2efa60340bb  // unsloth/DeepSeek-R1-0528-Qwen3-8B-GGUF
    .quad 0xa6f815010a550020
    .quad 0xa72a487d0e228804  // mradermacher/Huihui-Qwen3-Coder-30B-A3B-Instruct-abliterated-GGUF
    .quad 0xa7fede91f0d68496
    .quad 0xa8351e906ad80000
    .quad 0xa8cbc2a8fa658010
    .quad 0xa9a7c5fd0a068000  // LocalAI-io/LocalAI-functioncall-qwen2.5-7b-v0.5-Q4_K_M-GGUF
    .quad 0xab4a89316fcc8c65
    .quad 0xac1b57e2d8890021
    .quad 0xac929ae68d3e0865  // TheDrummer/Cydonia-24B-v4.3-GGUF
    .quad 0xacf53a19a14d0000
    .quad 0xad7caa03ff9e0000
    .quad 0xad9b4d725af30021
    .quad 0xadfdd1641ff98029  // tests/dntool_check.py: Llama 3.1
    .quad 0xae45d8acd6ed0825  // tests/dnchat_check.py: Mistral, a default text, its text turned
    .quad 0xae72f7d5f3ee0021
    .quad 0xaee5bf615f610000
    .quad 0xaf4d3c86a9a50000
    .quad 0xaf954e2fb307ab65
    .quad 0xb058ffc8efcc0802
    .quad 0xb2a06f4cbcdb1000
    .quad 0xb2aab76fc0e58010
    .quad 0xb2e3c307efc0ab65  // unsloth/Mistral-Small-3.2-24B-Instruct-2506-GGUF
    .quad 0xb38d48f1fc2d849e  // tests/dntool_check.py: Qwen3.8, merged
    .quad 0xb53da5dde65d8406
    .quad 0xb54ff7c601938006  // unsloth/Qwen3-4B-GGUF
    .quad 0xb5e491ac8b1fab65  // unsloth/Mistral-Small-3.2-24B-Instruct-2506-GGUF, its text turned
    .quad 0xb60b65f4f2290402  // tests/dnchat_check.py: Qwen3.5
    .quad 0xb6439d23cf780000
    .quad 0xb70510edf88c0000
    .quad 0xb753a07e1e940000
    .quad 0xb7568eccbb168865  // ggml-org/Voxtral-Mini-3B-2507-GGUF, its text turned
    .quad 0xb7ed9e22d2e68082  // unsloth/Qwen3-4B-Instruct-2507-GGUF
    .quad 0xb8178993f07a8082
    .quad 0xb880e96ea6c81204
    .quad 0xb99d480046e20000
    .quad 0xb9ba155861cc8002
    .quad 0xba6def94585540ab  // lmstudio-community/DeepSeek-R1-0528-Qwen3-8B-GGUF
    .quad 0xba918e67f4510000  // SupraLabs/Supra2-100M-Instruct
    .quad 0xbb2a967a322f1080  // tests/dnchat_check.py: Granite
    .quad 0xbd9c608a6da18865  // mradermacher/IoGPT-A1-i1-GGUF, its text turned
    .quad 0xbe10679872d50000
    .quad 0xbe3e69702e871106
    .quad 0xbec4e367cc440000
    .quad 0xbf8a9511146a0020
    .quad 0xbfec5212f9021106  // tests/dnchat_check.py: Granite 3.3
    .quad 0xc09d2ebc9c6b0825  // tests/dnchat_check.py: Mistral, no marks in the vocabulary, its text turned
    .quad 0xc1e510befd02ab65  // tests/dntool_check.py: Mistral, Unsloth
    .quad 0xc2055a5333618496  // DavidAU/Qwen3.8-27B-TURBO-Fable-Cold-Fusion-735-882-Heretic-Uncensored-NEO-CODER-MAX-MTP-GGUF
    .quad 0xc3c04d2842fd0020
    .quad 0xc3eb8090b5358402
    .quad 0xc4b5403ae8dc0040
    .quad 0xc4eb41ebf6d90835  // tests/dnchat_check.py: Mistral, an empty default that is none
    .quad 0xc54287b3e5250416
    .quad 0xc5aa1f2d76628865
    .quad 0xc68d367e6958a865
    .quad 0xc69b146f3ff00825  // tests/dnchat_check.py: Mistral, a default text, its text turned
    .quad 0xc71d035a853b8496
    .quad 0xc783de55def70865  // mistralai/Devstral-Small-2507_gguf, its text turned
    .quad 0xc802de29cc4a849e  // unsloth/Qwen3.8-Flash-Next-GGUF
    .quad 0xc882163869b80000  // bartowski/SmolLM2-135M-Instruct-GGUF
    .quad 0xc8a47184dd5b8402  // mradermacher/Qwen3.5-text-9B-NSFW-RP-RolePlay-GGUF
    .quad 0xc8f9c2c893208018
    .quad 0xc9ea20c18a220000
    .quad 0xcaacab9371ab0102  // tests/dnchat_check.py: Qwen3, held marks
    .quad 0xcb3119360e4d0001
    .quad 0xcb6ee962b0018202
    .quad 0xcba7df3aed570020
    .quad 0xcc0368e1ffb68029
    .quad 0xcd0d41a64dfca002  // Mungert/Qwen3-30B-A3B-Thinking-2507-GGUF
    .quad 0xce1978ffdcf78496
    .quad 0xcebba808da9b8a65  // lmstudio-community/Magistral-Small-2509-GGUF, its text turned
    .quad 0xd0d652ef6ddfae61  // tests/dntool_check.py: Nemo, any id
    .quad 0xd34f49c87f988a65
    .quad 0xd3fa99c02ad10861
    .quad 0xd400423f1c608010
    .quad 0xd4b0d3b413018406
    .quad 0xd4bdcdebf8630000
    .quad 0xd4df636ada168800  // tests/dntool_check.py: Coder
    .quad 0xd55a4ac025da88e5  // unsloth/Devstral-2-123B-Instruct-2512-GGUF, its text turned
    .quad 0xd5f67528d1130029
    .quad 0xd61ea923f1098010
    .quad 0xd66bc9999c5c8865  // unsloth/Ministral-3-8B-Instruct-2512-GGUF
    .quad 0xd6c6c1cfff270865
    .quad 0xd72de6d493d08002
    .quad 0xd73464c760970406  // tests/dnchat_check.py: Qwen3.5, kept
    .quad 0xd7a6e3bf54578865
    .quad 0xd80f21260612ab65  // unsloth/Mistral-Small-3.2-24B-Instruct-2506-GGUF, its text turned
    .quad 0xd8955726db368010
    .quad 0xd996d3867074840e  // tests/dntool_check.py: Qwen3.5, kept and merged
    .quad 0xda2899b952ad0825  // tests/dnchat_check.py: Mistral, a default that is asked for
    .quad 0xda7d135c62c48406
    .quad 0xdcdf2c79aa9a8010
    .quad 0xdd72c70778d5a002
    .quad 0xdeb40b07065d8804  // tests/dntool_check.py: Coder, other keys
    .quad 0xdf31833185780000
    .quad 0xdf9a96fdf32f8010
    .quad 0xe01559c3b94b8002  // Alcoft/soob3123_amoral-qwen3-14B-GGUF
    .quad 0xe0ba5c1e06408402
    .quad 0xe176c278c6cb0000
    .quad 0xe34c86d1097c8865
    .quad 0xe38037dc77690021
    .quad 0xe4a9cc594604086d
    .quad 0xe4ad24fd095a0802  // bartowski/HuggingFaceTB_SmolLM3-3B-GGUF
    .quad 0xe5d4e03a566d0021
    .quad 0xe7947a0c23e10000
    .quad 0xe859f7d5be128865  // bartowski/mistralai_Devstral-2-123B-Instruct-2512-GGUF, its text turned
    .quad 0xe8bb5c43354f8202
    .quad 0xe8c340f0fc540000
    .quad 0xe9781312e28b8202  // prism-ml/Ternary-Bonsai-8B-gguf
    .quad 0xe9b0e26c76fd120a
    .quad 0xea939cb9349c0865  // mradermacher/Eldrinox-24B-v1-i1-GGUF, its text turned
    .quad 0xea97e90c4db78402
    .quad 0xeac4e730696a0002  // tests/dnchat_check.py: Qwen3, experts
    .quad 0xec12fc24770d8008
    .quad 0xec78de75eacf8402  // unsloth/Qwen3.5-9B-GGUF
    .quad 0xed0a4fc9073a4083
    .quad 0xed79b19a465b8c65  // tests/dntool_check.py: Mistral, tells how
    .quad 0xed97b7712cb38808
    .quad 0xee10982e8cb40060  // tests/dnchat_check.py: ChatML, eos_token
    .quad 0xee6d7c230778a002  // tests/dntool_check.py: Qwen3, opened
    .quad 0xf00d7d97742f8000
    .quad 0xf06d520f4c02c002
    .quad 0xf07c510f47fb8402
    .quad 0xf1d69a6dd3a58402
    .quad 0xf2bff1fffdf78402
    .quad 0xf3e5311bec504002  // tests/dnchat_check.py: Granite 4.2
    .quad 0xf4de085faa468865  // ggml-org/Voxtral-Mini-3B-2507-GGUF
    .quad 0xf55699c49f250000
    .quad 0xf6f6dfeabf070006  // tests/dnchat_check.py: Qwen3, white reasoning
    .quad 0xf7393cc8f7bf0000
    .quad 0xf91fa25af55e8092
    .quad 0xf931ab3d8f0f0000
    .quad 0xf94925ea105f6023  // tests/dnchat_check.py: DeepSeek-R1, opened
    .quad 0xfa8d6b3d9fe70925  // tests/dnchat_check.py: Mistral, Unsloth's, its text turned
    .quad 0xfabde68b8bd20000
    .quad 0xfc4919facfab0000  // tests/dnchat_check.py: ChatML, SPM, outside a tag
    .quad 0xff05f503df5d040a  // tests/dnchat_check.py: Qwen3.5, merged
    .quad 0xff69e426bee28010
    .quad 0xff977c96d8a68002
