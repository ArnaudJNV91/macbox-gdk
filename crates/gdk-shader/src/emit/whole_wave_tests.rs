//! Whole-wave code and first-lane reads under a narrowed EXEC in programs
//! run as two 32-lane halves (`Options::halves_whole_wave`, `walk`,
//! "Whole-wave code"; `lower::exchange`; `internal notes`). The
//! translation tests run on any host; the GPU tests (Windows) run the
//! programs on every hardware adapter and compare with the console's values.
//!
//! The programs have the shape of the title's ray bin offsets
//! (`a whole-wave binning compute shader`): inside an `if` that only some
//! lanes take, the console's compiler sets EXEC to every lane for a wave's
//! sum (`s_or_saveexec_b64 s, -1`), so lanes outside the `if` run that code
//! too; then, under the `if`'s EXEC again, one lane's value is read with
//! `v_readfirstlane_b32` (the base an atomic returned).

use super::halves_local_tests::{PROLOGUE, S_ENDPGM, V16_IS_32_TIMES_V0, native, sop1, store};
use super::lower::{self, HalvesLocal, Mac};
use super::walk;
use super::walk_tests::translated;
use crate::{gfx10, io, ir, resource, structure};

const EXEC: u8 = 126;
/// `v_mov_b32 v1, 0`.
const V1_IS_0: u32 = 0x7E02_0280;
/// `s_mov_b64 s[2:3], exec` and back.
const SAVE: u32 = sop1(2, 0x04, EXEC);
const RESTORE: u32 = sop1(EXEC, 0x04, 2);
/// `v_cmpx_lt_u32 exec, 29, v0`: the lanes inside are those from 30 on.
const INSIDE: u32 = 0x7DA2_009D;
/// `s_mov_b32 s20, 0`; and the loop's end: `s_add_u32 s20, s20, 1`,
/// `s_cmp_lt_u32 s20, 2`, `s_cbranch_scc1` back over `body` words.
const S20_IS_0: u32 = sop1(20, 0x03, 128);
fn twice(body: u32) -> [u32; 3] {
    [0x8014_8114, 0xBF0A_8214, 0xBF85_0000 | (0x1_0000 - (body + 3))]
}

/// `s_cbranch_execz` over `n` words.
const fn execz(n: u32) -> u32 {
    0xBF88_0000 | n
}

/// The `if`'s body: whole-wave code puts each lane's thread id, or 0 for
/// a lane outside the `if`, in v2; under the `if`'s EXEC again the lanes
/// count the `if`'s lanes and read the first one's v2, and v1 takes
/// `first * 256 + count`. v2 is not read after the `if`.
const BODY: [u32; 10] = [
    sop1(18, 0x25, 193), // s_or_saveexec_b64 s[18:19], -1
    0xD501_0002,
    0x004A_0080,          // v_cndmask_b32 v2, 0, v0, s[18:19]
    sop1(EXEC, 0x04, 18), // s_mov_b64 exec, s[18:19]
    sop1(12, 0x10, 18),   // s_bcnt1_i32_b64 s12, s[18:19]
    0x7E1A_0502,          // v_readfirstlane_b32 s13, v2
    0x8F0D_880D,          // s_lshl_b32 s13, s13, 8
    0x800D_0C0D,          // s_add_u32 s13, s13, s12
    0x7E02_020D,          // v_mov_b32 v1, s13
    RESTORE,
];

/// Each lane stores 0 first; then the `if` over the lanes from 30 on.
fn start() -> Vec<u32> {
    let mut w = PROLOGUE.to_vec();
    w.extend([V16_IS_32_TIMES_V0, V1_IS_0]);
    w.extend(store(1, 0));
    w
}

/// The `if` once. On the console lanes 0 to 29 store 0 and lanes 30 to 63
/// store 30 * 256 + 34 = 7,714; a second console wave (lanes 64 to 127, all
/// inside) stores 64 * 256 + 64 = 16,448. Each half on its own would store
/// 7,682 (lanes 30, 31) and 8,224.
fn in_an_if() -> Vec<u32> {
    let mut w = start();
    w.extend([SAVE, INSIDE, execz(BODY.len() as u32 - 1)]);
    w.extend(BODY);
    w.extend(store(1, 0));
    w.push(S_ENDPGM);
    w
}

/// The same `if` twice round a loop the group goes round together, as the
/// title's program goes round its bins: the same values.
fn in_a_loop() -> Vec<u32> {
    let mut w = start();
    w.push(S20_IS_0);
    let body = 3 + BODY.len() as u32;
    w.extend([SAVE, INSIDE, execz(BODY.len() as u32 - 1)]);
    w.extend(BODY);
    w.extend(twice(body));
    w.extend(store(1, 0));
    w.push(S_ENDPGM);
    w
}

/// [`in_an_if`] storing v2 as well after the `if` (at `+4`): what the
/// whole-wave code left in a lane outside the `if` is read, so the walk
/// must not open it.
fn whole_wave_value_read_after() -> Vec<u32> {
    let mut w = start();
    w.extend([SAVE, INSIDE, execz(BODY.len() as u32 - 1)]);
    w.extend(BODY);
    w.extend(store(1, 0));
    w.extend(store(2, 4));
    w.push(S_ENDPGM);
    w
}

/// `v_cmp_gt_u32 vcc, 38, v0`: threads 30 to 37 (of those inside).
const BELOW_38: u32 = 0x7D88_00A6;
/// `s_and_saveexec_b64 s[4:5], vcc` and back.
const ONLY_BELOW_38: u32 = sop1(4, 0x24, 106);
const BACK: u32 = sop1(EXEC, 0x04, 4);

