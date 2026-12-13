//! Render-pass synchronisation through the bridge, on the GPU (under Wine
//! with the bridge; else SKIPPED). One draw's pixel program stores into a UAV
//! texture that is not a render target; a barrier follows; a later draw reads
//! what other pixels stored (the mirrored pixel) and paints its pixel green
//! when it read this frame's value, red when not. The streams are the ones
//! `list/metal.rs` records for these D3D12 sequences:
//!
//! * a UAV barrier, or a UAV -> PIXEL_SHADER_RESOURCE transition, on a
//!   texture that is not bound as a target leaves the pass open and records
//!   a resource barrier inside it;
//! * a barrier that ends the pass (a global one), then a pass on the same
//!   targets that loads them: the bridge may merge the two passes
//!   (`MACBOX_METAL_MERGE_PASSES`, on by default).
//!
//! Apple GPUs cannot wait inside a render pass for the fragment stage
//! ("Synchronizing stages within a pass", Metal documentation), so these
//! reads are only ordered when the passes are really split.

use std::time::Duration;

use gdk_shader::emit::root::{Param, ParamKind, RootLayout, Visibility, with_root_signature};

use super::{Entry, Memory, bridge};
use crate::metal::format::mtl::RGBA8_UNORM;
use crate::metal::{Program, RenderTargets, Stream, TextureArgs, blend_word, stream};

const VS: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/metal-inpass-vs.dxil"));
const PS_WRITE: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/metal-inpass-write.dxil"));
const PS_READ: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/metal-inpass-read.dxil"));
const PS_READ_SRV: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/metal-inpass-read-srv.dxil"));

const SIZE: u32 = 256;
const FRAMES: u32 = 6;
const R32_UINT: u64 = 53;
/// The scratch texture's UAV entry in the view heap; its SRV entry follows.
const HEAP_INDEX: u32 = 1;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Case {
    /// UAV barrier on the scratch texture, inside the open pass.
    InPassUavBarrier,
    /// UAV -> PIXEL_SHADER_RESOURCE transition inside the open pass; the
    /// reader goes through a shader-resource view.
    InPassTransition,
    /// Pass, global barrier, pass on the same targets that loads them.
    MergedAcrossBarrier,
    /// The same, but the second pass clears its target, so it is never merged.
    SeparatePasses,
    /// Negative control: both draws in one pass with no barrier at all.
    NoBarrier,
}

/// What `run_with` saw: pixels that read another frame's value, and per
/// submission GPU, CPU (the submit call) and wall (submit to completion)
/// milliseconds.
struct Outcome {
    wrong: usize,
    gpu_ms: Vec<f64>,
    cpu_ms: Vec<f64>,
    wall_ms: Vec<f64>,
}

/// Runs `case` for `FRAMES` frames and returns how many pixels read a value
/// other than their frame's, or None when skipped.
fn run(name: &str, case: Case) -> Option<usize> {
    run_with(name, case, SIZE, FRAMES, 1, true).map(|o| o.wrong)
}

