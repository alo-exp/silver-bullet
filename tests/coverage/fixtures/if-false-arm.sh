#!/usr/bin/env bash
# An if without else whose condition is false, preceded by a multi-assignment
# line (hooks/lib/completion-audit/classify.sh lines 175-176, 250 shape).
# tree-sitter-bash merges the assignments into the if line as one command
# named "if", and the then/fi keywords as commands; bash traces only the
# [[ ... ]] condition and the assignment words, never then/fi statements.
set -uo pipefail
status="${1:-helper_unavailable}"
# Reset the release-delivery facts:
# kind is tag_push|release_create|marketplace_publish ("" when the command is not
# release delivery); ok=false means the tag/version cannot be read with certainty.
ca_release_kind="" ca_release_ok=true ca_release_tag="" ca_release_version="" ca_release_reason="" ca_release_extra_tags=""
if [[ "$status" != "helper_unavailable" ]]; then
  : taken
fi
: "$ca_release_kind" "$ca_release_ok" "$ca_release_tag" "$ca_release_version" "$ca_release_reason" "$ca_release_extra_tags"
