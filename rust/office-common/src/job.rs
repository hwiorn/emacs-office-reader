//! Background jobs: work that runs on a worker thread while Emacs stays responsive.
//!
//! A module never touches Emacs values off the main thread.  The main thread
//! takes a *snapshot* of what it needs (a clone of the document, or the
//! serialised bytes) and hands it to [`spawn`] as a closure; the closure
//! reports progress and checks for cancellation through its [`JobCtx`].
//! Progress and completion reach Emacs without polling: Lisp opens a pipe
//! process and gives it to [`set_channel`] (`Env::open_channel`, Emacs 28+),
//! and the worker writes one line per event to it, which Emacs delivers to the
//! process filter.
//!
//! Wire format, one event per line, fields separated by a tab:
//!
//! - `P id fraction label`: progress, 0.0 to 1.0
//! - `D id state`: the job finished; `state` is `done`, `failed` or `cancelled`
//!
//! The finished value stays in the registry until the main thread collects it
//! with [`take`], which is where it may touch the document again (to mark it
//! saved at the snapshot, say).

use std::any::Any;
use std::collections::HashMap;
use std::io::Write;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::thread;

/// What a job is called to Emacs.
pub type JobId = u64;

/// The error a job returns when it stopped because it was cancelled.
pub const CANCELLED: &str = "cancelled";

/// Smallest progress step worth an event (1%).
const PROGRESS_STEP: f64 = 0.01;

type Payload = Box<dyn Any + Send>;

enum State {
    Running,
    Done(Option<Payload>),
    Failed(String),
    Cancelled,
}

struct Shared {
    cancel: AtomicBool,
    progress: Mutex<(f64, String)>,
    state: Mutex<State>,
}

struct Registry {
    next: AtomicU64,
    jobs: Mutex<HashMap<JobId, Arc<Shared>>>,
    channel: Mutex<Option<Box<dyn Write + Send>>>,
}

fn registry() -> &'static Registry {
    static REGISTRY: OnceLock<Registry> = OnceLock::new();
    REGISTRY.get_or_init(|| Registry {
        next: AtomicU64::new(1),
        jobs: Mutex::new(HashMap::new()),
        channel: Mutex::new(None),
    })
}

/// A lock that survives a panicking holder: job state stays readable.
fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Write `line` to the notification channel; a closed channel is dropped.
fn notify(line: &str) {
    let mut channel = lock(&registry().channel);
    if let Some(writer) = channel.as_mut() {
        if writer.write_all(line.as_bytes()).and_then(|()| writer.flush()).is_err() {
            *channel = None;
        }
    }
}

/// The worker's side of a job: progress out, cancellation in.
pub struct JobCtx {
    id: JobId,
    shared: Arc<Shared>,
}

impl JobCtx {
    /// Report that `fraction` (0.0 to 1.0) of the work is done and what is being done.
    pub fn progress(&self, fraction: f64, label: &str) {
        let fraction = fraction.clamp(0.0, 1.0);
        {
            let mut p = lock(&self.shared.progress);
            if (fraction - p.0).abs() < PROGRESS_STEP && p.1 == label {
                return;
            }
            *p = (fraction, label.to_string());
        }
        notify(&format!("P\t{}\t{:.3}\t{}\n", self.id, fraction, label.replace(['\t', '\n'], " ")));
    }

    /// True once Emacs asked to cancel this job.
    pub fn cancelled(&self) -> bool {
        self.shared.cancel.load(Ordering::SeqCst)
    }

    /// `Err(CANCELLED)` once Emacs asked to cancel, so `ctx.check()?` stops the work.
    pub fn check(&self) -> Result<(), String> {
        if self.cancelled() {
            Err(CANCELLED.to_string())
        } else {
            Ok(())
        }
    }
}

/// Run `work` on a new thread and return its id.
///
/// A panic in `work` ends the job as `failed` with an `engine panic:` message;
/// it never unwinds into Emacs.  An `Err(CANCELLED)` ends it as `cancelled`.
pub fn spawn<T, F>(work: F) -> JobId
where
    T: Send + 'static,
    F: FnOnce(&JobCtx) -> Result<T, String> + Send + 'static,
{
    let reg = registry();
    let id = reg.next.fetch_add(1, Ordering::SeqCst);
    let shared = Arc::new(Shared {
        cancel: AtomicBool::new(false),
        progress: Mutex::new((0.0, String::new())),
        state: Mutex::new(State::Running),
    });
    lock(&reg.jobs).insert(id, Arc::clone(&shared));
    let ctx = JobCtx { id, shared };
    let spawned = thread::Builder::new().name(format!("office-reader-job-{id}")).spawn(move || {
        let outcome = crate::guard::catch(|| work(&ctx));
        let (state, word) = match outcome {
            Ok(value) => (State::Done(Some(Box::new(value))), "done"),
            Err(e) if e == CANCELLED => (State::Cancelled, "cancelled"),
            Err(e) => (State::Failed(e), "failed"),
        };
        *lock(&ctx.shared.state) = state;
        notify(&format!("D\t{}\t{}\n", ctx.id, word));
    });
    if let Err(e) = spawned {
        if let Some(shared) = lock(&reg.jobs).get(&id) {
            *lock(&shared.state) = State::Failed(format!("cannot start a worker thread: {e}"));
        }
        notify(&format!("D\t{id}\tfailed\n"));
    }
    id
}