/// `frames` submissions of `pairs` write/barrier/read sequences each over a
/// `size` square; `check_each` reads the target back after every frame,
/// else after the last only.
fn run_with(
    name: &str,
    case: Case,
    size: u32,
    frames: u32,
    pairs: u32,
    check_each: bool,
) -> Option<Outcome> {
    let m = bridge(name)?;
    let layout = RootLayout {
        params: vec![Param {
            kind: ParamKind::Constants { dwords: 4 },
            register: 0,
            space: 0,
            visibility: Visibility::Pixel,
        }],
        samplers: Vec::new(),
        flags: RootLayout::flags_for(false),
    };
    let vertex =
        with_root_signature(VS, &layout.for_stage(Visibility::Vertex).serialize()).unwrap();
    let pixel =
        |code| with_root_signature(code, &layout.for_stage(Visibility::Pixel).serialize()).unwrap();
    let (write_ps, read_ps) = (
        pixel(PS_WRITE),
        pixel(if case == Case::InPassTransition {
            PS_READ_SRV
        } else {
            PS_READ
        }),
    );
    let mut targets = RenderTargets {
        samples: 1,
        topology: 3,
        ..Default::default()
    };
    targets.colors[0] = RGBA8_UNORM;
    targets.blend[0] = blend_word(false, [1, 0, 0], [1, 0, 0], 15);
    let pipeline =
        |ps: &[u8]| match m.render_pipeline(Program::Vertex(&vertex), Some(ps), &targets, &[]) {
            Ok(p) => Some(p),
            Err(e) if e.contains("MACBOX_MSC_LIB") => None,
            Err(e) => panic!("pipeline: {e}"),
        };
    let (Some(writer), Some(reader)) = (pipeline(&write_ps), pipeline(&read_ps)) else {
        println!("SKIPPED {name}: no shader converter");
        return None;
    };
    // The UAV texture: shader read and write, private (untracked, as the
    // bridge makes every texture). The target: shared, so the CPU reads it.
    let scratch = m
        .texture(TextureArgs {
            kind: 2,
            format: R32_UINT,
            width: size.into(),
            height: size.into(),
            usage: 1 | 2,
            storage: 2,
            ..Default::default()
        })
        .expect("scratch texture");
    let target = m
        .texture(TextureArgs {
            kind: 2,
            format: RGBA8_UNORM,
            width: size.into(),
            height: size.into(),
            usage: 1 | 4,
            storage: 0,
            ..Default::default()
        })
        .expect("target");
    let (heap, samplers) = (Memory::new(1 << 16), Memory::new(1 << 16));
    let (wh, ws) = (
        m.wrap(heap.at, heap.len).unwrap(),
        m.wrap(samplers.at, samplers.len).unwrap(),
    );
    // SAFETY: the heap holds well over 3 entries of 24 bytes.
    unsafe {
        let views = heap.at.cast::<Entry>();
        views.add(HEAP_INDEX as usize).write(Entry {
            gpu: 0,
            view: scratch.resource_id,
            metadata: 0,
        });
        views.add(HEAP_INDEX as usize + 1).write(Entry {
            gpu: 0,
            view: scratch.resource_id,
            metadata: 0,
        });
    }
    let errors = m.errors();
    let mut wrong = 0;
    let mut pixels = vec![0u8; (size * size * 4) as usize];
    let (mut gpu_ms, mut cpu_ms, mut wall_ms) = (Vec::new(), Vec::new(), Vec::new());
    for frame in 1..=frames {
        let arguments: Vec<u8> = [HEAP_INDEX, frame, size, size]
            .iter()
            .flat_map(|v| v.to_le_bytes())
            .collect();
        let mut s = Stream::default();
        let open = |s: &mut Stream, load: u8| {
            let attachment = stream::Attachment {
                texture: target.handle,
                load,
                ..Default::default()
            };
            s.pass(
                &[(attachment, [0.0, 0.0, 0.0, 1.0])],
                None,
                None,
                (size, size),
                1,
                1,
            );
            s.raster(0, 0, 0, [0.0; 3], 0);
            s.viewports(&[[0.0, 0.0, size as f32, size as f32, 0.0, 1.0]]);
            s.scissors(&[[0, 0, size, size]]);
        };
        let draw = |s: &mut Stream, pipeline: u64| {
            s.render_pipeline(pipeline, 0);
            s.args(
                stream::RenderStage::Fragment,
                (wh.handle, ws.handle),
                &arguments,
            );
            s.draw(3, 0, 3, 1, 0);
        };
        // Load actions in the stream: 0 load, 1 clear.
        open(&mut s, 1);
        for pair in 0..pairs {
            if pair > 0 {
                // The next writer must not overtake the previous reader.
                match case {
                    Case::NoBarrier => {}
                    Case::MergedAcrossBarrier | Case::SeparatePasses => {
                        s.end_pass();
                        s.barrier();
                        open(&mut s, if case == Case::SeparatePasses { 1 } else { 0 });
                    }
                    _ => s.barrier_resources(
                        Stream::BARRIER_NO_INDIRECT_BIT | Stream::BARRIER_SCOPE_TEX_ONLY_BIT,
                        &[scratch.handle],
                    ),
                }
            }
            draw(&mut s, writer.handle);
            match case {
                Case::InPassUavBarrier => {
                    s.barrier_resources(
                        Stream::BARRIER_NO_INDIRECT_BIT | Stream::BARRIER_SCOPE_TEX_ONLY_BIT,
                        &[scratch.handle],
                    );
                }
                Case::InPassTransition => {
                    s.barrier_resources(
                        Stream::BARRIER_NO_INDIRECT_BIT
                            | Stream::BARRIER_SCOPE_TEX_ONLY_BIT
                            | Stream::BARRIER_RENDER_FRAG_ONLY_BIT,
                        &[scratch.handle],
                    );
                }
                Case::NoBarrier => {}
                Case::MergedAcrossBarrier | Case::SeparatePasses => {
                    s.end_pass();
                    s.barrier();
                    open(&mut s, if case == Case::SeparatePasses { 1 } else { 0 });
                }
            }
            draw(&mut s, reader.handle);
        }
        s.end_pass();
        crate::metal::GPU_NS.swap(0, std::sync::atomic::Ordering::Relaxed);
        let t0 = std::time::Instant::now();
        let serial = m
            .submit(&mut s)
            .unwrap_or_else(|bad| panic!("the stream stopped at word {bad}"));
        let t1 = std::time::Instant::now();
        assert!(
            m.wait(serial, Duration::from_secs(5)) >= serial,
            "the GPU did not finish"
        );
        let t2 = std::time::Instant::now();
        // The completed handler adds the command buffer's GPU span just after
        // the serial is signalled.
        let mut ns = crate::metal::GPU_NS.load(std::sync::atomic::Ordering::Relaxed);
        while ns == 0 && t2.elapsed() < Duration::from_millis(500) {
            std::thread::yield_now();
            ns = crate::metal::GPU_NS.load(std::sync::atomic::Ordering::Relaxed);
        }
        gpu_ms.push(ns as f64 / 1e6);
        cpu_ms.push((t1 - t0).as_secs_f64() * 1e3);
        wall_ms.push((t2 - t0).as_secs_f64() * 1e3);
        if check_each || frame == frames {
            m.texture_region(
                target.handle,
                false,
                (size, size),
                pixels.as_mut_ptr(),
                (size * 4) as usize,
            );
            let bad = pixels
                .as_chunks::<4>()
                .0
                .iter()
                .filter(|p| **p != [0, 255, 0, 255])
                .count();
            if check_each {
                println!(
                    "{name}: {case:?} frame {frame}: {bad} of {} pixels read another frame's value",
                    size * size
                );
            }
            wrong += bad;
        }
    }
    assert_eq!(m.errors(), errors, "a command buffer ended in an error");
    for h in [
        wh.handle,
        ws.handle,
        scratch.handle,
        target.handle,
        writer.handle,
        reader.handle,
    ] {
        m.release(h);
    }
    Some(Outcome {
        wrong,
        gpu_ms,
        cpu_ms,
        wall_ms,
    })
}

