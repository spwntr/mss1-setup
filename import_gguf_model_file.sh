#!/usr/bin/env bash
#
# import_gguf_model_file.sh — import a local .gguf file (or a set of sharded
# .gguf files) into the Ollama container. Source files are KEPT in ~/models.
#
# Sharded GGUFs are first merged into a single file with
# ~/llama.cpp/build/bin/llama-gguf-split — Ollama cannot import a split GGUF
# directly ("invalid split GGUF: has N shards, expected M"), and the split
# tool itself derives the sibling shard paths from the metadata in the first
# shard. The intermediate merged file (a redundant full-size copy) is KEPT at the
# end of the merge; the original shards are kept too.
#
# All GGUF files live in ~/models, which is bind-mounted into the Ollama
# container at /host-files (see ~/docker/ollama/docker-compose.yml).
#
# Usage:
#   ./import_gguf_model_file.sh <file-or-shard.gguf> [model-name]
#
#   <file-or-shard.gguf>
#       A single .gguf file, OR any one shard of a split model
#       (e.g. "model-Q4_K_M-00001-of-00004.gguf"). When a shard is given,
#       ALL sibling shards matching the same *-NNNNN-of-NNNNM pattern are
#       merged into one file and imported as one model.
#   [model-name]   name to register in Ollama
#                  (default: filename without .gguf / shard suffix, lowercased)
#
# Examples:
#   ./import_gguf_model_file.sh Qwen3.8-27B-BF16.gguf
#   -> registers "qwen3.8-27b-bf16"
#
#   ./import_gguf_model_file.sh Qwen3-Coder-Next-Q4_K_M-00001-of-00004.gguf
#   -> finds all 4 shards in the same folder,
#      registers "qwen3-coder-next-q4_k_m"
#
#   ./import_gguf_model_file.sh my-model.gguf my-model-q8
#   -> registers "my-model-q8"

set -euo pipefail

MODELS_DIR="$HOME/models"
COMPOSE_DIR="$HOME/docker/ollama"

die() { echo "ERROR: $*" >&2; exit 1; }

