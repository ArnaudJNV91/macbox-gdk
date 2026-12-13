//! Overrides of shared Windows APIs whose console meaning differs.
//!
//! Only the differences live here; everything else passes through to the
//! host (see `HostPolicy`).
#![allow(non_snake_case)]
// Title code calls these through its import table, passing pointers the real
// API would trust.
#![allow(clippy::not_unsafe_ptr_arg_deref)]

use std::ffi::{CStr, c_void};

use crate::{HleModule, HostPolicy, hle_export, registry, runtime};

/// `GetModuleHandleW(NULL)` must return the title's image, not our exe;
/// title images and our console modules are found by name.
pub extern "system" fn GetModuleHandleW(name: *const u16) -> *mut c_void {
    if name.is_null() {
        return runtime::main_image().unwrap_or(0) as *mut c_void;
    }
    find_module(&wide(name), false).unwrap_or_else(|| host::get_module_handle_w(name))
}

/// See [`GetModuleHandleW`].
pub extern "system" fn GetModuleHandleA(name: *const u8) -> *mut c_void {
    if name.is_null() {
        return runtime::main_image().unwrap_or(0) as *mut c_void;
    }
    find_module(&narrow(name), false).unwrap_or_else(|| host::get_module_handle_a(name))
}

/// A NUL-terminated string from the title.
fn narrow(text: *const u8) -> String {
    // SAFETY: the title passes a NUL-terminated string.
    unsafe { CStr::from_ptr(text.cast()) }
        .to_string_lossy()
        .into_owned()
}

/// See [`narrow`].
fn wide(text: *const u16) -> String {
    // SAFETY: the title passes a NUL-terminated string.
    unsafe {
        let len = (0..).take_while(|&i| *text.add(i) != 0).count();
        String::from_utf16_lossy(std::slice::from_raw_parts(text, len))
    }
}

/// A title image's path is its original file, not our cache copy;
/// `NULL` means the title's exe.
pub extern "system" fn GetModuleFileNameW(module: *mut c_void, out: *mut u16, size: u32) -> u32 {
    let Some(path) = title_path(module) else {
        return host::get_module_file_name_w(module, out, size);
    };
    let wide: Vec<u16> = path.encode_utf16().collect();
    copy_truncated(&wide, title_buffer(out, size))
}

/// See [`GetModuleFileNameW`].
pub extern "system" fn GetModuleFileNameA(module: *mut c_void, out: *mut u8, size: u32) -> u32 {
    let Some(path) = title_path(module) else {
        return host::get_module_file_name_a(module, out, size);
    };
    copy_truncated(path.as_bytes(), title_buffer(out, size))
}

/// The title's buffer of `size` elements; none for a null pointer (a slice
/// may not start at null, even an empty one, so `(NULL, 0)` would be
/// undefined behaviour).
fn title_buffer<'a, T>(out: *mut T, size: u32) -> &'a mut [T] {
    if out.is_null() {
        return &mut [];
    }
    // SAFETY: the title passes a buffer of `size` elements.
    unsafe { std::slice::from_raw_parts_mut(out, size as usize) }
}

fn title_path(module: *mut c_void) -> Option<String> {
    let base = if module.is_null() {
        runtime::main_image()?
    } else {
        module as usize
    };
    Some(runtime::image_path(base)?.to_string_lossy().into_owned())
}

/// `GetModuleFileName`'s contract: copy with a NUL; if it does not fit,
/// truncate to the buffer, report `ERROR_INSUFFICIENT_BUFFER` and return
/// the buffer size. A name that fits clears the last error, as the host
/// does: titles tell a truncated name from a whole one by it.
fn copy_truncated<T: Copy + Default>(text: &[T], out: &mut [T]) -> u32 {
    let Some(room) = out.len().checked_sub(1) else {
        host::set_last_error(ERROR_INSUFFICIENT_BUFFER);
        return 0;
    };
    let n = text.len().min(room);
    out[..n].copy_from_slice(&text[..n]);
    out[n] = T::default();
    if n < text.len() {
        host::set_last_error(ERROR_INSUFFICIENT_BUFFER);
        return out.len() as u32;
    }
    host::set_last_error(ERROR_SUCCESS);
    n as u32
}

const ERROR_SUCCESS: u32 = 0;

const ERROR_INSUFFICIENT_BUFFER: u32 = 122;

/// Console-only DLLs we implement load as a pseudo handle (titles load
/// `xgameruntime.dll` this way), the title's DLLs as the images we map
/// (on first use if nothing imports them); anything else loads on the host.
pub extern "system" fn LoadLibraryExA(
    name: *const u8,
    file: *mut c_void,
    flags: u32,
) -> *mut c_void {
    if !name.is_null()
        && let Some(handle) = find_module(&narrow(name), runs_code(flags))
    {
        return handle;
    }
    host::load_library_ex_a(name, file, flags)
}

/// See [`LoadLibraryExA`].
pub extern "system" fn LoadLibraryExW(
    name: *const u16,
    file: *mut c_void,
    flags: u32,
) -> *mut c_void {
    if !name.is_null()
        && let Some(handle) = find_module(&wide(name), runs_code(flags))
    {
        return handle;
    }
    host::load_library_ex_w(name, file, flags)
}

/// False for loads as data or resources (`DONT_RESOLVE_DLL_REFERENCES`,
/// `LOAD_LIBRARY_AS_DATAFILE(_EXCLUSIVE)`, `AS_IMAGE_RESOURCE`): those run
/// no code, so a title DLL we have not mapped can go to the host.
fn runs_code(flags: u32) -> bool {
    flags & (0x1 | 0x2 | 0x20 | 0x40) == 0
}

pub extern "system" fn LoadLibraryA(name: *const u8) -> *mut c_void {
    LoadLibraryExA(name, std::ptr::null_mut(), 0)
}

pub extern "system" fn LoadLibraryW(name: *const u16) -> *mut c_void {
    LoadLibraryExW(name, std::ptr::null_mut(), 0)
}

