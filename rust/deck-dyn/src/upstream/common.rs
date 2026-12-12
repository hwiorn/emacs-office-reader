//! Shared harness for the ported deckcraft engine tests (`src/upstream/*.rs`).
//!
//! deckcraft's own tests drive an engine `Session` by command id.  The ports here wrap the
//! adapter's `Deck`: `execute` goes through `Deck::execute` like the Emacs commands do, and
//! everything else (reading the document model, pointer and key events) reaches the engine
//! session the deck owns.

#![allow(dead_code)]

use std::ops::{Deref, DerefMut};

use serde_json::Value;

use crate::deck::Deck;

pub struct Session {
    deck: Deck,
}

impl Session {
    /// A session with one new presentation open.
    pub fn with_new() -> Session {
        Session { deck: Deck::new_blank().expect("new presentation") }
    }

    /// A session with no document open.
    pub fn new() -> Session {
        Session { deck: Deck::from_session(deckcraft_engine::Session::new()) }
    }

    pub fn execute(&mut self, id: &str, params: &Value) -> Result<Value, String> {
        let out = self.deck.execute(id, &params.to_string())?;
        serde_json::from_str(&out).map_err(|e| e.to_string())
    }
}

impl Deref for Session {
    type Target = deckcraft_engine::Session;
    fn deref(&self) -> &Self::Target {
        &self.deck.session
    }
}

impl DerefMut for Session {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.deck.session
    }
}

pub fn session() -> Session {
    Session::with_new()
}
