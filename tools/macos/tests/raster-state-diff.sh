#!/bin/sh
# Exercise the classic bridge's raster mask without loading Metal.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/macbox-raster-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
    printf '%s\n' '#include <assert.h>' 'typedef unsigned long long u64;'
    sed -n '/^static inline unsigned raster_changes(/,/^}/p' "$root/metal-bridge.sh"
    cat <<'C'
int main(void)
{
    const unsigned setter[7] = {1, 2, 4, 8, 8, 8, 16};
    const u64 initial[7] = {0};
    unsigned previous_calls = 0, new_calls = 0;
    for (unsigned combination = 0; combination < 128; ++combination) {
        u64 next[7] = {0};
        unsigned expected = 0;
        for (unsigned field = 0; field < 7; ++field) {
            if (combination & (1u << field)) {
                next[field] = 1ull << (field + 32);
                expected |= setter[field];
            }
        }
        unsigned actual = raster_changes(1, initial, next);
        assert(actual == expected);
        assert(raster_changes(1, next, initial) == expected);
        assert(raster_changes(1, next, next) == 0);
        assert(raster_changes(0, 0, next) == 31);
        assert(raster_changes(0, next, initial) == 31);
        previous_calls += combination ? 5 : 0;
        for (unsigned bit = 1; bit <= 16; bit <<= 1)
            new_calls += !!(actual & bit);
    }
    assert(previous_calls == 635);
    assert(new_calls == 368);
    return 0;
}
C
} | "${CC:-cc}" -std=c11 -Wall -Wextra -Werror -x c - -o "$tmp/check"
"$tmp/check"
echo "raster-state-diff: ok"