/// Looks up our implementations behind a pseudo handle; real modules go to
/// the host.
pub extern "system" fn GetProcAddress(module: *mut c_void, name: *const u8) -> *mut c_void {
    // `NULL` is the process's exe, which for the title is its own image.
    let module = if module.is_null() {
        runtime::main_image().unwrap_or(0) as *mut c_void
    } else {
        module
    };
    let Some(m) = registry().iter().find(|m| handle(m) == module) else {
        return host_override(module, name).unwrap_or_else(|| host::get_proc_address(module, name));
    };
    // Values below 0x10000 are ordinals; we export by name only.
    if (name as usize) < 0x1_0000 {
        tracing::warn!(
            module = m.name,
            ordinal = name as usize,
            "GetProcAddress by ordinal"
        );
        return std::ptr::null_mut();
    }
    // SAFETY: not an ordinal, so the title passes a NUL-terminated name.
    let name = unsafe { CStr::from_ptr(name.cast()) }.to_string_lossy();
    match m.exports.iter().find(|e| e.name == name) {
        Some(e) => e.address as *mut c_void,
        None => {
            tracing::warn!(module = m.name, %name, "GetProcAddress: not implemented");
            std::ptr::null_mut()
        }
    }
}

/// What a host module's `name` (or ordinal) is bound to at import binding
/// when we override it: a title that looks a function up by name must not
/// get past our overrides (the network guard, path rewriting).
fn host_override(module: *mut c_void, name: *const u8) -> Option<*mut c_void> {
    if module.is_null() || runtime::image_path(module as usize).is_some() {
        return None;
    }
    let symbol = if (name as usize) < 0x1_0000 {
        format!("#{}", name as usize)
    } else {
        narrow(name)
    };
    let mut path = [0u16; 260];
    let len = host::get_module_file_name_w(module, path.as_mut_ptr(), path.len() as u32) as usize;
    let path = String::from_utf16_lossy(&path[..len.min(path.len())]);
    let file = path.rsplit('\\').next()?;
    crate::registry::lookup(file, &symbol).map(|address| address as *mut c_void)
}

/// Our pseudo modules and the title's images stay loaded: `LoadLibrary`
/// took no reference on them, so the host's count must not drop.
pub extern "system" fn FreeLibrary(module: *mut c_void) -> i32 {
    if registry().iter().any(|m| handle(m) == module)
        || runtime::image_path(module as usize).is_some()
    {
        return 1;
    }
    host::free_library(module)
}

/// Title images hear of thread starts and ends from us, not from the
/// Windows loader (`gdk_loader::disable_thread_calls`).
pub extern "system" fn DisableThreadLibraryCalls(module: *mut c_void) -> i32 {
    host::disable_thread_library_calls(module)
}

/// Title debug output goes to our log (no debugger needs to be attached).
pub extern "system" fn OutputDebugStringA(text: *const u8) {
    if !text.is_null() {
        let text = narrow(text);
        host::note_title_output(text.trim());
        tracing::info!(target: "title", "{}", text.trim_end());
    }
}

/// See [`OutputDebugStringA`].
pub extern "system" fn OutputDebugStringW(text: *const u16) {
    if !text.is_null() {
        let text = wide(text);
        host::note_title_output(text.trim());
        tracing::info!(target: "title", "{}", text.trim_end());
    }
}

/// The CRT's `exit`, through which the title's entry point returns: logs
/// the code and the caller, then exits on the host.
pub extern "C" fn exit(code: i32) -> ! {
    tracing::warn!(code, from = %host::callers(), "title exits");
    recorder_ending();
    host::exit(code)
}

/// The title ends the process: a frame capture under way (`MACBOX_RECORD`,
/// docs/replay.md) gets to write down what it is in the middle of, and Metal
/// tears down shared events and residency before termination.
fn recorder_ending() {
    #[cfg(windows)]
    gdk_gpu::replay::record::ending();
    gdk_gpu::shutdown();
}

/// The CRT's `abort` (also reached from `terminate`): logged like [`exit`].
pub extern "C" fn abort() -> ! {
    tracing::error!(from = %host::callers(), "title aborts");
    recorder_ending();
    host::abort()
}

/// The CRT's `terminate` and the STL's invalid-argument exit: logged, then
/// the host's `abort`.
pub extern "C" fn terminate() -> ! {
    tracing::error!(from = %host::callers(), "title calls terminate");
    recorder_ending();
    host::abort()
}

/// See [`terminate`].
pub extern "C" fn _invalid_parameter_noinfo_noreturn() -> ! {
    tracing::error!(from = %host::callers(), "title passed an invalid parameter");
    recorder_ending();
    host::abort()
}

/// The title's unhandled-exception filter. Ours stands in front of it and
/// reports the crash first; the title still gets its own back.
static TITLE_FILTER: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

pub extern "system" fn SetUnhandledExceptionFilter(filter: usize) -> usize {
    host::set_unhandled_exception_filter(report_unhandled);
    TITLE_FILTER.swap(filter, std::sync::atomic::Ordering::AcqRel)
}

extern "system" fn report_unhandled(info: *const c_void) -> i32 {
    host::report_unhandled(info);
    match TITLE_FILTER.load(std::sync::atomic::Ordering::Acquire) {
        0 => 0, // EXCEPTION_CONTINUE_SEARCH
        filter => {
            type Filter = extern "system" fn(*const c_void) -> i32;
            // SAFETY: the title registered this filter.
            let filter: Filter = unsafe { std::mem::transmute(filter) };
            filter(info)
        }
    }
}

/// See [`exit`]; only the current process is logged.
pub extern "system" fn TerminateProcess(process: *mut c_void, code: u32) -> i32 {
    if process as isize == -1 {
        tracing::warn!(code, from = %host::callers(), "title terminates the process");
        recorder_ending();
    }
    host::terminate_process(process, code)
}

/// The pseudo handle of one of our modules: its address, never a real image.
fn handle(m: &HleModule) -> *mut c_void {
    m as *const HleModule as *mut c_void
}

/// The title's images and our console modules by name; `None` leaves the
/// name to the host, which only DLLs `HostPolicy` passes through get (as at
/// import binding); others fail. With `load`, a title DLL not mapped yet is
/// mapped now.
fn find_module(path: &str, load: bool) -> Option<*mut c_void> {
    let file = path.rsplit(['\\', '/']).next().unwrap_or(path);
    // As the Windows loader does, a name without extension means a DLL.
    let file = if file.contains('.') {
        file.to_owned()
    } else {
        format!("{file}.dll")
    };
    // Loads go through the title DLL loader first: it waits for a DLL that
    // another thread is still initialising, as the Windows loader lock does.
    if load {
        match runtime::load_title_dll(&file) {
            Ok(Some(base)) => return Some(base as *mut c_void),
            Ok(None) => {}
            // Not the host: it would load the unpatched DLL from the title's folder.
            Err(error) => {
                tracing::error!(dll = file, %error, "mapping a title DLL failed");
                host::set_last_error(ERROR_MOD_NOT_FOUND);
                return Some(std::ptr::null_mut());
            }
        }
    }
    if let Some(base) = runtime::image_named(&file) {
        return Some(base as *mut c_void);
    }
    // DLLs the host has too are real host modules, whatever `--strict` says.
    let host_dll = HostPolicy::default().allows(&file);
    if !host_dll && let Some(m) = registry().iter().find(|m| m.serves(&file)) {
        if load {
            tracing::info!(dll = file, "loaded as a pseudo module");
        }
        return Some(handle(m));
    }
    if host_dll {
        return None;
    }
    // Any other host DLL (wininet, urlmon, ...) is beyond what we guard, and
    // the console does not have it.
    refuse(&file);
    host::set_last_error(ERROR_MOD_NOT_FOUND);
    Some(std::ptr::null_mut())
}

