//! Panic containment for module entry points.
//!
//! Every `#[defun]` body runs through [`guard`]: an `Err(String)` or a panic
//! inside the engine becomes an `emacs::Error` whose message Emacs signals as
//! `rust-error`, so Lisp code handles engine failures with one condition.

use std::any::Any;
use std::panic::{self, AssertUnwindSafe};

fn panic_message(payload: &(dyn Any + Send)) -> String {
    if let Some(s) = payload.downcast_ref::<&str>() {
        (*s).to_string()
    } else if let Some(s) = payload.downcast_ref::<String>() {
        s.clone()
    } else {
        "unknown panic payload".to_string()
    }
}

/// Run `f`, turning a panic into `Err("engine panic: ...")`.
pub fn catch<T>(f: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    match panic::catch_unwind(AssertUnwindSafe(f)) {
        Ok(result) => result,
        Err(payload) => Err(format!("engine panic: {}", panic_message(payload.as_ref()))),
    }
}

/// Run `f` for a module function: errors and panics become `rust-error`.
pub fn guard<T>(f: impl FnOnce() -> Result<T, String>) -> emacs::Result<T> {
    catch(f).map_err(emacs::Error::msg)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn catch_passes_values_and_errors_through() {
        assert_eq!(catch(|| Ok::<_, String>(7)), Ok(7));
        assert_eq!(catch(|| Err::<i32, _>("bad page".to_string())), Err("bad page".to_string()));
    }

    #[test]
    fn catch_turns_str_and_string_panics_into_errors() {
        let err = catch::<()>(|| panic!("boom")).unwrap_err();
        assert_eq!(err, "engine panic: boom");
        let err = catch::<()>(|| panic!("{} {}", "page", 3)).unwrap_err();
        assert_eq!(err, "engine panic: page 3");
    }

    #[test]
    fn guard_converts_errors_to_emacs_errors() {
        let err = guard::<()>(|| Err("no such page".into())).unwrap_err();
        assert!(err.to_string().contains("no such page"));
        let err = guard::<()>(|| panic!("index out of bounds")).unwrap_err();
        assert!(err.to_string().contains("engine panic: index out of bounds"));
    }
}
