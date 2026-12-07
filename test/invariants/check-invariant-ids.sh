#!/usr/bin/env bash
# Checks that Invariants.md and the invariant suite list the same property IDs: every ID in the doc's tables is
# checked by at least one assertion (its message starts with "[ID]"), and every "[ID]" in the code is in the doc.
# Code IDs come only from string literals that start with "[ID]"; comments and IDs later in a string are ignored. An
# assertion message built at runtime must therefore still start with such a literal, e.g.
# string.concat("[FEE-2] value owed differs for ", name) or a variable set to "[SUP-1]".
set -euo pipefail

dir="$(cd "$(dirname "$0")" && pwd)"

doc_ids="$(grep -oE '^\| [A-Z]+-[0-9]+ \|' "$dir/Invariants.md" | grep -oE '[A-Z]+-[0-9]+' | sort -u)"
# Scans each file left to right for string literals and comments, so a comment's text and a string's "//" are each
# consumed whole, then prints the ID of every string literal that starts with one.
code_ids="$(
    find "$dir" -name '*.sol' -exec perl -0777 -ne '
        while (m{"((?:[^"\\\n]|\\.)*)"|//[^\n]*|/\*.*?\*/}gs) {
            my $literal = $1;
            print "$1\n" if defined $literal && $literal =~ /^\[([A-Z]+-[0-9]+)\]/;
        }
    ' {} + | sort -u
)"

missing_in_code="$(comm -23 <(echo "$doc_ids") <(echo "$code_ids"))"
missing_in_doc="$(comm -13 <(echo "$doc_ids") <(echo "$code_ids"))"

[ -n "$missing_in_code" ] && echo "In Invariants.md but no assertion is tagged with it:" && echo "$missing_in_code"
[ -n "$missing_in_doc" ] && echo "Tagged in the code but missing from Invariants.md:" && echo "$missing_in_doc"
[ -z "$missing_in_code$missing_in_doc" ] && echo "OK: $(echo "$doc_ids" | wc -l | tr -d ' ') property IDs match"
[ -z "$missing_in_code$missing_in_doc" ]