/// Logs a DLL name the title is refused, once.
fn refuse(file: &str) {
    static REFUSED: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());
    let file = file.to_ascii_lowercase();
    let mut refused = REFUSED.lock().unwrap_or_else(|e| e.into_inner());
    if refused.contains(&file) {
        return;
    }
    refused.push(file.clone());
    drop(refused);
    tracing::warn!(dll = file, from = %host::callers(), "a host DLL outside the host policy: refused");
}

const ERROR_MOD_NOT_FOUND: u32 = 126;

/// Suspends only the title's own threads. Under Wine on Rosetta, a thread
/// of ours suspended while Wine held its virtual memory lock left the lock
/// held for good, and every thread that allocated or faulted waited on it
/// (: a shader pipeline worker suspended inside a server call made from
/// `NtQueryVolumeInformationFile`). Threads that start outside the title's
/// images (MacBox's, Wine's, D3DMetal's) are reported as suspended
/// without being stopped; the title cannot tell, as it never made them.
pub extern "system" fn SuspendThread(thread: *mut c_void) -> u32 {
    host::suspend_thread(thread)
}

/// Wine maps IDLE to background QoS on macOS. Keep startup workers schedulable
/// until the title is presenting regularly, then honor their requested priority.
pub extern "system" fn SetThreadPriority(thread: *mut c_void, priority: i32) -> i32 {
    static MODE: std::sync::OnceLock<IdleClamp> = std::sync::OnceLock::new();
    MODE.get_or_init(|| {
        IdleClamp::parse(
            std::env::var("MACBOX_CLAMP_IDLE_PRIO").ok().as_deref(),
            host::under_wine,
        )
    })
    .set(thread, priority)
}

const THREAD_PRIORITY_IDLE: i32 = -15;
const THREAD_PRIORITY_LOWEST: i32 = -2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum IdleClamp {
    Never,
    Startup,
    Always,
}

impl IdleClamp {
    fn parse(value: Option<&str>, under_wine: impl FnOnce() -> bool) -> Self {
        match value
            .unwrap_or_default()
            .trim()
            .to_ascii_lowercase()
            .as_str()
        {
            "0" | "off" | "false" | "no" => Self::Never,
            "startup" => Self::Startup,
            "" if !under_wine() => Self::Never,
            "" => Self::Startup,
            // Keep the historical opt-in for nonempty values.
            _ => Self::Always,
        }
    }

    fn set(self, thread: *mut c_void, priority: i32) -> i32 {
        #[cfg(windows)]
        if self == Self::Startup {
            static STARTUP: startup_priority::Startup =
                startup_priority::Startup::new(gdk_gpu::queue::last_presented);
            return STARTUP.set(thread, priority);
        }
        let priority = if self == Self::Always && priority == THREAD_PRIORITY_IDLE {
            THREAD_PRIORITY_LOWEST
        } else {
            priority
        };
        host::set_thread_priority(thread, priority)
    }
}

