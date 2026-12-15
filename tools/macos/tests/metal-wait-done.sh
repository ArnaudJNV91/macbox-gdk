#!/bin/sh
# Exercise the bridge's own completion bookkeeping (`mark_serial_done`,
# `completed_serial`, `wait_done_contiguous`) without Metal: out-of-order
# completions, the completion word a `wait` leaves behind, deadlines and the
# `gpu_dead()` exit. macOS only (os_unfair_lock, pthread_cond_timedwait_relative_np).
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/macbox-wait-done-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
pick() {
    # pick FILE SED-EXPRESSION: the bridge's own lines, or fail if they are gone.
    out=$(sed -n "$2" "$1")
    [ -n "$out" ] || { echo "metal-wait-done: nothing matched $2 in $1" >&2; exit 1; }
    printf '%s\n' "$out"
}
{
    cat <<'C'
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
typedef uint64_t u64;
C
    pick "$root/metal-bridge.sh" '/^static _Atomic int gpu_revoked;/p; /^static _Atomic int gpu_stopping;/p'
    pick "$root/metal-bridge.sh" '/^static inline int gpu_dead(void)/,/^}/p'
    pick "$root/metal-bridge.sh" '/^static os_unfair_lock done_lock = /,/^static int done_window_failed;/p'
    pick "$root/metal-bridge.sh" '/^static _Atomic u64 \*completion_word;/p'
    pick "$root/metal-bridge.sh" '/^static u64 now_ns(void)/,/^}/p'
    pick "$root/metal-bridge.sh" '/^static void mark_serial_done(u64 serial)/,/^}/p'
    pick "$root/metal-bridge.sh" '/^static u64 completed_serial(void)/,/^}/p'
    pick "$root/metal-bridge-submit.sh" '/^static u64 wait_done_contiguous(/,/^}/p'
    cat <<'C'

// What the Rust side reads as `COMPLETED`.
static _Atomic u64 completed_word;
static int failures;
#define CHECK(c, ...) do { if (!(c)) { failures++; fprintf(stderr, "FAIL line %d: ", __LINE__); \
    fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)

static void reset(void)
{
    if (done_bits != done_bits_inline) free(done_bits);
    memset(done_bits_inline, 0, sizeof(done_bits_inline));
    done_bits = done_bits_inline;
    done_words = 16;
    done_pending = 0;
    done_window_failed = 0;
    done_contiguous = 0;
    atomic_store(&completed_word, 0);
    atomic_store(&gpu_stopping, 0);
    atomic_store(&gpu_revoked, 0);
    completion_word = &completed_word;
}
static double ms_since(u64 t0) { return (double)(now_ns() - t0) / 1e6; }
static void sleep_ms(unsigned ms) { struct timespec t = { 0, (long)ms * 1000000L }; nanosleep(&t, NULL); }

// A completion handler that runs later on another thread.
struct later { unsigned after_ms; u64 first, last; int dead; u64 marked_at; };
static void *finish_later(void *p)
{
    struct later *l = p;
    sleep_ms(l->after_ms);
    l->marked_at = now_ns();
    if (l->dead) atomic_store(l->dead == 1 ? &gpu_stopping : &gpu_revoked, 1);
    for (u64 s = l->last; s >= l->first && s > 0; s--) mark_serial_done(s);
    return NULL;
}

// Stress: markers finish serials out of order, waiters ask for the next few
// and check the completion word is never behind what `wait` returned.
#define MARKERS 4
#define WAITERS 4
#define SERIALS 400000ull
static _Atomic int markers_left;
static _Atomic u64 waits, behind, timeouts;
static void *marker(void *p)
{
    u64 k = (u64)(uintptr_t)p;
    for (u64 s = k + 1; s <= SERIALS; s += MARKERS) {
        mark_serial_done(s);
        if ((s & 63) == k) sched_yield();
    }
    atomic_fetch_sub(&markers_left, 1);
    return NULL;
}
static void *waiter(void *p)
{
    unsigned seed = (unsigned)(uintptr_t)p;
    while (atomic_load(&markers_left) > 0) {
        u64 want = completed_serial() + 1 + (rand_r(&seed) & 7);
        if (want > SERIALS) want = SERIALS;
        u64 got = wait_done_contiguous(want, now_ns() + 5000000000ull);
        u64 word = atomic_load(&completed_word);
        atomic_fetch_add(&waits, 1);
        if (word < got) atomic_fetch_add(&behind, 1);
        if (got < want) atomic_fetch_add(&timeouts, 1);
    }
    return NULL;
}