fn check(name: &str, case: Case) {
    if let Some(wrong) = run(name, case) {
        assert_eq!(
            wrong, 0,
            "{case:?}: {wrong} pixels read a value the previous draw had not stored yet"
        );
    }
}

#[test]
fn a_uav_barrier_inside_a_pass_orders_a_later_draws_reads() {
    check(
        "a_uav_barrier_inside_a_pass_orders_a_later_draws_reads",
        Case::InPassUavBarrier,
    );
}

#[test]
fn a_uav_to_pixel_resource_transition_inside_a_pass_orders_a_later_draws_reads() {
    check(
        "a_uav_to_pixel_resource_transition_inside_a_pass_orders_a_later_draws_reads",
        Case::InPassTransition,
    );
}

#[test]
fn passes_merged_across_a_barrier_keep_its_order() {
    check(
        "passes_merged_across_a_barrier_keep_its_order",
        Case::MergedAcrossBarrier,
    );
}

#[test]
fn separate_passes_across_a_barrier_keep_its_order() {
    check(
        "separate_passes_across_a_barrier_keep_its_order",
        Case::SeparatePasses,
    );
}

/// Negative control: with no barrier at all the race must be visible, or the
/// tests above cannot tell an ordered read from a lucky one. Prints only.
#[test]
fn without_a_barrier_reads_race_with_the_writes() {
    let name = "without_a_barrier_reads_race_with_the_writes";
    if let Some(wrong) = run(name, Case::NoBarrier) {
        println!("{name}: {wrong} pixels raced");
    }
}

/// Cost of these orderings (`MACBOX_SYNC_BENCH=1`; else does nothing): per
/// submission, 16 write/barrier/read sequences over a 1024 square; medians
/// of GPU, CPU (submit call) and wall milliseconds after a warm-up, in three
/// rotated rounds. Run once per bridge setting (each process reads its
/// environment once).
#[test]
fn render_pass_sync_cost() {
    if std::env::var("MACBOX_SYNC_BENCH").as_deref() != Ok("1") {
        return;
    }
    const PAIRS: u32 = 16;
    let median = |v: &mut Vec<f64>| {
        v.sort_by(|a, b| a.partial_cmp(b).unwrap());
        v[v.len() / 2]
    };
    let cases = [
        Case::NoBarrier,
        Case::InPassUavBarrier,
        Case::InPassTransition,
        Case::MergedAcrossBarrier,
        Case::SeparatePasses,
    ];
    let name = "render_pass_sync_cost";
    for round in 0..3 {
        for i in 0..cases.len() {
            let case = cases[(i + round) % cases.len()];
            if run_with(name, case, 1024, 10, PAIRS, false).is_none() {
                return;
            }
            let Some(mut o) = run_with(name, case, 1024, 40, PAIRS, false) else {
                return;
            };
            println!(
                "cost round={round} case={case:?} pairs={PAIRS} gpu_ms={:.3} cpu_ms={:.3} wall_ms={:.3} wrong_last_frame={}",
                median(&mut o.gpu_ms),
                median(&mut o.cpu_ms),
                median(&mut o.wall_ms),
                o.wrong
            );
        }
    }
}