#[cfg(windows)]
mod startup_priority {
    use super::{THREAD_PRIORITY_IDLE, THREAD_PRIORITY_LOWEST, host};
    use std::ffi::c_void;
    use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Mutex, OnceLock};
    use std::time::Duration;
    use windows_sys::Win32::Foundation::{
        CompareObjectHandles, DUPLICATE_SAME_ACCESS, DuplicateHandle, GetLastError, SetLastError,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;

    /// Minimum draws in a frame to treat it as rendered 3D gameplay rather than
    /// a splash or loading screen.
    pub(super) const WORLD_DRAWS: u64 = 100;
    /// Distinct advancing world frames observed before releasing startup-boosted
    /// workers (at 100 ms polling, 30 world samples is roughly 3 s of live
    /// gameplay rendering).
    pub(super) const STEADY_WORLD_SAMPLES: u32 = 30;
    /// Fallback presented-frame cap for lightweight titles that never exceed
    /// `WORLD_DRAWS` draws per frame (well past splash/loading, well before
    /// late-session contention).
    pub(super) const FALLBACK_FRAMES: u64 = 3_600;

    #[derive(Default)]
    pub(super) struct ReleaseGate {
        last_frame: u64,
        world_samples: u32,
    }

    impl ReleaseGate {
        pub(super) const fn new() -> Self {
            Self {
                last_frame: 0,
                world_samples: 0,
            }
        }

        /// Observes `(frame, draws)` from `last_presented()` and returns true
        /// once steady world rendering (or the fallback frame cap) is reached.
        pub(super) fn observe(&mut self, frame: u64, draws: u64) -> bool {
            if frame >= FALLBACK_FRAMES {
                return true;
            }
            if frame > self.last_frame {
                self.last_frame = frame;
                if draws >= WORLD_DRAWS {
                    self.world_samples += 1;
                } else {
                    self.world_samples = 0;
                }
            }
            self.world_samples >= STEADY_WORLD_SAMPLES
        }
    }

    struct State {
        gate: ReleaseGate,
        clamped: Vec<OwnedHandle>,
    }

    pub(super) struct Startup {
        presented: fn() -> (u64, u64),
        poll_interval: Duration,
        watching: OnceLock<bool>,
        released: AtomicBool,
        state: Mutex<State>,
    }

    impl Startup {
        pub(super) const fn new(presented: fn() -> (u64, u64)) -> Self {
            Self::with_poll(presented, Duration::from_millis(100))
        }

        pub(super) const fn with_poll(
            presented: fn() -> (u64, u64),
            poll_interval: Duration,
        ) -> Self {
            Self {
                presented,
                poll_interval,
                watching: OnceLock::new(),
                released: AtomicBool::new(false),
                state: Mutex::new(State {
                    gate: ReleaseGate::new(),
                    clamped: Vec::new(),
                }),
            }
        }

        fn release(&self, state: &mut State) {
            for thread in state.clamped.drain(..) {
                // A terminated thread needs no restoration. Dropping the owned
                // handle releases our reference in either case.
                host::set_thread_priority(thread.as_raw_handle(), THREAD_PRIORITY_IDLE);
            }
            self.released.store(true, Ordering::Release);
        }

        fn check_release(&self, state: &mut State) -> bool {
            if self.released.load(Ordering::Relaxed) {
                return true;
            }
            let (frame, draws) = (self.presented)();
            if state.gate.observe(frame, draws) {
                self.release(state);
                return true;
            }
            false
        }

        fn start_watcher(&'static self) -> bool {
            *self.watching.get_or_init(|| {
                // PresentX publishes (frame, draws). Poll until the world is
                // actively rendering so splash/loading screens stay boosted,
                // then restore workers and exit even if no priority call recurs.
                std::thread::Builder::new()
                    .name("startup priorities".into())
                    .spawn(move || {
                        while !self.released.load(Ordering::Acquire) {
                            let done = {
                                let mut state =
                                    self.state.lock().unwrap_or_else(|e| e.into_inner());
                                self.check_release(&mut state)
                            };
                            if done {
                                break;
                            }
                            std::thread::sleep(self.poll_interval);
                        }
                    })
                    .is_ok()
            })
        }

        pub(super) fn set(&'static self, thread: *mut c_void, priority: i32) -> i32 {
            if self.released.load(Ordering::Acquire) {
                return host::set_thread_priority(thread, priority);
            }
            // Only boost a thread if we can undo it. Start the watcher outside
            // the lock, and only when there is an IDLE request before release.
            let boost = priority == THREAD_PRIORITY_IDLE
                && (self.presented)().0 < FALLBACK_FRAMES
                && self.start_watcher();
            let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if self.check_release(&mut state) {
                drop(state);
                return host::set_thread_priority(thread, priority);
            }

            // Compare kernel objects, including aliases with only set access.
            // A raw handle value or thread ID could be reused after it is closed.
            let previous = state.clamped.iter().position(|h| {
                // SAFETY: h is owned; the OS validates the caller's handle.
                unsafe { CompareObjectHandles(h.as_raw_handle(), thread) != 0 }
            });
            let duplicate = if boost && previous.is_none() {
                let Some(owned) = duplicate_thread(thread) else {
                    return host::set_thread_priority(thread, priority);
                };
                Some(owned)
            } else {
                None
            };
            let requested = if boost {
                THREAD_PRIORITY_LOWEST
            } else {
                priority
            };
            // Set through the retained handle when taking ownership, so the boost
            // and its later restoration always address the same kernel object.
            let target = duplicate
                .as_ref()
                .map_or(thread, AsRawHandle::as_raw_handle);
            let result = host::set_thread_priority(target, requested);
            if result == 0 {
                // CloseHandle during cleanup may change the caller's last error.
                // SAFETY: these access only this thread's error slot.
                unsafe {
                    let error = GetLastError();
                    drop(duplicate);
                    SetLastError(error);
                }
            } else if let Some(owned) = duplicate {
                state.clamped.push(owned);
            } else if !boost && let Some(index) = previous {
                state.clamped.swap_remove(index);
            }
            result
        }
    }

    fn duplicate_thread(thread: *mut c_void) -> Option<OwnedHandle> {
        let mut copy = std::ptr::null_mut();
        // SAFETY: the OS validates the source. Duplicating in the calling thread
        // also turns GetCurrentThread's pseudo-handle into a real handle.
        unsafe {
            let process = GetCurrentProcess();
            if DuplicateHandle(
                process,
                thread,
                process,
                &mut copy,
                0,
                0,
                DUPLICATE_SAME_ACCESS,
            ) == 0
            {
                return None;
            }
            Some(OwnedHandle::from_raw_handle(copy))
        }
    }
}

/// The title's own `argc`/`argv`, set by `set_title_argv`: the host CRT's
/// are those of MacBox's command line (`gdk-run run <exe> ... -- <args>`).
static TITLE_ARGV: std::sync::OnceLock<(i32, usize)> = std::sync::OnceLock::new();
static TITLE_ARGC_CELL: std::sync::atomic::AtomicI32 = std::sync::atomic::AtomicI32::new(0);
static TITLE_ARGV_CELL: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

/// Gives the title `argv` = `[exe, args...]` in place of MacBox's command
/// line (opt-in, `MACBOX_TITLE_ARGV=1`). A title that tests `argv[1]`
/// itself otherwise sees `run`.
pub fn set_title_argv(exe: &str, args: &[String]) {
    let strings: Vec<*mut i8> = std::iter::once(exe)
        .chain(args.iter().map(String::as_str))
        .map(|s| {
            let c = std::ffi::CString::new(s.replace('\0', "")).unwrap_or_default();
            c.into_raw()
        })
        .chain(std::iter::once(std::ptr::null_mut()))
        .collect();
    let argc = (strings.len() - 1) as i32;
    let argv = Box::leak(strings.into_boxed_slice()).as_mut_ptr() as usize;
    if TITLE_ARGV.set((argc, argv)).is_ok() {
        TITLE_ARGC_CELL.store(argc, std::sync::atomic::Ordering::Relaxed);
        TITLE_ARGV_CELL.store(argv, std::sync::atomic::Ordering::Relaxed);
    }
    tracing::info!(argc, args = ?args, "the title's argv: its exe and the arguments after --");
}

/// The CRT's `__p___argc`: the title's own count when set, else the host's.
pub extern "C" fn __p___argc() -> *mut i32 {
    match TITLE_ARGV.get() {
        Some(_) => TITLE_ARGC_CELL.as_ptr(),
        None => {
            #[cfg(windows)]
            {
                crate::modules::files::host!("ucrtbase.dll", "__p___argc": extern "C" fn() -> *mut i32)()
            }
            #[cfg(not(windows))]
            {
                TITLE_ARGC_CELL.as_ptr()
            }
        }
    }
}

/// The CRT's `__p___argv`: the title's own vector when set, else the host's.
pub extern "C" fn __p___argv() -> *mut *mut *mut i8 {
    match TITLE_ARGV.get() {
        Some(_) => TITLE_ARGV_CELL.as_ptr() as *mut *mut *mut i8,
        None => {
            #[cfg(windows)]
            {
                crate::modules::files::host!("ucrtbase.dll", "__p___argv": extern "C" fn() -> *mut *mut *mut i8)()
            }
            #[cfg(not(windows))]
            {
                TITLE_ARGV_CELL.as_ptr() as *mut *mut *mut i8
            }
        }
    }
}