/// A DS instruction on the dword at `v<addr>`, data `v<data>`, result
/// `v<dst>`.
const fn ds(op: u32, addr: u8, data: u8, dst: u8) -> [u32; 2] {
    [0xD800_0000 | op << 18, (dst as u32) << 24 | (data as u32) << 8 | addr as u32]
}

/// The shape of the title's ray budgeting with ray bins
/// (`a wave-compaction compute shader`): behind an early-out (the
/// lanes from 30 on stay), threads 30 to 37 clear an LDS counter, every lane
/// left adds 1, and threads 30 to 37 read it back. One console wave runs
/// it in lockstep, without a barrier: they store 34, every other lane 0.
fn lds_behind_an_early_out() -> Vec<u32> {
    let mut w = start();
    w.extend([INSIDE, execz(15)]);
    w.extend([0x7E06_0280, 0x7E08_0281, BELOW_38, ONLY_BELOW_38]); // v3 = 0, v4 = 1
    w.extend(ds(13, 3, 1, 0)); // ds_write_b32 v3, v1
    w.push(BACK);
    w.extend(ds(0, 3, 4, 0)); // ds_add_u32 v3, v4
    w.push(ONLY_BELOW_38);
    w.extend(ds(54, 3, 0, 1)); // ds_read_b32 v1, v3
    w.push(BACK);
    w.extend(store(1, 0));
    w.push(S_ENDPGM);
    w
}

/// `words` as [`translated`] has it, with 4 bytes of LDS, on a host of
/// narrow waves (as under Wine, where barriers can order a split wave's
/// LDS), LDS raced between the halves where `race` asks
/// (`Options::halves_shared_lds`), and as `emit::walk::exact` does with the
/// switch: raced only in the lowering that finds the places to open.
fn with_lds(words: &[u32], reads: bool, race: bool, mac: Mac) -> Result<lower::Lowered, crate::ShaderError> {
    let native = native(words, 64, 4);
    let p = ir::build(&native.code, native.wave64, native.vgprs).expect("ir::build");
    let st = structure::structure(&p).expect("structure");
    let res = resource::track(&p, &native.layout, native.stage, Some(&st)).expect("track");
    let io = io::raise(&p, &native).expect("io::raise");
    let lower = |(p, st, io, res): walk::Stages<'_>, reads: bool, race: bool| {
        lower::lower(&lower::Parts {
            native: &native,
            p,
            st,
            io,
            res,
            inputs: Vec::new(),
            outputs: Vec::new(),
            prims: Vec::new(),
            mesh_stride: 0,
            view_marks: false,
            atomic_locks: false,
            atomic_lock_rounds: false,
            atomic_umax: false,
            bias_as_gradients: false,
            narrow_waves: true,
            halves_local: HalvesLocal { reads, lds: race },
            mac,
            host_wave32: true,
        })
    };
    let start = (&p, &st, &io, &res);
    let walked = |stages: walk::Stages<'_>, local: bool| {
        let lds_part = mac.whole_wave && !mac.whole_wave_no_lds;
        lower(stages, local, if lds_part { local } else { race })
    };
    if mac.walk
        && let Some(exact) = walk::open(&native, start, mac.whole_wave, walked)
    {
        return Ok(exact);
    }
    lower(start, reads, race)
}

fn walking(whole_wave: bool) -> Mac {
    Mac {
        exchange: true,
        walk: true,
        whole_wave,
        ..Mac::default()
    }
}

/// The hand-encoded words are the instructions their comments name.
#[test]
fn the_test_programs_are_what_their_comments_say() {
    // (Decoded with an end after them, as a program has.)
    let text = |words: &[u32]| {
        let code: Vec<u8> = words
            .iter()
            .chain(&[S_ENDPGM])
            .flat_map(|w| w.to_le_bytes())
            .collect();
        let insts = gfx10::decode(&code).expect("decodes");
        let n = insts.len() - 1;
        insts[..n].iter().map(|i| i.text(true)).collect::<Vec<_>>().join("\n")
    };
    let body = text(&BODY);
    let want = [
        "s_or_saveexec_b64 s[18:19], -1",
        "v_cndmask_b32 v2, 0, v0, s[18:19]",
        "s_mov_b64 exec, s[18:19]",
        "s_bcnt1_i32_b64 s12, s[18:19]",
        "v_readfirstlane_b32 s13, v2",
        "s_lshl_b32 s13, s13, 8",
        "s_add_u32 s13, s13, s12",
        "v_mov_b32 v1, s13",
        "s_mov_b64 exec, s[2:3]",
    ]
    .join("\n");
    assert_eq!(body, want);
    let head = "s_mov_b64 s[2:3], exec\nv_cmpx_lt_u32 exec, 29, v0\ns_cbranch_execz";
    for words in [in_an_if(), in_a_loop(), whole_wave_value_read_after()] {
        let all = text(&words);
        assert!(all.contains(head) && all.contains(&want), "{all}");
    }
    let lds = text(&lds_behind_an_early_out());
    let want_lds = "v_mov_b32 v3, 0\nv_mov_b32 v4, 1\nv_cmp_gt_u32 vcc, 38, v0\n\
                    s_and_saveexec_b64 s[4:5], vcc\nds_write_b32 v3, v1\ns_mov_b64 exec, s[4:5]\n\
                    ds_add_u32 v3, v4\ns_and_saveexec_b64 s[4:5], vcc\nds_read_b32 v1, v3\n\
                    s_mov_b64 exec, s[4:5]";
    assert!(lds.contains(want_lds) && lds.contains("v_cmpx_lt_u32 exec, 29, v0"), "{lds}");
    let looped = text(&in_a_loop());
    let tail = "s_add_u32 s20, s20, 1\ns_cmp_lt_u32 s20, 2\ns_cbranch_scc1";
    assert!(looped.contains("s_mov_b32 s20, 0") && looped.contains(tail), "{looped}");
}

