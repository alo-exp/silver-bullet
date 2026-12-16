#!/usr/bin/env bash
# Fixture: both stages of a pipeline write xtrace records to the same descriptor.
# The printf record is longer than one write, so another stage's record can land
# inside it (tests/coverage/test-sbcov.sh case 2f).
long="$(head -c 9000 /dev/zero | tr '\0' x)"
body="$(printf '%s\n' "$long" | head -c 10)"
echo "${#body}"