pub(crate) fn module() -> HleModule {
    HleModule {
        name: "kernel",
        dlls: &[
            "kernel32.dll",
            "kernelbase.dll",
            "api-ms-win-core-libraryloader-*",
            "api-ms-win-core-processthreads-*",
            "api-ms-win-core-debug-*",
            "api-ms-win-core-errorhandling-*",
            "api-ms-win-crt-runtime-*",
        ],
        exports: vec![
            hle_export!(GetModuleHandleW),
            hle_export!(GetModuleHandleA),
            hle_export!(GetModuleFileNameW),
            hle_export!(GetModuleFileNameA),
            hle_export!(LoadLibraryExA),
            hle_export!(LoadLibraryExW),
            hle_export!(LoadLibraryA),
            hle_export!(LoadLibraryW),
            hle_export!(GetProcAddress),
            hle_export!(FreeLibrary),
            hle_export!(DisableThreadLibraryCalls),
            hle_export!(OutputDebugStringA),
            hle_export!(OutputDebugStringW),
            hle_export!(exit),
            hle_export!(abort),
            hle_export!(terminate),
            hle_export!(_invalid_parameter_noinfo_noreturn),
            hle_export!(TerminateProcess),
            hle_export!(SetUnhandledExceptionFilter),
            hle_export!(SuspendThread),
            hle_export!(SetThreadPriority),
            hle_export!(__p___argc),
            hle_export!(__p___argv),
        ],
    }
}

/// The return addresses above the caller, as `module+rva`, for logs.
#[cfg(feature = "diagnostics")]
pub(crate) fn callers() -> String {
    host::callers()
}

#[cfg(windows)]
mod host {
    use std::ffi::c_void;

    use windows_sys::Win32::Foundation::{FreeLibrary, SetLastError};
    use windows_sys::Win32::System::Diagnostics::Debug::RtlCaptureStackBackTrace;
    use windows_sys::Win32::System::LibraryLoader::{
        DisableThreadLibraryCalls, GetModuleFileNameA, GetModuleFileNameW, GetModuleHandleA,
        GetModuleHandleW, GetProcAddress, LoadLibraryExA, LoadLibraryExW,
    };
    use windows_sys::Win32::System::Threading::TerminateProcess;

    use crate::modules::files::host;

    unsafe extern "C" {
        #[link_name = "exit"]
        fn crt_exit(code: i32) -> !;
        #[link_name = "abort"]
        fn crt_abort() -> !;
    }

    // SAFETY (every function): forwarding the title's own arguments to the
    // host API of the same name.

    pub(super) fn get_module_handle_w(name: *const u16) -> *mut c_void {
        // SAFETY: see above.
        unsafe { GetModuleHandleW(name) }
    }

    pub(super) fn get_module_handle_a(name: *const u8) -> *mut c_void {
        // SAFETY: see above.
        unsafe { GetModuleHandleA(name) }
    }

    pub(super) fn get_module_file_name_w(module: *mut c_void, out: *mut u16, size: u32) -> u32 {
        // SAFETY: see above.
        unsafe { GetModuleFileNameW(module, out, size) }
    }

    pub(super) fn get_module_file_name_a(module: *mut c_void, out: *mut u8, size: u32) -> u32 {
        // SAFETY: see above.
        unsafe { GetModuleFileNameA(module, out, size) }
    }

    pub(super) fn set_last_error(code: u32) {
        // SAFETY: see above.
        unsafe { SetLastError(code) }
    }

    pub(super) fn load_library_ex_a(name: *const u8, file: *mut c_void, flags: u32) -> *mut c_void {
        // SAFETY: see above.
        unsafe { LoadLibraryExA(name, file, flags) }
    }

    pub(super) fn load_library_ex_w(
        name: *const u16,
        file: *mut c_void,
        flags: u32,
    ) -> *mut c_void {
        // SAFETY: see above.
        unsafe { LoadLibraryExW(name, file, flags) }
    }

    pub(super) fn get_proc_address(module: *mut c_void, name: *const u8) -> *mut c_void {
        // SAFETY: see above.
        unsafe { GetProcAddress(module, name) }.map_or(std::ptr::null_mut(), |f| f as *mut c_void)
    }

    pub(super) fn free_library(module: *mut c_void) -> i32 {
        // SAFETY: see above.
        unsafe { FreeLibrary(module) }
    }

    pub(super) fn disable_thread_library_calls(module: *mut c_void) -> i32 {
        match gdk_loader::disable_thread_calls(module as usize) {
            Some(done) => i32::from(done),
            // SAFETY: see above.
            None => unsafe { DisableThreadLibraryCalls(module) },
        }
    }

    pub(super) fn exit(code: i32) -> ! {
        // SAFETY: see above.
        unsafe { crt_exit(code) }
    }

    pub(super) fn abort() -> ! {
        // SAFETY: see above.
        unsafe { crt_abort() }
    }

    pub(super) fn terminate_process(process: *mut c_void, code: u32) -> i32 {
        // SAFETY: see above.
        unsafe { TerminateProcess(process, code) }
    }

    pub(super) fn set_unhandled_exception_filter(filter: extern "system" fn(*const c_void) -> i32) {
        // SAFETY: our filter takes the exception pointers as an opaque pointer.
        unsafe {
            windows_sys::Win32::System::Diagnostics::Debug::SetUnhandledExceptionFilter(
                std::mem::transmute::<
                    extern "system" fn(*const c_void) -> i32,
                    windows_sys::Win32::System::Diagnostics::Debug::LPTOP_LEVEL_EXCEPTION_FILTER,
                >(filter),
            )
        };
    }

    pub(super) fn report_unhandled(info: *const c_void) {
        // SAFETY: the system's exception pointers, passed to the filter.
        unsafe { gdk_loader::report_unhandled(info.cast()) };
    }

    pub(super) fn note_title_output(line: &str) {
        gdk_loader::note_title_output(line);
    }

    /// Our caller's callers, as `module+rva`.
    pub(super) fn callers() -> String {
        let mut frames = [std::ptr::null_mut(); 12];
        // SAFETY: fills at most `frames.len` return addresses.
        let n = unsafe {
            RtlCaptureStackBackTrace(
                2,
                frames.len() as u32,
                frames.as_mut_ptr(),
                std::ptr::null_mut(),
            )
        };
        let names: Vec<_> = frames[..usize::from(n)]
            .iter()
            .map(|&f| gdk_loader::locate(f as usize))
            .collect();
        names.join(" < ")
    }