/// Without the switch the walk does not open the `if` (lanes outside it run
/// its whole-wave code), so the count and the first lane are refused, or
/// with half-local reads each half's own. With it the program translates
/// with every read across the halves handed over: the same translation with
/// half-local reads or without, and other than the half-local one.
#[test]
fn whole_wave_code_in_an_if_is_walked_and_its_reads_handed_over() {
    for (what, words) in [("if", in_an_if()), ("loop", in_a_loop())] {
        let halves = |reads, mac| translated(&words, 64, true, reads, mac);
        assert!(halves(false, walking(false)).is_err(), "{what}: refused without the switch");
        let local = halves(true, walking(false)).expect("half-local");
        let on = halves(false, walking(true)).unwrap_or_else(|e| panic!("{what}: {e}"));
        assert_eq!(on.wave_size, Some(32), "{what}");
        // The EXEC count, the first lane's ballot and its value.
        assert!(on.exchanges >= 3, "{what}: {} exchanges", on.exchanges);
        let with_local = halves(true, walking(true)).expect("handed over");
        assert_eq!(with_local.dxil, on.dxil, "{what}");
        assert_ne!(local.dxil, on.dxil, "{what}");
        // Two console waves in a group.
        translated(&words, 128, true, false, walking(true))
            .unwrap_or_else(|e| panic!("{what}, two waves: {e}"));
        // A host of 64-lane waves answers by itself, switch or not.
        let whole = |mac| translated(&words, 64, false, false, mac).expect("one wave64").dxil;
        assert_eq!(whole(walking(true)), whole(Mac::default()), "{what}");
        #[cfg(windows)]
        if let Ok(mut v) = super::validator::Validator::load(
            super::validator::Validator::default_path().as_deref(),
        ) {
            v.validate(&mut on.dxil.clone())
                .unwrap_or_else(|e| panic!("{what}: DXIL validation failed: {e}"));
        }
    }
}

fn fast_first() -> Mac {
    Mac {
        fast_first: true,
        ..walking(true)
    }
}

/// With `Options::halves_fast_first` (after staged-copy's `FAST_EXCHANGE`)
/// the first lane is handed over at one barrier: the program translates the
/// same way otherwise (half-local reads or not), with one exchange and at
/// least one group barrier less, and a host of 64-lane waves is untouched.
#[test]
fn the_first_lane_goes_over_at_one_barrier_with_the_switch() {
    for (what, words) in [("if", in_an_if()), ("loop", in_a_loop())] {
        for threads in [64, 128] {
            let halves = |reads, mac| translated(&words, threads, true, reads, mac);
            let two = halves(false, walking(true)).unwrap_or_else(|e| panic!("{what}: {e}"));
            let one = halves(false, fast_first()).unwrap_or_else(|e| panic!("{what}: {e}"));
            assert_eq!(one.wave_size, Some(32), "{what}");
            assert_eq!(one.exchanges + 1, two.exchanges, "{what}, {threads} threads");
            assert_eq!(one.lane_exchanges, 0, "{what}, {threads} threads");
            assert!(one.barriers < two.barriers, "{what}: {} against {}", one.barriers, two.barriers);
            assert_ne!(one.dxil, two.dxil, "{what}");
            let with_local = halves(true, fast_first()).expect("handed over");
            assert_eq!(with_local.dxil, one.dxil, "{what}");
        }
        let whole = |mac| translated(&words, 64, false, false, mac).expect("one wave64").dxil;
        assert_eq!(whole(fast_first()), whole(Mac::default()), "{what}");
        #[cfg(windows)]
        if let Ok(mut v) = super::validator::Validator::load(
            super::validator::Validator::default_path().as_deref(),
        ) {
            let mut dxil = translated(&words, 64, true, false, fast_first()).expect("one").dxil;
            v.validate(&mut dxil)
                .unwrap_or_else(|e| panic!("{what}: DXIL validation failed: {e}"));
        }
    }
}

/// The rule of the one hand-over against the console's first lane: each
/// half's ballot and the value of its own lowest lane in EXEC (lane 0 for
/// none), and the lower half's value unless only the upper half has lanes;
/// over many EXEC masks, groups whose last console wave ends in its lower
/// half, and every console wave of a group.
#[test]
fn one_hand_over_picks_the_consoles_first_lane() {
    let mut seed = 0x9E37_79B9_7F4A_7C15u64;
    let mut next = || {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed
    };
    let value = |lane: u32| 1000 + lane;
    let mut masks: Vec<u64> = vec![0, 1, 1 << 31, 1 << 32, 1 << 63, u64::MAX, 0xFFFF_FFFF, !0xFFFF_FFFF, 0x3_0000_0000];
    masks.extend((0..2000).map(|_| next() & next()));
    masks.extend((0..64).map(|b| 1u64 << b));
    let mut checked = 0;
    for threads in [33u32, 40, 64, 96, 100, 128, 160] {
        for wave in 0..threads.div_ceil(64) {
            let lanes = (threads - 64 * wave).min(64);
            let present = if lanes == 64 { u64::MAX } else { (1u64 << lanes) - 1 };
            for &m in &masks {
                let exec = m & present;
                let first = if exec == 0 { 0 } else { exec.trailing_zeros() };
                let console = value(64 * wave + first);
                // Each half, as the host's ballot and lane read give it.
                let half = |h: u32| -> Option<(u32, u32)> {
                    (32 * h < lanes).then(|| {
                        let bits = (exec >> (32 * h)) as u32;
                        let lane = if bits == 0 { 0 } else { bits.trailing_zeros() };
                        (bits, value(64 * wave + 32 * h + lane))
                    })
                };
                let (lo_bits, lo) = half(0).expect("every console wave has a lower half");
                let (hi_bits, hi) = half(1).unwrap_or((0, 0));
                let picked = if lo_bits != 0 || hi_bits == 0 { lo } else { hi };
                assert_eq!(picked, console, "{threads} threads, wave {wave}, EXEC {exec:#x}");
                checked += 1;
            }
        }
    }
    assert!(checked > 10_000, "{checked}");
}