/// Where a job stands, for `status`.
#[derive(Debug, Clone, PartialEq)]
pub struct Status {
    /// `running`, `done`, `failed` or `cancelled`.
    pub state: &'static str,
    pub fraction: f64,
    pub label: String,
    /// The failure message of a `failed` job.
    pub error: Option<String>,
}

/// The state of job `id`, or `None` for an id never issued or already collected.
pub fn status(id: JobId) -> Option<Status> {
    let shared = Arc::clone(lock(&registry().jobs).get(&id)?);
    let (fraction, label) = lock(&shared.progress).clone();
    let (state, error) = match &*lock(&shared.state) {
        State::Running => ("running", None),
        State::Done(_) => ("done", None),
        State::Failed(e) => ("failed", Some(e.clone())),
        State::Cancelled => ("cancelled", None),
    };
    Some(Status { state, fraction, label, error })
}

/// Ask job `id` to stop; false when there is no such job.  The job ends
/// `cancelled` when its closure notices (`ctx.check()`); a job past its last
/// check still ends `done`.
pub fn cancel(id: JobId) -> bool {
    match lock(&registry().jobs).get(&id) {
        Some(shared) => {
            shared.cancel.store(true, Ordering::SeqCst);
            true
        }
        None => false,
    }
}

/// Collect the value of a finished job and forget it.  A job that is still
/// running, failed, was cancelled or holds another type is an error, and a
/// finished one is forgotten either way.
pub fn take<T: 'static>(id: JobId) -> Result<T, String> {
    let shared = lock(&registry().jobs).get(&id).cloned().ok_or_else(|| format!("no job {id}"))?;
    let result = match &mut *lock(&shared.state) {
        State::Running => return Err(format!("job {id} is still running")),
        State::Done(payload) => match payload.take() {
            Some(p) => p.downcast::<T>().map(|b| *b).map_err(|_| format!("job {id} produced another kind of result")),
            None => Err(format!("job {id} was already collected")),
        },
        State::Failed(e) => Err(e.clone()),
        State::Cancelled => Err(CANCELLED.to_string()),
    };
    forget(id);
    result
}

/// Drop job `id` and its value.  A running job keeps running to its end.
pub fn forget(id: JobId) {
    lock(&registry().jobs).remove(&id);
}

/// Jobs still running.
pub fn running() -> usize {
    lock(&registry().jobs).values().filter(|s| matches!(&*lock(&s.state), State::Running)).count()
}

