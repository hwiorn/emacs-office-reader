//! The user-pointer session pattern.
//!
//! A module returns its document session to Emacs as `RefCell<Session>`
//! (`#[defun(user_ptr)]`); every other defun receives `&RefCell<Session>` and
//! goes through [`with_ref`] or [`with_mut`]. Both check the borrow (a
//! re-entrant call reports "document is busy" instead of panicking) and run
//! the body under [`crate::guard`].

use std::cell::RefCell;

/// Borrow the session immutably and run `f` under [`crate::guard`].
pub fn with_ref<S, T>(
    handle: &RefCell<S>,
    f: impl FnOnce(&S) -> Result<T, String>,
) -> emacs::Result<T> {
    crate::guard(|| {
        let session = handle
            .try_borrow()
            .map_err(|_| "document is busy (re-entrant module call)".to_string())?;
        f(&session)
    })
}

/// Borrow the session mutably and run `f` under [`crate::guard`].
pub fn with_mut<S, T>(
    handle: &RefCell<S>,
    f: impl FnOnce(&mut S) -> Result<T, String>,
) -> emacs::Result<T> {
    crate::guard(|| {
        let mut session = handle
            .try_borrow_mut()
            .map_err(|_| "document is busy (re-entrant module call)".to_string())?;
        f(&mut session)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn with_mut_mutates_and_with_ref_reads() {
        let handle = RefCell::new(1);
        with_mut(&handle, |n| {
            *n += 41;
            Ok(())
        })
        .unwrap();
        assert_eq!(with_ref(&handle, |n| Ok(*n)).unwrap(), 42);
    }

    #[test]
    fn busy_session_is_an_error_not_a_panic() {
        let handle = RefCell::new(0);
        let _held = handle.borrow_mut();
        let err = with_ref(&handle, |n| Ok(*n)).unwrap_err();
        assert!(err.to_string().contains("document is busy"));
    }

    #[test]
    fn panic_inside_session_body_is_contained() {
        let handle = RefCell::new(vec![1]);
        let err = with_ref(&handle, |v| Ok(v[3])).unwrap_err();
        assert!(err.to_string().contains("engine panic"));
        assert!(handle.try_borrow_mut().is_ok(), "borrow must be released after a panic");
    }
}