/// A VGPR the whole-wave code wrote is read after the `if`: a lane outside
/// it would see what that code left, where on the console (whose wave went
/// round the `if` when no lane was inside) it sees the old value. The walk
/// leaves such an `if` alone, and the translation is what it was without
/// the switch.
#[test]
fn whole_wave_code_whose_vgpr_is_read_after_stays_as_it_was() {
    let words = whole_wave_value_read_after();
    let halves = |reads, mac| translated(&words, 64, true, reads, mac);
    assert!(halves(false, walking(true)).is_err());
    let on = halves(true, walking(true)).expect("half-local").dxil;
    let off = halves(true, walking(false)).expect("half-local").dxil;
    assert_eq!(on, off);
}

/// Without the switch the LDS behind the early-out is refused (no block
/// every lane runs holds a place for a barrier), or with
/// `MACBOX_HALVES_SHARED_LDS` raced. With it the walk opens the early-out
/// and the program translates with group barriers, raced or not asked:
/// the same bytes, and other than the raced ones.
#[test]
fn lds_behind_an_early_out_is_walked_and_ordered() {
    let words = lds_behind_an_early_out();
    assert!(with_lds(&words, false, false, walking(false)).is_err());
    let raced = with_lds(&words, true, true, walking(false)).expect("raced");
    // (Ordered by barriers, it no longer needs the console's lanes.)
    let on = with_lds(&words, false, false, walking(true)).expect("ordered");
    let on_raced = with_lds(&words, true, true, walking(true)).expect("ordered");
    assert_eq!(on.dxil, on_raced.dxil);
    assert_ne!(on.dxil, raced.dxil);
}

/// With the LDS part left out (`MACBOX_HALVES_WHOLE_WAVE_LDS` not naming
/// the program) the LDS behind the early-out is as without the switch:
/// refused, or raced with the same bytes.
#[test]
fn without_the_lds_part_the_lds_stays_as_it_was() {
    let words = lds_behind_an_early_out();
    let no_lds = Mac {
        whole_wave_no_lds: true,
        ..walking(true)
    };
    assert!(with_lds(&words, false, false, no_lds).is_err());
    let raced = with_lds(&words, true, true, walking(false)).expect("raced").dxil;
    assert_eq!(with_lds(&words, true, true, no_lds).expect("raced").dxil, raced);
}

/// Multi-wave64 compute shader (`128` threads) whose divergent `s_cbranch_execz`
/// cannot be opened by `walk` (because a VGPR written inside is read after):
/// refused without `paired_waves` when `halves_local = false`, and translated
/// cleanly with `paired_waves = true` (each 32-thread host SIMD group executes
/// one full 64-lane console wave, so the emitted shader has `128 / 2 = 64` host
/// threads per group and zero threadgroup barriers).
#[test]
fn paired_waves_translates_multi_wave64_without_halves_local() {
    let run_emit = |words: &[u32], threads: u32, lds: u32, opts: super::Options| {
        let n = native(words, threads, lds);
        let bytes = crate::dxbc::build(&[]);
        let c = crate::dxbc::Container::parse(&bytes).unwrap();
        let p = ir::build(&n.code, n.wave64, n.vgprs).expect("ir::build");
        let st = structure::structure(&p).expect("structure");
        let res = resource::track(&p, &n.layout, n.stage, Some(&st)).expect("track");
        let io = io::raise(&p, &n).expect("io::raise");
        super::emit_with(&c, &n, &p, &st, &io, &res, opts)
    };
    let words = whole_wave_value_read_after();
    let base = super::Options {
        host_wave32: true,
        narrow_waves: true,
        halves_exchange: true,
        halves_walk: true,
        halves_whole_wave: true,
        halves_local: false,
        halves_shared_lds: false,
        paired_waves: false,
        ..Default::default()
    };
    assert!(
        run_emit(&words, 128, 0, base).is_err(),
        "expected refusal without paired_waves when halves_local=false"
    );
    let paired = super::Options {
        paired_waves: true,
        ..base
    };
    let shader = run_emit(&words, 128, 0, paired).expect("paired_waves should translate");
    assert!(!shader.dxil.is_empty());
    // Also verify LDS-using multi-wave64 shader translates with paired_waves=true.
    let lds_words = lds_behind_an_early_out();
    let shader_lds =
        run_emit(&lds_words, 128, 16, paired).expect("paired_waves with LDS should translate");
    assert!(!shader_lds.dxil.is_empty());
    // Non-multiple-of-64 threadgroup (e.g. 100 threads = [10,10,1]) pads to 2 host waves.
    let shader_100 =
        run_emit(&words, 100, 0, paired).expect("paired_waves with 100 threads should translate");
    assert!(!shader_100.dxil.is_empty());
}