int main(void)
{
    // Out of order: nothing moves until the gap closes; the word follows.
    reset();
    mark_serial_done(3);
    mark_serial_done(2);
    CHECK(completed_serial() == 0 && atomic_load(&completed_word) == 0, "moved before serial 1: %llu/%llu",
          (unsigned long long)completed_serial(), (unsigned long long)atomic_load(&completed_word));
    mark_serial_done(1);
    CHECK(completed_serial() == 3 && atomic_load(&completed_word) == 3, "gap closed: %llu/%llu",
          (unsigned long long)completed_serial(), (unsigned long long)atomic_load(&completed_word));

    // Farther out of order than the inline 1024-bit window: it grows, then shrinks back.
    reset();
    mark_serial_done(3000);
    CHECK(done_words > 16 && completed_serial() == 0, "window did not grow (%zu words)", done_words);
    for (u64 s = 2999; s >= 1; s--) mark_serial_done(s);
    CHECK(completed_serial() == 3000 && atomic_load(&completed_word) == 3000 && done_words == 16 && done_pending == 0,
          "after the gap: %llu, %zu words, %zu pending", (unsigned long long)completed_serial(), done_words, done_pending);

    // Already finished: returns at once with the word in step.
    reset();
    for (u64 s = 1; s <= 5; s++) mark_serial_done(s);
    u64 t0 = now_ns();
    u64 got = wait_done_contiguous(5, now_ns() + 1000000000ull);
    CHECK(got == 5 && atomic_load(&completed_word) >= got && ms_since(t0) < 5.0, "done: got %llu in %.2f ms",
          (unsigned long long)got, ms_since(t0));

    // Zero timeout: one look, no wait.
    reset();
    t0 = now_ns();
    got = wait_done_contiguous(1, now_ns());
    double zero_ms = ms_since(t0);
    CHECK(got == 0 && zero_ms < 2.0, "zero timeout: got %llu in %.2f ms", (unsigned long long)got, zero_ms);

    // Deadline: returns what the handlers reached once it passes.
    reset();
    t0 = now_ns();
    got = wait_done_contiguous(1, now_ns() + 30000000ull);
    double dl_ms = ms_since(t0);
    CHECK(got == 0 && dl_ms >= 29.0 && dl_ms < 200.0, "deadline 30 ms: got %llu after %.2f ms", (unsigned long long)got, dl_ms);

    // A completion wakes the waiter: two handlers finishing out of order.
    reset();
    struct later l = { 10, 1, 2, 0, 0 };
    pthread_t th;
    pthread_create(&th, NULL, finish_later, &l);
    got = wait_done_contiguous(2, now_ns() + 2000000000ull);
    u64 woke_at = now_ns();
    pthread_join(th, NULL);
    // Read the handler's time only once its thread has ended.
    double wake_ms = (double)(woke_at - l.marked_at) / 1e6;
    CHECK(got == 2 && atomic_load(&completed_word) >= got && wake_ms < 50.0, "woken: got %llu, %.3f ms after the handler",
          (unsigned long long)got, wake_ms);

    // gpu_dead() while waiting (teardown, then a revoked GPU): leaves at once
    // and reports only what the handlers reached, never the target.
    for (int dead = 1; dead <= 2; dead++) {
        reset();
        struct later d = { 10, 1, 0, dead, 0 };
        pthread_create(&th, NULL, finish_later, &d);
        t0 = now_ns();
        got = wait_done_contiguous(5, now_ns() + 2000000000ull);
        double dead_ms = ms_since(t0);
        pthread_join(th, NULL);
        CHECK(got == 0 && dead_ms < 100.0, "%s: got %llu after %.2f ms", dead == 1 ? "gpu_stopping" : "gpu_revoked",
              (unsigned long long)got, dead_ms);
    }
    CHECK(atomic_load(&done_waiters) == 0, "waiters left: %llu", (unsigned long long)atomic_load(&done_waiters));

    reset();
    atomic_store(&markers_left, MARKERS);
    pthread_t m[MARKERS], w[WAITERS];
    t0 = now_ns();
    for (uintptr_t i = 0; i < WAITERS; i++) pthread_create(&w[i], NULL, waiter, (void *)(i + 1));
    for (uintptr_t i = 0; i < MARKERS; i++) pthread_create(&m[i], NULL, marker, (void *)i);
    for (int i = 0; i < MARKERS; i++) pthread_join(m[i], NULL);
    for (int i = 0; i < WAITERS; i++) pthread_join(w[i], NULL);
    double stress_ms = ms_since(t0);
    CHECK(completed_serial() == SERIALS && atomic_load(&completed_word) == SERIALS, "stress end: %llu/%llu",
          (unsigned long long)completed_serial(), (unsigned long long)atomic_load(&completed_word));
    CHECK(atomic_load(&behind) == 0, "%llu of %llu waits returned a serial the completion word had not reached",
          (unsigned long long)atomic_load(&behind), (unsigned long long)atomic_load(&waits));
    CHECK(atomic_load(&timeouts) == 0, "%llu waits timed out", (unsigned long long)atomic_load(&timeouts));
    CHECK(atomic_load(&done_waiters) == 0, "waiters left: %llu", (unsigned long long)atomic_load(&done_waiters));

    printf("metal-wait-done: zero timeout %.3f ms, deadline 30 ms -> %.2f ms, wake %.3f ms after the handler; "
           "stress %llu serials, %llu waits, %llu behind the completion word, %.0f ms\n",
           zero_ms, dl_ms, wake_ms, SERIALS, (unsigned long long)atomic_load(&waits),
           (unsigned long long)atomic_load(&behind), stress_ms);
    if (failures) fprintf(stderr, "metal-wait-done: %d check(s) failed\n", failures);
    return failures ? 1 : 0;
}
C
} > "$tmp/wait-done.c"
cc -std=gnu11 -O2 -Wall -Wno-unused-function ${MACBOX_TEST_CFLAGS:-} -o "$tmp/wait-done" "$tmp/wait-done.c"
"$tmp/wait-done"
