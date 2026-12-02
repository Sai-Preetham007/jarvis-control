//! Jarvis command router: turns recognised speech into a typed command
//! (`Resolution`). The catalogue is data (`catalogue/v1.json`); the shared
//! text helpers (`icu`, `unicode`) come from `jarvis-core` in jarvis-dictate.

pub mod commands;
pub mod router;

pub use commands::{CommandId, Folder, JarvisAction, PowerAction, SearchProvider, VolumeDirection};
pub use router::{MatchKind, Resolution, Resolved, Router, Routine, UnknownReason};