/// An append (`InterlockedAdd(counter, 1)` per lane, the slot back), as the
/// console's compiler builds it for a wave (0xjohnnydev/macbox-gdk#54):
/// each lane's rank among the active lanes (`v_mbcnt` of EXEC), one atomic
/// of the wave's lane count by its first active lane (`s_ff1` of EXEC
/// against the lane's own index, `v_mbcnt` of all ones), and that lane's
/// result, the base, read back by every lane (`v_readfirstlane`). Each
/// active lane stores its slot, base + rank. Every lane's `v1` holds the
/// count before the atomic, so a base read from a lane that did not run it
/// gives wrong slots, not ones that are only right while the counter is 0.
fn append_core() -> Vec<u32> {
    let mut w = Vec::new();
    w.extend(super::halves_local_tests::vop3(6, 0x365, 126, 128, 0)); // v_mbcnt_lo_u32_b32 v6, exec_lo, 0
    w.extend(super::halves_local_tests::vop3(6, 0x366, 127, 256 + 6, 0)); // v_mbcnt_hi_u32_b32 v6, exec_hi, v6
    w.extend(super::halves_local_tests::vop3(7, 0x365, 193, 128, 0)); // v_mbcnt_lo_u32_b32 v7, -1, 0
    w.extend(super::halves_local_tests::vop3(7, 0x366, 193, 256 + 7, 0)); // v_mbcnt_hi_u32_b32 v7, -1, v7
    w.extend([
        sop1(12, 0x10, EXEC), // s_bcnt1_i32_b64 s12, exec
        sop1(14, 0x14, EXEC), // s_ff1_i32_b64 s14, exec
        0x7E02_020C,          // v_mov_b32 v1, s12
        SAVE,
        0x7DA4_0E0E, // v_cmpx_eq_u32 exec, s14, v7
        0xE0C8_4004,
        0x800A_0100, // buffer_atomic_add v1, v0, s[40:43], 0 offset:4 glc (no offen)
        0xBF8C_3F70, // s_waitcnt vmcnt(0)
        RESTORE,
        0x7E1A_0501, // v_readfirstlane_b32 s13, v1
        0x4A06_0C0D, // v_add_nc_u32 v3, s13, v6
    ]);
    w.extend(store(3, 0));
    w
}

/// The append by every lane: lane `l` stores `l` in the one wave of a group
/// of 64; each wave of a bigger group gets its own run of 64.
fn append() -> Vec<u32> {
    let mut w = PROLOGUE.to_vec();
    w.push(V16_IS_32_TIMES_V0);
    w.extend(append_core());
    w.push(S_ENDPGM);
    w
}

/// The append inside an `if` only the lanes from 30 on take, as a list of
/// the tiles that pass a test is built: lanes 30 to 63 store 0 to 33 (the
/// first active lane is 30, in the lower half), the others store nothing.
fn append_in_an_if() -> Vec<u32> {
    let core = append_core();
    let mut w = PROLOGUE.to_vec();
    w.push(V16_IS_32_TIMES_V0);
    w.extend([sop1(8, 0x04, EXEC), INSIDE, execz(core.len() as u32)]); // s_mov_b64 s[8:9], exec
    w.extend(core);
    w.push(sop1(EXEC, 0x04, 8)); // s_mov_b64 exec, s[8:9]
    w.push(S_ENDPGM);
    w
}

/// The translation settings of `tools/macos/run.sh` on Apple Silicon (a
/// host of 32-lane waves under Wine, so narrow waves; its `MACBOX_HALVES_*`
/// defaults, paired waves off as the `low-ram` preset leaves them).
fn run_sh() -> super::Options {
    super::Options {
        host_wave32: true,
        narrow_waves: true,
        halves_local: true,
        halves_shared_lds: true,
        lds_order: true,
        lds_rounds: true,
        halves_order: true,
        halves_exchange: true,
        halves_walk: true,
        halves_whole_wave: true,
        halves_group_skip: true,
        halves_fast_first: true,
        paired_waves: false,
        ..Default::default()
    }
}

/// `words` (a compute program of one group of `threads`) translated as
/// MacBox translates it at run time, with `options`.
fn emitted(
    words: &[u32],
    threads: u32,
    options: super::Options,
) -> Result<super::HostShader, crate::ShaderError> {
    let n = native(words, threads, 0);
    let bytes = crate::dxbc::build(&[]);
    let c = crate::dxbc::Container::parse(&bytes).expect("an empty container");
    let p = ir::build(&n.code, n.wave64, n.vgprs).expect("ir::build");
    let st = structure::structure(&p).expect("structure");
    let res = resource::track(&p, &n.layout, n.stage, Some(&st)).expect("track");
    let io = io::raise(&p, &n).expect("io::raise");
    super::emit_with(&c, &n, &p, &st, &io, &res, options)
}