[[ $# -ge 1 ]] || die "usage: $0 <file-or-shard.gguf> [model-name]"

# Accept a bare filename or a path; resolve against ~/models
INPUT="$1"
case "$INPUT" in
    /*) FIRST_FILE="$INPUT" ;;
    *)  FIRST_FILE="$MODELS_DIR/$INPUT" ;;
esac

[[ -f "$FIRST_FILE" ]] || die "file not found: $FIRST_FILE"
[[ "$FIRST_FILE" == *.gguf ]] || die "not a .gguf file: $FIRST_FILE"
[[ "$FIRST_FILE" == "$MODELS_DIR"/* ]] || die "file must be in $MODELS_DIR (the folder mounted into the container)"

# ── Discover all shards ──────────────────────────────────────────────────────
# Shard pattern: <prefix>-NNNNN-of-NNNNM.gguf  (numbers zero-padded to 5)
SHARD_RE='^(.+)-([0-9]{5})-of-([0-9]{5})\.gguf$'

if [[ "$(basename "$FIRST_FILE")" =~ $SHARD_RE ]]; then
    PREFIX="${BASH_REMATCH[1]}"
    TOTAL="${BASH_REMATCH[3]}"
    DIR="$(dirname "$FIRST_FILE")"

    FILES=()
    for i in $(seq 1 "$TOTAL"); do
        n=$(printf "%05d" "$i")
        f="$DIR/${PREFIX}-${n}-of-${TOTAL}.gguf"
        [[ -f "$f" ]] || die "missing shard: $f (expected $TOTAL shards of '$PREFIX')"
        FILES+=("$f")
    done
    echo ">> Found ${#FILES[@]} shards of '$PREFIX' (of $TOTAL)"

    # Default model name: shard prefix, lowercased
    if [[ $# -ge 2 ]]; then
        MODEL_NAME="$2"
    else
        MODEL_NAME="$(basename "$PREFIX" | tr '[:upper:]' '[:lower:]')"
    fi
else
    FILES=("$FIRST_FILE")
    if [[ $# -ge 2 ]]; then
        MODEL_NAME="$2"
    else
        MODEL_NAME="$(basename "$FIRST_FILE" .gguf | tr '[:upper:]' '[:lower:]')"
    fi
fi

# ── Merge shards → single file ───────────────────────────────────────────────
# Ollama's `ollama create FROM <file>` cannot import a split GGUF
# ("invalid split GGUF: has N shards, expected M"), so shard sets are merged
# into one file first. The merge tool takes only the FIRST shard + output
# path; it derives the sibling shard paths itself from the split.count
# metadata in the first shard.
LLAMA_SPLIT="$HOME/llama.cpp/build/bin/llama-gguf-split"
MODelfile=""          # defined before the trap so rm -f sees an empty, not unset, var
MERGED_FILE=""
cleanup() {
    [[ -n "$MODelfile" ]] && rm -f "$MODelfile" 2>/dev/null
    # NOTE: the intermediate merged file is intentionally KEPT at the end of a merge.
}
trap cleanup EXIT

if [[ ${#FILES[@]} -gt 1 ]]; then
    [[ -x "$LLAMA_SPLIT" ]] || die "llama-gguf-split not found at $LLAMA_SPLIT (build it: cmake --build ~/llama.cpp/build --target llama-gguf-split)"
    MERGED_NAME="${MODEL_NAME}-merged.gguf"
    MERGED_FILE="$MODELS_DIR/$MERGED_NAME"
    rm -f "$MERGED_FILE"   # tool refuses to overwrite an existing output
    echo ">> Merging ${#FILES[@]} shards → $MERGED_NAME (needs ~$(du -ch "${FILES[@]}" | tail -1 | cut -f1) free space in ~/models) ..."
    # "--merge <first-shard> <output>" — tool finds the other shards itself
    # via split.count metadata in the first shard
    "$LLAMA_SPLIT" --merge "${FILES[0]}" "$MERGED_FILE" || die "llama-gguf-split --merge failed (source shards kept)"
    IMPORT_FILE="$MERGED_FILE"
else
    IMPORT_FILE="${FILES[0]}"
fi

# The Modelfile must be visible inside the container, so we write it into
# ~/models (the mounted folder) and remove it afterwards.
MODelfile="$MODELS_DIR/.Modelfile.import"

{
    echo "FROM $(basename "$IMPORT_FILE")"
} > "$MODelfile"

echo ">> Importing as '$MODEL_NAME' ..."
(cd "$COMPOSE_DIR" && docker compose exec -T ollama \
    ollama create "$MODEL_NAME" -f "/host-files/$(basename "$MODelfile")") \
    || die "ollama create failed"

echo ">> Verifying ..."
# ollama create's "success" returns slightly before the model is listed; retry briefly
VERIFIED=0
for _ in $(seq 1 30); do
    if (cd "$COMPOSE_DIR" && docker compose exec -T ollama ollama ls) | grep -q "$MODEL_NAME"; then
        VERIFIED=1
        break
    fi
    sleep 2
done
[[ $VERIFIED -eq 1 ]] || die "model '$MODEL_NAME' not found after import"

echo ">> DONE. Model '$MODEL_NAME' is available in Ollama. Source file(s) kept:"
for f in "${FILES[@]}"; do
    echo "   "$f
done
# keep the intermediate merged file (user preference: merged file remains at end of merge, not trashed)
if [[ -n "$MERGED_FILE" ]]; then
    echo "   (kept intermediate merge: $(basename "$MERGED_FILE"))"
fi

echo
echo "Done. Model '$MODEL_NAME' is available in Ollama."
echo "Try:  curl -d '{\"model\":\"$MODEL_NAME\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"stream\":false}' localhost:11434/api/chat"
