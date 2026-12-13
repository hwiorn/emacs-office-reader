//! Helpers shared by every emacs-office-reader dynamic module.
//!
//! - [`guard`]: run engine code so that panics and errors become `rust-error`
//!   signals instead of unwinding across the module boundary.
//! - [`session`]: the `RefCell` user-pointer pattern for document sessions.
//! - [`image`]: rotation/inversion of RGBA rasters and PNG encode/decode.
//! - [`text`]: UTF-8 byte offset <-> character offset conversion.
//! - [`json`]: JSON parameter parsing and result serialisation.
//! - [`kindle`]: sniffing of Kindle containers (MOBI, AZW3, print replica, KFX, Topaz).
//! - [`lisp`]: conversions to Emacs values that every module needs.

pub mod guard;
pub mod image;
pub mod json;
pub mod kindle;
pub mod lisp;
pub mod session;
pub mod text;

pub use guard::{catch, guard};
pub use session::{with_mut, with_ref};