/// The append's words are the instructions their comments name.
#[test]
fn the_append_is_what_its_comments_say() {
    let code: Vec<u8> = append().iter().flat_map(|w| w.to_le_bytes()).collect();
    let text: Vec<String> = gfx10::decode(&code)
        .expect("decode")
        .iter()
        .map(|i| i.text(true))
        .collect();
    let at = |s: &str| {
        text.iter()
            .position(|t| t.starts_with(s))
            .unwrap_or_else(|| panic!("no {s} in {text:#?}"))
    };
    assert_eq!(text[at("v_mbcnt_lo")], "v_mbcnt_lo_u32_b32 v6, exec_lo, 0");
    assert_eq!(text[at("v_mbcnt_hi")], "v_mbcnt_hi_u32_b32 v6, exec_hi, v6");
    assert_eq!(text[at("s_ff1")], "s_ff1_i32_b64 s14, exec");
    // The first active lane by its own index, not by its rank: the two
    // differ when EXEC does not start at lane 0 (in the `if`).
    let has = |want: &str| text.iter().any(|t| t == want);
    assert!(has("v_mbcnt_lo_u32_b32 v7, -1, 0"), "{text:#?}");
    assert!(has("v_mbcnt_hi_u32_b32 v7, -1, v7"), "{text:#?}");
    assert_eq!(text[at("v_cmpx")], "v_cmpx_eq_u32 exec, s14, v7");
    // Every lane's v1 holds the count before the election.
    assert!(at("v_mov_b32 v1, s12") < at("v_cmpx"));
    // Neither `offen` nor `idxen`: the address VGPR (printed v0) is unused.
    let atomic = &text[at("buffer_atomic_add")];
    assert_eq!(atomic, "buffer_atomic_add v1, v0, s[40:43], 0 offset:4 glc");
    assert_eq!(text[at("v_readfirstlane")], "v_readfirstlane_b32 s13, v1");
    assert_eq!(text[at("v_add_nc")], "v_add_nc_u32 v3, s13, v6");

    // In the `if`, a wave with no lane inside skips to the restore of EXEC.
    let code: Vec<u8> = append_in_an_if()
        .iter()
        .flat_map(|w| w.to_le_bytes())
        .collect();
    let insts = gfx10::decode(&code).expect("decode");
    let skip = insts
        .iter()
        .position(|i| i.text(true).starts_with("s_cbranch_execz"))
        .expect("a skip");
    let restore = insts
        .iter()
        .position(|i| i.text(true) == "s_mov_b64 exec, s[8:9]")
        .expect("a restore");
    let target = format!("label_{:04X}", insts[restore].offset);
    assert_eq!(insts[skip].text(true), format!("s_cbranch_execz {target}"));
    assert_eq!(insts[skip - 1].text(true), "v_cmpx_lt_u32 exec, 29, v0");
}

/// With `run.sh`'s settings the appends translate for a host of 32-lane
/// waves (their slots are checked on the GPU). With half-local reads and
/// none of its `MACBOX_HALVES_*` hand-overs they translate too, but there
/// each half starts at the one base (measured on Apple Silicon through
/// D3DMetal): the overlap of 0xjohnnydev/macbox-gdk#54.
#[test]
fn the_appends_translate_in_halves_with_run_sh_settings() {
    for (what, words) in [("append", append()), ("in an if", append_in_an_if())] {
        for threads in [64, 128] {
            let shader = emitted(&words, threads, run_sh())
                .unwrap_or_else(|e| panic!("{what}, {threads} threads: {e}"));
            assert!(!shader.dxil.is_empty(), "{what}, {threads} threads");
        }
    }
}

/// What is wrong with one group's slots from [`append`] (`got[l]` from
/// lane `l`), for a group of whole console waves of 64 whose waves take
/// their runs from the counter in whatever order they reach it: one line
/// per problem, none if the slots are right.
fn slot_problems(got: &[u32]) -> Vec<String> {
    let mut problems = Vec::new();
    // Each wave: a run of 64 from its base, in rank order (lane i at base + i).
    let mut bases: Vec<u32> = got.chunks(64).map(|wave| wave[0]).collect();
    for (w, wave) in got.chunks(64).enumerate() {
        let base = wave[0];
        for (i, &slot) in wave.iter().enumerate() {
            if slot != base + i as u32 {
                problems.push(format!(
                    "wave {w}, lane {i}: slot {slot}, its run from {base} gives {}",
                    base + i as u32
                ));
            }
        }
    }
    // Between the waves: their runs tile 0..64 * waves, in any order, so
    // no two waves share a run and none is left out.
    bases.sort_unstable();
    let tiled: Vec<u32> = (0..bases.len() as u32).map(|w| 64 * w).collect();
    if bases != tiled {
        problems.push(format!(
            "the waves' bases are {bases:?}, not {tiled:?} in some order"
        ));
    }
    problems
}

/// Metal source is made only when asked for, and asking changes nothing else.
#[test]
fn metal_source_is_made_only_when_asked_for() {
    for (what, words) in [("if", in_an_if()), ("loop", in_a_loop())] {
        for threads in [64, 128] {
            let off = emitted(&words, threads, run_sh()).expect("translates");
            let asked = super::Options { direct_msl: true, ..run_sh() };
            let mut on = emitted(&words, threads, asked).expect("translates");
            assert!(off.msl.is_none(), "{what}, {threads} threads: made unasked");
            let (source, group) = on.msl.take().expect("asked for");
            assert!(source.contains("main_cs"), "{what}: {source}");
            assert_eq!(group, [threads, 1, 1], "{what}");
            assert_eq!(on, off, "{what}, {threads} threads: the rest differs");
        }
    }
}

/// A UAV store, then a load of it, with no barrier between: what
/// [`super::halves_order_sites`] notes.
fn store_then_load() -> Vec<u32> {
    let mut w = start();
    w.extend([0xE030_1000, 0x800A_0410]); // buffer_load_dword v4, v16, s[40:43], 0 offen
    w.push(0xBF8C_3F70); // s_waitcnt vmcnt(0)
    w.extend(store(4, 4));
    w.push(S_ENDPGM);
    w
}