/// Deliver events to `writer`, replacing any earlier channel.
pub fn set_channel(writer: Box<dyn Write + Send>) {
    *lock(&registry().channel) = Some(writer);
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::{Duration, Instant};

    /// A channel writer that forwards each written line to the test.
    struct Lines(mpsc::Sender<String>);
    impl Write for Lines {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            let _ = self.0.send(String::from_utf8_lossy(buf).into_owned());
            Ok(buf.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    fn wait_for(id: JobId, want: &str) -> Status {
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            let s = status(id).expect("job known");
            if s.state == want {
                return s;
            }
            assert!(Instant::now() < deadline, "job {id} stayed {} (wanted {want})", s.state);
            thread::sleep(Duration::from_millis(5));
        }
    }

    #[test]
    fn a_job_returns_its_value_and_is_collected_once() {
        let id = spawn(|ctx| {
            ctx.progress(0.5, "halfway");
            Ok(41 + 1)
        });
        wait_for(id, "done");
        assert_eq!(take::<i32>(id), Ok(42));
        assert!(status(id).is_none());
        assert!(take::<i32>(id).is_err());
    }

    #[test]
    fn progress_is_reported_with_its_label() {
        let (release_tx, release_rx) = mpsc::channel::<()>();
        let id = spawn(move |ctx| {
            ctx.progress(0.5, "encode");
            release_rx.recv().map_err(|e| e.to_string())?;
            Ok(())
        });
        let deadline = Instant::now() + Duration::from_secs(10);
        while status(id).unwrap().label != "encode" {
            assert!(Instant::now() < deadline, "progress never arrived");
            thread::sleep(Duration::from_millis(5));
        }
        let s = status(id).unwrap();
        assert_eq!((s.state, s.fraction), ("running", 0.5));
        release_tx.send(()).unwrap();
        wait_for(id, "done");
        forget(id);
    }

    #[test]
    fn cancel_stops_a_cooperating_job() {
        let id = spawn(|ctx| {
            loop {
                ctx.check()?;
                thread::sleep(Duration::from_millis(2));
            }
            #[allow(unreachable_code)]
            Ok(())
        });
        assert!(cancel(id));
        wait_for(id, "cancelled");
        assert_eq!(take::<()>(id), Err(CANCELLED.to_string()));
        assert!(!cancel(id));
    }

    #[test]
    fn a_panic_in_the_worker_is_an_error_not_an_abort() {
        let id = spawn(|_| -> Result<(), String> { panic!("engine blew up") });
        let s = wait_for(id, "failed");
        assert_eq!(s.error.as_deref(), Some("engine panic: engine blew up"));
        assert_eq!(take::<()>(id), Err("engine panic: engine blew up".to_string()));
    }

    #[test]
    fn an_error_result_fails_the_job_with_its_message() {
        let id = spawn(|_| -> Result<(), String> { Err("disk full".into()) });
        wait_for(id, "failed");
        assert_eq!(take::<()>(id), Err("disk full".to_string()));
    }

    #[test]
    fn taking_a_running_job_or_the_wrong_type_is_an_error() {
        let (release_tx, release_rx) = mpsc::channel::<()>();
        let id = spawn(move |_| {
            release_rx.recv().map_err(|e| e.to_string())?;
            Ok("text".to_string())
        });
        assert!(take::<String>(id).unwrap_err().contains("still running"));
        release_tx.send(()).unwrap();
        wait_for(id, "done");
        assert!(take::<i32>(id).unwrap_err().contains("another kind"));
    }

    #[test]
    fn events_reach_the_channel_without_polling() {
        let (tx, rx) = mpsc::channel();
        set_channel(Box::new(Lines(tx)));
        let (go_tx, go_rx) = mpsc::channel::<()>();
        let id = spawn(move |ctx| {
            go_rx.recv().map_err(|e| e.to_string())?;
            ctx.progress(0.25, "write\tfile");
            Ok(())
        });
        go_tx.send(()).unwrap();
        let mut seen = String::new();
        let deadline = Instant::now() + Duration::from_secs(10);
        while !seen.contains(&format!("D\t{id}\tdone\n")) {
            assert!(Instant::now() < deadline, "no completion event, got {seen:?}");
            if let Ok(chunk) = rx.recv_timeout(Duration::from_millis(50)) {
                seen.push_str(&chunk);
            }
        }
        assert!(seen.contains(&format!("P\t{id}\t0.250\twrite file\n")), "{seen:?}");
        let progress_at = seen.find(&format!("P\t{id}\t")).unwrap();
        let done_at = seen.find(&format!("D\t{id}\t")).unwrap();
        assert!(progress_at < done_at, "progress precedes completion: {seen:?}");
        take::<()>(id).unwrap();
    }

    #[test]
    fn jobs_run_in_parallel_with_the_caller() {
        let started = Instant::now();
        let id = spawn(|_| {
            thread::sleep(Duration::from_millis(300));
            Ok(())
        });
        assert!(started.elapsed() < Duration::from_millis(100), "spawn must not wait for the job");
        assert_eq!(status(id).unwrap().state, "running");
        wait_for(id, "done");
        forget(id);
    }
}

/// The Lisp side of the job runner, defined once per module (`#[defun]` items
/// are registered by the crate that expands them, so each module expands this
/// macro next to its `#[emacs::module]`):
///
/// - `job-channel PROCESS`: deliver events to the pipe process PROCESS.
/// - `job-status ID`: `(STATE FRACTION LABEL ERROR)`, or nil for an unknown job.
/// - `job-cancel ID`: ask the job to stop; non-nil when the job exists.
/// - `job-forget ID`: drop a finished job.
#[macro_export]
macro_rules! job_defuns {
    () => {
        /// Deliver job events (see `office_common::job`) to the pipe process PROCESS.
        #[emacs::defun]
        fn job_channel(env: &emacs::Env, process: emacs::Value<'_>) -> emacs::Result<()> {
            let writer = env.open_channel(process)?;
            $crate::job::set_channel(Box::new(writer));
            Ok(())
        }

        /// `(STATE FRACTION LABEL ERROR)` of job ID, STATE being `running`, `done`, `failed`
        /// or `cancelled`; nil when there is no such job.
        #[emacs::defun]
        fn job_status<'e>(env: &'e emacs::Env, id: i64) -> emacs::Result<emacs::Value<'e>> {
            use emacs::IntoLisp;
            match $crate::job::status(id as u64) {
                None => env.intern("nil"),
                Some(s) => $crate::lisp::list(
                    env,
                    vec![
                        env.intern(s.state)?,
                        s.fraction.into_lisp(env)?,
                        s.label.into_lisp(env)?,
                        s.error.into_lisp(env)?,
                    ],
                ),
            }
        }

        /// Ask job ID to stop; non-nil when the job exists.
        #[emacs::defun]
        fn job_cancel(id: i64) -> emacs::Result<bool> {
            Ok($crate::job::cancel(id as u64))
        }

        /// Drop the finished job ID and its value.
        #[emacs::defun]
        fn job_forget(id: i64) -> emacs::Result<()> {
            $crate::job::forget(id as u64);
            Ok(())
        }
    };
}