    /// The thread's start routine (`ThreadQuerySetWin32StartAddress`), 0
    /// if unknown.
    fn start_address(thread: *mut c_void) -> usize {
        let mut start = 0usize;
        host!("ntdll.dll", "NtQueryInformationThread": extern "system" fn(*mut c_void, u32, *mut c_void, u32, *mut u32) -> i32)(
            thread, 9, (&raw mut start).cast(), size_of::<usize>() as u32, std::ptr::null_mut(),
        );
        start
    }

    pub(super) fn suspend_thread(thread: *mut c_void) -> u32 {
        let start = start_address(thread);
        if !gdk_loader::in_title_image(start) {
            static SPARED: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let n = SPARED.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
            if n.is_power_of_two() {
                tracing::warn!(n, start = format_args!("{start:#x}"), "the title asked to suspend a thread it did not make; left running");
            }
            return 0;
        }
        host!("kernel32.dll", "SuspendThread": extern "system" fn(*mut c_void) -> u32)(thread)
    }

    pub(super) fn set_thread_priority(thread: *mut c_void, priority: i32) -> i32 {
        // SAFETY: forward to the host import, which validates the thread handle.
        unsafe { windows_sys::Win32::System::Threading::SetThreadPriority(thread, priority) }
    }

    pub(super) fn under_wine() -> bool {
        crate::modules::xmem::on_wine()
    }
}

#[cfg(not(windows))]
mod host {
    use std::ffi::c_void;

    pub(super) fn get_module_handle_w(_: *const u16) -> *mut c_void {
        std::ptr::null_mut()
    }

    pub(super) fn get_module_handle_a(_: *const u8) -> *mut c_void {
        std::ptr::null_mut()
    }

    pub(super) fn load_library_ex_a(_: *const u8, _: *mut c_void, _: u32) -> *mut c_void {
        std::ptr::null_mut()
    }

    pub(super) fn get_module_file_name_w(_: *mut c_void, _: *mut u16, _: u32) -> u32 {
        0
    }

    pub(super) fn get_module_file_name_a(_: *mut c_void, _: *mut u8, _: u32) -> u32 {
        0
    }

    pub(super) fn set_last_error(_: u32) {}

    pub(super) fn load_library_ex_w(_: *const u16, _: *mut c_void, _: u32) -> *mut c_void {
        std::ptr::null_mut()
    }

    pub(super) fn get_proc_address(_: *mut c_void, _: *const u8) -> *mut c_void {
        std::ptr::null_mut()
    }

    pub(super) fn free_library(_: *mut c_void) -> i32 {
        0
    }

    pub(super) fn disable_thread_library_calls(_: *mut c_void) -> i32 {
        0
    }

    pub(super) fn exit(code: i32) -> ! {
        std::process::exit(code)
    }

    pub(super) fn abort() -> ! {
        std::process::abort()
    }

    pub(super) fn terminate_process(_: *mut c_void, code: u32) -> i32 {
        std::process::exit(code as i32)
    }

    pub(super) fn set_unhandled_exception_filter(_: extern "system" fn(*const c_void) -> i32) {}

    pub(super) fn report_unhandled(_: *const c_void) {}

    pub(super) fn note_title_output(_: &str) {}

    pub(super) fn callers() -> String {
        String::new()
    }

    pub(super) fn suspend_thread(_: *mut c_void) -> u32 {
        0
    }

    pub(super) fn set_thread_priority(_: *mut c_void, _: i32) -> i32 {
        1
    }

