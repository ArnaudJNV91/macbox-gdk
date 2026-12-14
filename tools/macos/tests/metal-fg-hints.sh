#!/bin/sh
# Exercise the actual bridge's pure-C frame generation hint helpers without
# Metal or assets: `fg_auto_env_on` (the idle note) and `fg_pre_hint_due`
# (the pre-UI copy hint).
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/macbox-fg-hints-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
    echo '#include <stdint.h>'
    echo '#include <string.h>'
    echo 'typedef uint64_t u64;'
    sed -n '/^static int fg_auto_env_on(/,/^}$/p' "$root/metal-bridge.sh"
    sh "$root/metal-bridge-fg-auto.sh" | sed -n '/^#define FG_PRE_HINT_NS/,/^}$/p'
    cat <<'C'
#include <assert.h>

#define S 1000000000ull

static int run(struct fg_pre_hint *h, u64 *t, int n, double used)
{
    int due = 0;
    for (int i = 0; i < n; i++) {
        *t += S / 30;
        due += fg_pre_hint_due(h, *t, used);
    }
    return due;
}

int main(void)
{
    assert(!fg_auto_env_on(NULL));
    assert(!fg_auto_env_on(""));
    assert(!fg_auto_env_on(" \t"));
    assert(!fg_auto_env_on("0"));
    assert(!fg_auto_env_on(" off "));
    assert(!fg_auto_env_on("false\n"));
    assert(fg_auto_env_on("1"));
    assert(fg_auto_env_on(" 1 "));
    assert(fg_auto_env_on("on"));
    assert(fg_auto_env_on("OFF"));  // As fg_auto.rs: case-sensitive.
    assert(fg_auto_env_on("00"));

    // At 30 masked frames/s from 5 s on; `run` feeds `n` frames of `used`
    // and returns how often the hint came due.
    struct fg_pre_hint h = {0};
    u64 t = 5 * S;
#define RUN(n, used) run(&h, &t, (n), (used))

    // The measured broken case: 9 of 13 stretches high (86-98%), 4 still
    // (3%), in 2 s stretches; due within a couple of minutes, once.
    static const double mix[13] = { 0.9, 0.03, 0.95, 0.86, 0.03, 0.98, 0.9, 0.03, 0.92, 0.88, 0.03, 0.97, 0.9 };
    int due = 0, frames = 0;
    while (!due && frames < 120 * 30)
        for (int i = 0; i < 13 && !due; i++, frames += 60) due += RUN(60, mix[i]);
    assert(due == 1);
    assert(frames > 60 * 30 && frames <= 100 * 30);  // Net 0.38 s/s: about 79 s.
    assert(RUN(30 * 600, 0.95) == 0);  // Only once.

    // A healthy title over a long session: gameplay low with 20 s menus or
    // fades over a live scene (high) every 2 minutes, and HUD-heavy stretches
    // in between: never due.
    h = (struct fg_pre_hint){0};
    for (int i = 0; i < 60; i++) {
        assert(!RUN(20 * 30, 0.95));
        assert(!RUN(60 * 30, 0.05));
        assert(!RUN(40 * 30, 0.45));
    }
    assert(h.high == 0);

    // A low stretch drains what a high stretch added, and not below zero.
    h = (struct fg_pre_hint){0};
    assert(!RUN(20 * 30 + 1, 0.9));
    u64 high = h.high;
    assert(high > 19 * S && high < 21 * S);
    assert(!RUN(10 * 30, 0.1));
    assert(h.high > high - 11 * S && h.high < high - 9 * S);
    assert(!RUN(60 * 30, 0.1));
    assert(h.high == 0);
    assert(!RUN(10 * 30 + 1, 0.9));
    assert(h.high > 9 * S && h.high < 11 * S);  // From zero, no debt.

    // 30% to 60%, and exactly 60%, leave the count alone.
    high = h.high;
    assert(!RUN(60 * 30, 0.45));
    assert(!RUN(60 * 30, 0.60));
    assert(!RUN(60 * 30, 0.30));
    assert(h.high == high);

    // A gap of over 1 s adds nothing and keeps the count; the frame after
    // it counts from there.
    t += 5 * S;
    assert(!fg_pre_hint_due(&h, t, 0.9));
    assert(h.high == high);
    t += 5 * S;
    assert(!fg_pre_hint_due(&h, t, 0.1));
    assert(h.high == high);
    due = RUN(21 * 30, 0.9);
    assert(due == 1);
    return 0;
}
C
} | "${CC:-cc}" -std=c11 -Wall -Wextra -Werror -x c - -o "$tmp/check"
"$tmp/check"
echo "metal-fg-hints: ok"