/// A lowering used again leaves what it found, as the translation made last.
#[test]
fn a_lowering_used_again_leaves_its_halves_order() {
    let n = native(&store_then_load(), 64, 0);
    let bytes = crate::dxbc::build(&[]);
    let c = &crate::dxbc::Container::parse(&bytes).expect("an empty container");
    let p = &ir::build(&n.code, n.wave64, n.vgprs).expect("ir::build");
    let st = &structure::structure(p).expect("structure");
    let res = &resource::track(p, &n.layout, n.stage, Some(st)).expect("track");
    let io = &io::raise(p, &n).expect("io::raise");
    let input = super::EmitInput { c, native: &n, p, st, io, res };
    let mut tried = super::Tried::default();
    super::FORMS.set(0);
    let first = tried.lower(&input, run_sh()).expect("translates");
    let found = super::halves_order_sites();
    assert_eq!(found, Some([1, 0]));
    let again = tried.lower(&input, run_sh()).expect("translates");
    assert_eq!(super::halves_order_sites(), found);
    assert!(again == first, "another translation");
    assert_eq!(super::FORMS.get(), 1, "lowered again");
}

/// A program is lowered once for each set of options it is tried with, and
/// comes out as it does when every try lowers it again.
#[test]
fn a_program_is_lowered_once_for_each_set_of_options() {
    let mut plain = start();
    plain.extend(store(0, 0));
    plain.push(S_ENDPGM);
    // With run.sh's settings and 64 threads: the lowerings left, and those
    // made when none is kept.
    let programs = [
        ("plain", plain, Some((2, 3))),
        ("store, then load", store_then_load(), Some((2, 3))),
        ("append", append(), None),
        ("append in an if", append_in_an_if(), None),
        ("if", in_an_if(), None),
        ("loop", in_a_loop(), None),
        ("read after", whole_wave_value_read_after(), None),
    ];
    let base = run_sh();
    let settings = [
        ("run.sh", base),
        ("paired", super::Options { paired_waves: true, ..base }),
        ("no half-local reads", super::Options { halves_local: false, ..base }),
        ("no shared LDS", super::Options { halves_shared_lds: false, ..base }),
        ("no LDS part", super::Options { halves_whole_wave_no_lds: true, ..base }),
        ("no whole wave", super::Options { halves_whole_wave: false, ..base }),
        ("no walk", super::Options { halves_walk: false, ..base }),
        ("one wave64", super::Options { host_wave32: false, ..base }),
        ("none", super::Options::default()),
    ];
    for (what, words, lowerings) in &programs {
        for threads in [32, 64, 128] {
            for (setting, options) in settings {
                let run = |forget| {
                    let _ = (super::halves_order_sites(), super::walk_partial_kept());
                    super::FORGET.set(forget);
                    super::FORMS.set(0);
                    let made = emitted(words, threads, options);
                    super::FORGET.set(false);
                    let noted = (super::halves_order_sites(), super::walk_partial_kept());
                    (made, noted, super::FORMS.get())
                };
                let (want, want_noted, before) = run(true);
                let (got, noted, after) = run(false);
                let case = format!("{what}, {threads} threads, {setting}");
                assert!(got == want, "{case}: another translation");
                assert_eq!(noted, want_noted, "{case}");
                assert!(after <= before, "{case}: {before} -> {after}");
                if let (Some(n), "run.sh", 64) = (lowerings, setting, threads) {
                    assert_eq!((after, before), *n, "{case}");
                }
            }
        }
    }
}

/// The rule [`slot_problems`] checks, on slots the GPU cannot give.
#[test]
fn slot_problems_finds_overlaps_and_holes() {
    let in_order: Vec<u32> = (0..128).collect();
    let swapped: Vec<u32> = (64..128).chain(0..64).collect();
    assert!(slot_problems(&in_order).is_empty());
    assert!(
        slot_problems(&swapped).is_empty(),
        "the second wave may reach the counter first"
    );
    // #54: each wave's upper half starts again at the wave's base.
    let restarted: Vec<u32> = (0..128).map(|l| l / 64 * 64 + l % 32).collect();
    assert!(!slot_problems(&restarted).is_empty());
    // A lane out of rank order within its wave, though every slot is used.
    let mut shuffled = in_order.clone();
    shuffled.swap(3, 4);
    assert!(!slot_problems(&shuffled).is_empty());
}

#[cfg(windows)]
mod gpu {
    use super::super::HostShader;
    use super::super::host::{Dispatch, Host, Root, Stride, View};
    use super::*;
    use crate::native::HwStage;

    /// Runs `words` (one group of `threads`, each lane storing a dword at
    /// `l * 32`) with the switch on every hardware adapter, 16 times. A
    /// line per lane whose dword is not `want`'s.
    fn differences(what: &str, words: &[u32], threads: u32, want: &[u32]) -> Vec<String> {
        let l = translated(words, threads, true, false, walking(true)).expect("handed over");
        let mut failed = run(what, hosted(l), threads, want);
        // And at one barrier (`Options::halves_fast_first`).
        let l = translated(words, threads, true, false, fast_first()).expect("handed over");
        let one_barrier = format!("{what}, one barrier");
        failed.extend(run(&one_barrier, hosted(l), threads, want));
        failed
    }

    /// Runs `shader` (one group of `threads`) on every hardware adapter, 16
    /// times; as [`differences`].
    fn run(what: &str, shader: HostShader, threads: u32, want: &[u32]) -> Vec<String> {
        check(what, shader, threads, |label, got| {
            got.iter()
                .zip(want)
                .enumerate()
                .filter(|(_, (got, want))| got != want)
                .map(|(l, (got, want))| format!("{label}: lane {l}: {got}, the console {want}"))
                .collect()
        })
    }

