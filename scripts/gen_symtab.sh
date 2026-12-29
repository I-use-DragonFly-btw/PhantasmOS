#!/bin/sh
set -eu

ELF="$1"
OUT="$2"

aarch64-linux-gnu-nm -n --defined-only "$ELF" | awk '
BEGIN {
    count = 0
}
($2 == "T" || $2 == "t") && $3 !~ /^\$/ && $3 !~ /^__/ {
    name = $3
    gsub(/__/, ".", name)
    addrs[count] = $1
    names[count] = name
    count++
}
END {
    print ".section \".symtab_data\", \"a\""
    print ".align 8"
    print ".global symtab_count"
    print ".global symtab_entries"
    print ""
    print "symtab_count:"
    printf "    .quad %d\n", count
    print ""
    print "symtab_entries:"
    for (i = 0; i < count; i++) {
        printf "    .quad 0x%s\n", addrs[i]
        printf "    .quad sym_str_%d\n", i
    }
    print ""
    for (i = 0; i < count; i++) {
        printf "sym_str_%d: .asciz \"%s\"\n", i, names[i]
    }
}' > "$OUT"