    pub(super) fn under_wine() -> bool {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clamp_switch_selects_startup_by_default_only_under_wine() {
        for value in [None, Some("")] {
            assert_eq!(IdleClamp::parse(value, || true), IdleClamp::Startup);
            assert_eq!(IdleClamp::parse(value, || false), IdleClamp::Never);
        }
        for value in ["0", "off", "FALSE", "no"] {
            assert_eq!(IdleClamp::parse(Some(value), || true), IdleClamp::Never);
        }
        for value in ["1", "on", "true"] {
            assert_eq!(IdleClamp::parse(Some(value), || false), IdleClamp::Always);
        }
        assert_eq!(
            IdleClamp::parse(Some(" Startup "), || false),
            IdleClamp::Startup
        );
    }

    #[test]
    #[cfg(windows)]
    fn explicit_modes_apply_the_requested_host_priorities() {
        use windows_sys::Win32::System::Threading::{GetCurrentThread, GetThreadPriority};
        std::thread::spawn(|| {
            // SAFETY: the pseudo-handle is used by the current thread.
            let thread = unsafe { GetCurrentThread() };
            for (value, expected_idle) in
                [("1", THREAD_PRIORITY_LOWEST), ("0", THREAD_PRIORITY_IDLE)]
            {
                let mode = IdleClamp::parse(Some(value), || true);
                for (requested, expected) in
                    [(THREAD_PRIORITY_IDLE, expected_idle), (-1, -1), (0, 0)]
                {
                    assert_ne!(mode.set(thread, requested), 0);
                    // SAFETY: thread is the current thread.
                    assert_eq!(unsafe { GetThreadPriority(thread) }, expected);
                }
            }
        })
        .join()
        .unwrap();
    }

    #[test]
    #[cfg(windows)]
    fn release_gate_waits_for_steady_world_draws_past_loading_screens() {
        let mut gate = startup_priority::ReleaseGate::new();
        // A splash/loading screen presenting hundreds of low-draw frames must
        // keep the startup clamp active.
        for frame in 1..=500 {
            assert!(!gate.observe(frame, 12));
        }
        // A brief burst of 3D frames followed by another loading screen resets
        // the streak instead of releasing prematurely.
        for frame in 501..=510 {
            assert!(!gate.observe(frame, startup_priority::WORLD_DRAWS));
        }
        assert!(!gate.observe(511, 8));
        // Repeated polls of a single frozen 3D frame must not advance the streak.
        for _ in 0..(startup_priority::STEADY_WORLD_SAMPLES + 5) {
            assert!(!gate.observe(512, startup_priority::WORLD_DRAWS + 50));
        }
        // Advancing through STEADY_WORLD_SAMPLES distinct world frames releases.
        let mut released = false;
        for step in 1..=startup_priority::STEADY_WORLD_SAMPLES {
            released = gate.observe(512 + u64::from(step), startup_priority::WORLD_DRAWS);
        }
        assert!(released);

        // Lightweight titles that never exceed WORLD_DRAWS still release at the
        // fallback frame cap.
        let mut low_draw = startup_priority::ReleaseGate::new();
        assert!(!low_draw.observe(startup_priority::FALLBACK_FRAMES - 1, 4));
        assert!(low_draw.observe(startup_priority::FALLBACK_FRAMES, 4));
    }

    #[test]
    #[cfg(windows)]
    fn startup_restores_idle_workers_and_respects_newer_priorities_from_aliases() {
        use std::os::windows::io::AsRawHandle;
        use std::sync::atomic::{AtomicU64, Ordering};
        use std::sync::mpsc;
        use std::time::{Duration, Instant};
        use windows_sys::Win32::System::Threading::{GetCurrentThread, GetThreadPriority};

        static FRAMES: AtomicU64 = AtomicU64::new(59);
        static DRAWS: AtomicU64 = AtomicU64::new(10);
        static STARTUP: startup_priority::Startup = startup_priority::Startup::with_poll(
            || (FRAMES.load(Ordering::Acquire), DRAWS.load(Ordering::Acquire)),
            Duration::from_millis(5),
        );
        let mut workers = Vec::new();
        for newer in [None, Some(0), Some(-1), Some(THREAD_PRIORITY_LOWEST)] {
            let (ready, started) = mpsc::channel();
            let (stop, wait) = mpsc::channel::<()>();
            let worker = std::thread::spawn(move || {
                // SAFETY: this pseudo-handle refers to the calling worker.
                let current = unsafe { GetCurrentThread() };
                assert_ne!(STARTUP.set(current, THREAD_PRIORITY_IDLE), 0);
                ready.send(()).unwrap();
                let _ = wait.recv();
            });
            started.recv().unwrap();
            let handle = worker.as_raw_handle();
            // SAFETY: worker owns this live thread handle.
            assert_eq!(unsafe { GetThreadPriority(handle) }, THREAD_PRIORITY_LOWEST);
            if let Some(newer) = newer {
                assert_ne!(STARTUP.set(handle, newer), 0);
            } else {
                // A rejected priority change must keep the pending IDLE request.
                assert_eq!(STARTUP.set(handle, 42), 0);
            }
            workers.push((worker, stop, newer.unwrap_or(THREAD_PRIORITY_IDLE)));
        }

        // Loading-screen frames with low draw counts must keep workers boosted.
        for frame in 60..=200 {
            FRAMES.store(frame, Ordering::Release);
        }
        std::thread::sleep(Duration::from_millis(60));
        // SAFETY: workers[0] is still live.
        assert_eq!(
            unsafe { GetThreadPriority(workers[0].0.as_raw_handle()) },
            THREAD_PRIORITY_LOWEST
        );

        // Steady world frames trigger the watcher without any priority call.
        DRAWS.store(startup_priority::WORLD_DRAWS + 100, Ordering::Release);
        let deadline = Instant::now() + Duration::from_secs(5);
        // SAFETY: all workers stay live until their stop senders are dropped.
        while unsafe { GetThreadPriority(workers[0].0.as_raw_handle()) } != THREAD_PRIORITY_IDLE {
            assert!(Instant::now() < deadline, "startup worker still boosted");
            FRAMES.fetch_add(1, Ordering::AcqRel);
            std::thread::sleep(Duration::from_millis(10));
        }
        for (worker, stop, expected) in workers {
            let handle = worker.as_raw_handle();
            // SAFETY: worker owns this live thread handle.
            assert_eq!(unsafe { GetThreadPriority(handle) }, expected);
            assert_ne!(STARTUP.set(handle, THREAD_PRIORITY_IDLE), 0);
            // SAFETY: worker owns this live thread handle.
            assert_eq!(unsafe { GetThreadPriority(handle) }, THREAD_PRIORITY_IDLE);
            drop(stop);
            worker.join().unwrap();
        }
    }

    /// A thread of ours (started outside any title image) is not stopped
    /// when the title asks to suspend it.
    #[test]
    #[cfg(windows)]
    fn threads_the_title_did_not_make_are_not_suspended() {
        use std::os::windows::io::AsRawHandle;
        use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
        static COUNT: AtomicU64 = AtomicU64::new(0);
        static STOP: AtomicBool = AtomicBool::new(false);
        let worker = std::thread::spawn(|| {
            while !STOP.load(Ordering::Relaxed) {
                COUNT.fetch_add(1, Ordering::Relaxed);
                std::hint::spin_loop();
            }
        });
        let handle = worker.as_raw_handle().cast();
        assert_eq!(SuspendThread(handle), 0);
        let before = COUNT.load(Ordering::Relaxed);
        std::thread::sleep(std::time::Duration::from_millis(50));
        assert!(COUNT.load(Ordering::Relaxed) > before, "it kept running");
        STOP.store(true, Ordering::Relaxed);
        worker.join().unwrap();
    }

    #[test]
    // The title names its images with Windows paths.
    #[cfg(windows)]
    fn title_images_report_their_original_path() {
        let base = 0x7000_0000_0000;
        runtime::set_image_path(base, std::path::Path::new(r"C:\title\game.exe"));
        let module = base as *mut c_void;
        let mut buf = [0xFFFFu16; 32];
        let n = GetModuleFileNameW(module, buf.as_mut_ptr(), buf.len() as u32);
        assert_eq!(
            String::from_utf16_lossy(&buf[..n as usize]),
            r"C:\title\game.exe"
        );
        assert_eq!(buf[n as usize], 0);

        // Too small: truncated, NUL-terminated, the buffer size returned.
        let mut small = [0u8; 4];
        assert_eq!(GetModuleFileNameA(module, small.as_mut_ptr(), 4), 4);
        assert_eq!(&small, &[b'C', b':', b'\\', 0]);
    }

    /// The host clears the last error when the name fits (titles tell a
    /// truncated name from a whole one by it, also after a call that
    /// filled the buffer exactly); a title image's name does the same.
    #[cfg(windows)]
    #[test]
    fn a_module_name_that_fits_clears_the_last_error() {
        use windows_sys::Win32::Foundation::{GetLastError, SetLastError};
        // SAFETY: reads this thread's last error.
        let last_error = || unsafe { GetLastError() };
        // SAFETY: sets this thread's last error.
        let stale = || unsafe { SetLastError(ERROR_INSUFFICIENT_BUFFER) };
        let (mut wide, mut narrow) = ([0u16; 512], [0u8; 512]);

        // What the host does, for one of its own modules.
        let kernel32 = host::get_module_handle_w(w("kernel32.dll").as_ptr());
        stale();
        assert_ne!(GetModuleFileNameW(kernel32, wide.as_mut_ptr(), 512), 0);
        assert_eq!(last_error(), 0, "the host, wide");
        stale();
        assert_ne!(GetModuleFileNameA(kernel32, narrow.as_mut_ptr(), 512), 0);
        assert_eq!(last_error(), 0, "the host, narrow");

        let base = 0x7200_0000_0000;
        runtime::set_image_path(base, std::path::Path::new(r"C:\title\game.exe"));
        let module = base as *mut c_void;
        // Too small: the error says so, as before.
        // SAFETY: this thread's last error.
        unsafe { SetLastError(0) };
        assert_eq!(GetModuleFileNameW(module, wide.as_mut_ptr(), 4), 4);
        assert_eq!(last_error(), ERROR_INSUFFICIENT_BUFFER);
        // Then with room, the way titles grow their buffer until it fits.
        assert_eq!(GetModuleFileNameW(module, wide.as_mut_ptr(), 512), 17);
        assert_eq!(last_error(), 0, "a title image, wide");
        stale();
        assert_eq!(GetModuleFileNameA(module, narrow.as_mut_ptr(), 512), 17);
        assert_eq!(last_error(), 0, "a title image, narrow");
        // An exact fit is whole too (17 characters and the NUL).
        stale();
        assert_eq!(GetModuleFileNameA(module, narrow.as_mut_ptr(), 18), 17);
        assert_eq!(last_error(), 0);
        assert_eq!(GetModuleFileNameA(module, narrow.as_mut_ptr(), 17), 17);
        assert_eq!(last_error(), ERROR_INSUFFICIENT_BUFFER);
    }

    #[cfg(windows)]
    fn w(text: &str) -> Vec<u16> {
        text.encode_utf16().chain(Some(0)).collect()
    }

    #[cfg(windows)]
    #[test]
    fn host_lookups_by_name_get_our_overrides() {
        let kernel32 = GetModuleHandleW(w("kernel32.dll").as_ptr());
        assert!(!kernel32.is_null());
        let ours = crate::registry::lookup("kernel32.dll", "CreateFileW").unwrap();
        assert_eq!(
            GetProcAddress(kernel32, c"CreateFileW".as_ptr().cast()) as usize,
            ours
        );
        // A plain name stays the host's.
        let host = host::get_proc_address(kernel32, c"GetTickCount".as_ptr().cast());
        assert!(!host.is_null());
        assert_eq!(
            GetProcAddress(kernel32, c"GetTickCount".as_ptr().cast()),
            host
        );
        // Host DLLs outside the host policy do not exist for the title.
        assert!(LoadLibraryW(w("wininet.dll").as_ptr()).is_null());
        // By its full path too: the host's own, or the load would fail whatever the policy says.
        let urlmon = std::env::var("SystemRoot").unwrap() + r"\System32\urlmon";
        let urlmon = std::ffi::CString::new(urlmon).unwrap();
        assert!(LoadLibraryA(urlmon.as_ptr().cast()).is_null());
        assert!(GetModuleHandleW(w("WININET.DLL").as_ptr()).is_null());
        assert_eq!(
            // SAFETY: reads this thread's last error.
            unsafe { windows_sys::Win32::Foundation::GetLastError() },
            ERROR_MOD_NOT_FOUND
        );
        assert!(!LoadLibraryW(w("kernel32").as_ptr()).is_null());
        // By ordinal too (ws2_32 is `connect`).
        let ws2 = LoadLibraryW(w("ws2_32.dll").as_ptr());
        assert_eq!(
            GetProcAddress(ws2, 4 as *const u8) as usize,
            crate::registry::lookup("ws2_32.dll", "connect").unwrap()
        );
    }

    #[test]
    // The title names its images with Windows paths.
    #[cfg(windows)]
    fn title_dlls_and_pseudo_modules_are_found_by_name() {
        let base = 0x7100_0000_0000usize;
        runtime::set_image_path(base, std::path::Path::new(r"C:\title\Mapped.dll"));
        runtime::set_title_dll_loader(Box::new(|file| match file {
            "late.dll" => Ok(Some(0x7200_0000_0000)),
            "broken.dll" => Err("bad image".into()),
            _ => Ok(None),
        }));
        let mapped = base as *mut c_void;
        assert_eq!(GetModuleHandleW(w("MAPPED").as_ptr()), mapped);
        assert_eq!(GetModuleHandleA(c"sub\\mapped.dll".as_ptr().cast()), mapped);
        assert_eq!(LoadLibraryW(w("mapped.dll").as_ptr()), mapped);
        assert_eq!(FreeLibrary(mapped), 1, "title images stay loaded");

        // Not mapped yet: `LoadLibrary` maps it, `GetModuleHandle` does not.
        assert!(GetModuleHandleW(w("late.dll").as_ptr()).is_null());
        assert_eq!(
            LoadLibraryA(c"late".as_ptr().cast()) as usize,
            0x7200_0000_0000
        );
        assert!(LoadLibraryA(c"broken.dll".as_ptr().cast()).is_null());
        // As data it runs no code, so the host loads it (and finds nothing).
        let data = LoadLibraryExW(w("late.dll").as_ptr(), std::ptr::null_mut(), 0x2);
        assert_ne!(data as usize, 0x7200_0000_0000);

        let runtime = LoadLibraryA(c"xgameruntime.dll".as_ptr().cast());
        assert!(!runtime.is_null());
        assert_eq!(GetModuleHandleW(w("XGameRuntime.dll").as_ptr()), runtime);
    }

    /// No buffer: nothing written, the error says it was too small.
    #[test]
    fn a_title_image_name_into_no_buffer() {
        let base = 0x7300_0000_0000;
        runtime::set_image_path(base, std::path::Path::new(r"C:\title\game.exe"));
        let module = base as *mut c_void;
        assert_eq!(GetModuleFileNameW(module, std::ptr::null_mut(), 0), 0);
        assert_eq!(GetModuleFileNameA(module, std::ptr::null_mut(), 0), 0);
        #[cfg(windows)]
        {
            // SAFETY: reads this thread's last error.
            let last = unsafe { windows_sys::Win32::Foundation::GetLastError() };
            assert_eq!(last, ERROR_INSUFFICIENT_BUFFER);
        }
    }
}