    /// The lowering `l` as the compute shader it makes.
    fn hosted(l: lower::Lowered) -> HostShader {
        HostShader {
            stage: HwStage::Cs,
            dxil: l.dxil,
            user_data: l.user_data,
            static_samplers: Vec::new(),
            samplers: l.samplers,
            root_cbvs: l.root_cbvs,
            root_srvs: l.root_srvs,
            root_uavs: l.root_uavs,
            root_srv_bytes: l.root_srv_bytes,
            memory: l.memory,
            memory_writes: l.memory_writes,
            writes_title_memory: l.writes_title_memory,
            view_addresses: l.view_addresses,
            heap: l.heap,
            heap_writes: l.heap_writes,
            heap_domains: l.heap_domains,
            view_marks: l.view_marks,
            host_reads: Default::default(),
            msl: None,
        }
    }

    /// Runs `shader` (one group of `threads`, each lane storing a dword at
    /// `l * 32`) on every hardware adapter, 16 times, and gives each round's
    /// dwords, one per lane, to `wrong`, which lists what is wrong with
    /// them; an adapter stops at its first round with a line.
    fn check(
        what: &str,
        shader: HostShader,
        threads: u32,
        wrong: impl Fn(&str, &[u32]) -> Vec<String>,
    ) -> Vec<String> {
        let views = [
            View::Texture(1, 1, &[[0.0; 4]]),
            View::Buffer {
                data: &[0; 4],
                stride: Stride::Structured(16),
            },
            View::RawUav(threads * 8),
        ];
        let _one = super::super::valu_tests::ONE_AT_A_TIME
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let hosts = Host::each_hardware();
        if hosts.is_empty() {
            eprintln!("no SM 6.6 hardware device; skipped");
        }
        let mut failed = Vec::new();
        for (adapter, host) in &hosts {
            let label = format!("{adapter} ({what})");
            let Ok((root, pso)) = host.compute_pipeline(&shader) else {
                panic!("{label}: no pipeline");
            };
            let ud = vec![0u32; shader.user_data_dwords().max(1) as usize];
            // Many times: a hand-over that is only usually right shows.
            for round in 0..16 {
                let out = host
                    .dispatch(
                        &root,
                        &pso,
                        &Dispatch {
                            roots: vec![(0, Root::Constants(ud.clone()))],
                            views: &views,
                            samplers: &[],
                            groups: [1, 1, 1],
                        },
                    )
                    .unwrap_or_else(|e| panic!("{label}: dispatch failed: {e}"));
                let got: Vec<u32> = out[0].chunks(8).map(|lane| lane[0]).collect();
                let wrong = wrong(&format!("{label}, round {round}"), &got);
                if !wrong.is_empty() {
                    eprintln!("{label}: {} lanes differ in round {round}", wrong.len());
                    failed.extend(wrong);
                    break;
                }
            }
        }
        failed
    }

    /// The count and the first lane are the console's in both halves (34
    /// lanes from 30 on, the first 30: 7,714), lanes outside the `if` keep
    /// their 0, and a second console wave in the group has its own (64
    /// lanes from 64: 16,448); in an `if` and twice round a loop.
    #[test]
    fn the_count_and_the_first_lane_are_the_consoles_in_both_halves_on_every_gpu() {
        let one: Vec<u32> = (0..64).map(|l| if l < 30 { 0 } else { 7714 }).collect();
        let two: Vec<u32> = one.iter().copied().chain([16448; 64]).collect();
        let mut failed = Vec::new();
        for (what, words) in [("if", in_an_if()), ("loop", in_a_loop())] {
            failed.extend(differences(what, &words, 64, &one));
            let what = format!("{what}, two waves");
            failed.extend(differences(&what, &words, 128, &two));
        }
        assert!(failed.is_empty(), "{}", failed.join("\n"));
    }

    /// The LDS counter behind the early-out is the console's 34 in threads
    /// 30 to 37 every time (the halves' adds all after the clear and
    /// before the read), and every other lane keeps 0.
    #[test]
    fn lds_behind_an_early_out_is_the_consoles_on_every_gpu() {
        let l = with_lds(&lds_behind_an_early_out(), false, false, walking(true)).expect("ordered");
        let want: Vec<u32> = (0..64).map(|l| if (30..38).contains(&l) { 34 } else { 0 }).collect();
        let failed = run("LDS behind an early-out", hosted(l), 64, &want);
        assert!(failed.is_empty(), "{}", failed.join("\n"));
    }

    /// The appends give each lane that appends its own slot, as the console
    /// does, with `run.sh`'s switches and half-local reads: the halves must
    /// not both start at the one base (0xjohnnydev/macbox-gdk#54). Every
    /// lane of a group of 64 takes slot `l`; in the `if`, lanes 30 to 63
    /// take 0 to 33 and the others store nothing; in a group of two waves,
    /// each wave a run of 64 in either order.
    #[test]
    fn the_appends_give_each_lane_its_own_slot_on_every_gpu() {
        let mut failed = Vec::new();
        let all: Vec<u32> = (0..64).collect();
        let shader = emitted(&append(), 64, run_sh()).expect("translates");
        failed.extend(run("append", shader, 64, &all));
        let inside: Vec<u32> = (0..64).map(|l: u32| l.saturating_sub(30)).collect();
        let shader = emitted(&append_in_an_if(), 64, run_sh()).expect("translates");
        failed.extend(run("append in an if", shader, 64, &inside));
        let shader = emitted(&append(), 128, run_sh()).expect("translates");
        failed.extend(check("append, two waves", shader, 128, |label, got| {
            slot_problems(got)
                .into_iter()
                .map(|p| format!("{label}: {p}"))
                .collect()
        }));
        assert!(failed.is_empty(), "{}", failed.join("\n"));
    }
}
