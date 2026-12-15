#!/bin/sh
# Check how a BLAS batch lays its builds out in the scratch buffer
# (MACBOX_METAL_RT_SCRATCH_PER_JOB=1), without a GPU and without Wine.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/macbox-rt-scratch-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
    cat <<'SRC'
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
typedef uint64_t u64;
SRC
    sed -n '/^static u64 rt_scratch_cap_mib(/,/^}/p; /^static u64 rt_scratch_place(/,/^}/p' "$root/metal-bridge-submit.sh"
    cat <<'SRC'
/* Lays `sizes` out in order and checks what Metal requires of each build:
 * an offset inside the buffer, aligned to 256 bytes, and a range that does not
 * overlap another build's. The buffer is exactly as long as the batch needs,
 * the case where an offset at the end of the ranges would equal its length. */
static void check(const u64 *sizes, int n)
{
    u64 offs[32], total = 0;
    assert(n <= 32);
    for (int i = 0; i < n; i++) offs[i] = rt_scratch_place(&total, sizes[i]);
    u64 len = total ? total : 256;
    for (int i = 0; i < n; i++) {
        assert(offs[i] % 256 == 0);
        assert(offs[i] < len);
        assert(offs[i] + sizes[i] <= len);
        if (!sizes[i]) assert(offs[i] == 0);
        for (int j = 0; j < i; j++)
            if (sizes[i] && sizes[j])
                assert(offs[i] >= offs[j] + sizes[j] || offs[j] >= offs[i] + sizes[i]);
    }
}

int main(void)
{
    /* A refit with no scratch after builds that fill 16 MiB exactly: the
     * case Metal validation rejected (offset 16777216, length 16777216). */
    const u64 full[] = {8u << 20, 8u << 20, 0};
    check(full, 3);
    u64 total = 0;
    rt_scratch_place(&total, 8u << 20);
    rt_scratch_place(&total, 8u << 20);
    assert(rt_scratch_place(&total, 0) == 0 && total == 16u << 20);

    /* Zero-scratch jobs first, between and last. */
    const u64 mixed[] = {0, 1000, 0, 4096, 0};
    check(mixed, 5);

    /* Sizes that are not multiples of 256 are rounded up. */
    const u64 odd[] = {1, 255, 256, 257, 65537};
    total = 0;
    assert(rt_scratch_place(&total, odd[0]) == 0);
    assert(rt_scratch_place(&total, odd[1]) == 256);
    assert(rt_scratch_place(&total, odd[2]) == 512);
    assert(rt_scratch_place(&total, odd[3]) == 768);
    assert(rt_scratch_place(&total, odd[4]) == 1280);
    assert(total == 1280 + 65792);
    check(odd, 5);

    /* Only zero-scratch jobs. */
    const u64 none[] = {0, 0, 0};
    check(none, 3);
    total = 0;
    for (int i = 0; i < 3; i++) assert(rt_scratch_place(&total, 0) == 0);
    assert(total == 0);

    /* A full batch of 32 builds of the size measured for 65,522 triangles. */
    u64 big[32];
    for (int i = 0; i < 31; i++) big[i] = 2434048;
    big[31] = 0;
    check(big, 32);

    /* Cap tiers from the working set, and the override. */
    const u64 gib = 1ULL << 30;
    assert(rt_scratch_cap_mib(0, NULL) == 64);
    assert(rt_scratch_cap_mib(8 * gib, NULL) == 16);
    assert(rt_scratch_cap_mib(12 * gib, NULL) == 16);
    assert(rt_scratch_cap_mib(12 * gib + 1, NULL) == 32);
    assert(rt_scratch_cap_mib(18186ULL << 20, NULL) == 32); /* base M5, 24 GB: 18,186 MiB */
    assert(rt_scratch_cap_mib(20 * gib, NULL) == 32);
    assert(rt_scratch_cap_mib(20 * gib + 1, NULL) == 64);
    assert(rt_scratch_cap_mib(48 * gib, NULL) == 64);
    assert(rt_scratch_cap_mib(18186ULL << 20, "8") == 8);
    assert(rt_scratch_cap_mib(18186ULL << 20, "1") == 1);
    assert(rt_scratch_cap_mib(18186ULL << 20, "256") == 256);
    assert(rt_scratch_cap_mib(18186ULL << 20, "0") == 32);
    assert(rt_scratch_cap_mib(18186ULL << 20, "257") == 32);
    assert(rt_scratch_cap_mib(18186ULL << 20, "-4") == 32);
    assert(rt_scratch_cap_mib(18186ULL << 20, "abc") == 32);
    assert(rt_scratch_cap_mib(18186ULL << 20, "") == 32);
    return 0;
}
SRC
} | clang -Wall -Wextra -Werror -x c - -o "$tmp/check"
"$tmp/check"
echo "metal rt scratch layout tests passed"
