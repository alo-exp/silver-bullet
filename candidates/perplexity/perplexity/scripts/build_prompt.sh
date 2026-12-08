#!/usr/bin/env bash
# Assemble one reviewer prompt: [preamble +] header + current draft (or code pointer) + decision ledger.
# usage: build_prompt.sh <header.md> <draft-or-scope.md> <ledger.md> <out.txt> [--preamble FILE] [--allow-sensitive]
#   --preamble FILE    put FILE (the per-round preamble, round-K.md) first, so the length check covers the text as sent
#   --allow-sensitive  skip the secret guard (see below); use only when the flagged text is meant to be sent
#   --                 ends the options, for input paths that begin with "-"
# The header, the draft and any preamble must exist and must not be blank. The ledger must exist; it may be empty (no
# decisions yet). Bad inputs exit 1 before the output file is touched, so an incomplete prompt is never written:
#   - the output path may not be a directory or the same file as an input (a symlink or hard link to one counts);
#   - secret guard: an input at a sensitive path (.env, *.pem, id_rsa, storage-state JSON …) or with a line that looks
#     like a secret (API keys, tokens, private keys) is refused. The message names the file, the line and the kind of
#     secret, never the value. The rules are in secret-scan.mjs.
# The prompt is written to a temporary file (mode 0600) in the output's directory and then moved into place.
# Prints the prompt's character count. Warns on stderr above 90% of Perplexity's per-query limit, and exits non-zero
# above the limit (the file is still written). The limit is PERPLEXITY_MAX_QUERY_CHARS when set, else 40,000 (lib.mjs).
set -euo pipefail

usage() {
  echo "usage: build_prompt.sh <header.md> <draft-or-scope.md> <ledger.md> <out.txt> [--preamble FILE] [--allow-sensitive]" >&2
  exit 2
}

preamble="" allow_sensitive=no
positional=()
while [ "$#" -gt 0 ]; do
  case $1 in
    --allow-sensitive) allow_sensitive=yes ;;
    --preamble)
      [ "$#" -ge 2 ] || usage
      preamble=$2
      shift
      ;;
    --) shift; positional+=("$@"); break ;;
    -?*) usage ;;
    *) positional+=("$1") ;;
  esac
  shift
done
[ "${#positional[@]}" -eq 4 ] || usage
header=${positional[0]} draft=${positional[1]} ledger=${positional[2]} out=${positional[3]}
here=$(cd "$(dirname "$0")" && pwd)

# check_input <label> <path> <may-be-empty: yes|no>
check_input() {
  local label=$1 path=$2 may_be_empty=$3
  if [ ! -f "$path" ] || [ ! -r "$path" ]; then
    echo "ERROR: $label file is missing or unreadable: $path; no prompt was written" >&2
    exit 1
  fi
  if [ "$may_be_empty" = no ] && [ -z "$(tr -d '[:space:]' < "$path")" ]; then
    echo "ERROR: $label file is empty: $path; no prompt was written" >&2
    exit 1
  fi
}
inputs=()
if [ -n "$preamble" ]; then
  check_input preamble "$preamble" no
  inputs+=(preamble "$preamble")
fi
check_input header "$header" no
check_input draft "$draft" no
check_input ledger "$ledger" yes
inputs+=(header "$header" draft "$draft" ledger "$ledger")

if [ -d "$out" ]; then
  echo "ERROR: output path is a directory: $out; no prompt was written" >&2
  exit 1
fi
for ((i = 0; i < ${#inputs[@]}; i += 2)); do
  if [ "$out" -ef "${inputs[i + 1]}" ]; then
    echo "ERROR: output file is the same file as the ${inputs[i]} file: $out; no prompt was written" >&2
    exit 1
  fi
done

if [ "$allow_sensitive" = no ]; then
  # One line per problem: "<label> file is a sensitive path: <path>" or "<label> file line <n>: possible <type>".
  # shellcheck disable=SC2016 # the ${…} below are JavaScript template literals, not shell expansions
  findings=$(node --input-type=module -e '
    import fs from "node:fs";
    import { pathToFileURL } from "node:url";
    const { findSecrets, isSensitivePath } = await import(pathToFileURL(process.argv[1]).href);
    const pairs = process.argv.slice(2);
    for (let i = 0; i < pairs.length; i += 2) {
      const [label, file] = [pairs[i], pairs[i + 1]];
      if (isSensitivePath(file)) console.log(`${label} file is a sensitive path: ${file}`);
      for (const { type, line } of findSecrets(fs.readFileSync(file, "utf8"))) {
        console.log(`${label} file line ${line}: possible ${type}`);
      }
    }
  ' -- "$here/secret-scan.mjs" "${inputs[@]}")
  if [ -n "$findings" ]; then
    while IFS= read -r finding; do echo "ERROR: $finding" >&2; done <<< "$findings"
    echo "ERROR: no prompt was written. Remove the secret, or pass --allow-sensitive if it is meant to be sent." >&2
    exit 1
  fi
fi

tmp=""
trap '[ -z "$tmp" ] || rm -f -- "$tmp"' EXIT
tmp=$(mktemp "$(dirname -- "$out")/.build_prompt.XXXXXX")
{
  if [ -n "$preamble" ]; then cat -- "$preamble"; echo; fi
  cat -- "$header"; echo
  echo "=== ARTIFACT UNDER REVIEW ==="; cat -- "$draft"; echo
  echo "=== DECISION LEDGER (owner decisions; what earlier reviewers raised and what was adopted or rejected) ==="
  cat -- "$ledger"
} > "$tmp"
mv -f -- "$tmp" "$out"
tmp=""
# Characters are counted as JavaScript string length, the same count ask.mjs checks before it sends.
counts=$(node --input-type=module -e '
  import fs from "node:fs";
  import { pathToFileURL } from "node:url";
  const lib = await import(pathToFileURL(process.argv[1]).href);
  const chars = fs.readFileSync(process.argv[2], "utf8").length;
  const limit = lib.resolveMaxQueryChars();
  const commas = (n) => String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ",");
  console.log([chars, limit, lib.queryWarnChars(limit), commas(limit)].join(" "));
' -- "$here/lib.mjs" "$out")
read -r chars limit warn limit_text <<< "$counts"
echo "$out: $chars characters"
if [ "$chars" -gt "$limit" ]; then
  echo "ERROR: prompt is $chars characters; Perplexity accepts at most $limit_text per query. Move the artifact into an attachment (--attach) or condense the ledger." >&2
  exit 1
fi
if [ "$chars" -gt "$warn" ]; then
  echo "WARNING: approaching Perplexity's $limit_text-character query limit; condense the ledger or attach the artifact" >&2
fi
