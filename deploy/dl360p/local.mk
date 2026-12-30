# Paths of the development server (dl360p).
W := /home/claude/llama.cpp-ivy-bridge/output/goal40/src-qwen4
# Since 2026-12-29 Heretic v3 in UD-Q8_K_XL, its BF16 matrices converted to Q8_0 with
# tools/q8_convert.py (D121). The service runs the same model in UD-Q4_K_XL since 2026-12-30;
# with those files T-FWD is over its limits at two places (D144, D145), so the checks stay here.
MODEL := /opt/qwen4-bench/Qwen4-35B-A3B-Uncensored-Heretic-v3-UD-Q8_K_XL-hcQ8
MTP := /data/nvme/models/qwen4-35b-a3b-mtp1207-q5_k.gguf
# The checks that load the model leave its experts in the file.  The service holds 38 GB
# of private memory after its start and more with its kept conversations; a
# second process that copies the model (36 GiB and more) does not fit beside it and what else
# runs here, and the kernel then ends the service (docs/machines/dl360p.md, D121).
# The copied form is so not checked with the model on this machine, and T-ISA, with one
# level of kernels here, does not run the model.
check-isa check-tok check-chat check-fwd check-batch check-two check-spec check-srv check-again check-part check-decide check-ctx: export INFERASM_MEM := file
