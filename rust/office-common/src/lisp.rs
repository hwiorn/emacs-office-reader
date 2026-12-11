//! Conversions to Emacs values shared by the modules.

use emacs::{Env, IntoLisp, Result, Value};

/// A unibyte Lisp string holding `bytes` (image data, raw file content).
pub fn unibyte<'e>(env: &'e Env, bytes: &[u8]) -> Result<Value<'e>> {
    bytes.into_lisp(env)
}

/// `(TYPE . BYTES)`: an image type symbol such as `png` or `svg` and its data.
pub fn image_data<'e>(env: &'e Env, kind: &str, bytes: &[u8]) -> Result<Value<'e>> {
    env.cons(env.intern(kind)?, unibyte(env, bytes)?)
}

/// A proper Lisp list built from already converted values.
pub fn list<'e>(env: &'e Env, items: Vec<Value<'e>>) -> Result<Value<'e>> {
    let mut out = env.intern("nil")?;
    for item in items.into_iter().rev() {
        out = env.cons(item, out)?;
    }
    Ok(out)
}
