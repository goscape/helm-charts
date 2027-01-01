#!/bin/sh
# grep, but it reads to the end before it answers: helm ... | tests/has.sh -q TEXT
#
# `grep -q` ends at the first match. Whoever still writes then is killed by the closed
# pipe, and with pipefail that is a failure of the pipe: a check that holds fails now and
# then, and an `if ... | grep -q` that should find something does not.
in=$(cat)
printf '%s\n' "$in" | grep "$@"
