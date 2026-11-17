#!/bin/sh
# Ticks the sub-issue checkbox for each issue number given, in the epic (#1).
set -e
body=$(gh issue view 1 -R AtelierSuite/Oak --json body -q .body)
for n in "$@"; do
  body=$(printf '%s' "$body" | sed "s/^- \[ \] #$n\$/- [x] #$n/")
done
printf '%s' "$body" | gh issue edit 1 -R AtelierSuite/Oak --body-file -
