//! Typed command values (W3). Plain data: nothing here can execute anything.
//! The platform layer (Phase 1+) decides *how*; the core only decides *what*.

use serde::Serialize;

/// Catalogue v1 command identifiers, in catalogue order.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
pub enum CommandId {
    OpenApp,
    SwitchApp,
    QuitApp,
    SetVolume,
    ChangeVolume,
    SearchWeb,
    OpenFolder,
    RunRoutine,
    TypeText,
    Power,
}

impl CommandId {
    pub fn from_catalogue_id(id: &str) -> Option<Self> {
        Some(match id {
            "open_app" => Self::OpenApp,
            "switch_app" => Self::SwitchApp,
            "quit_app" => Self::QuitApp,
            "set_volume" => Self::SetVolume,
            "change_volume" => Self::ChangeVolume,
            "search_web" => Self::SearchWeb,
            "open_folder" => Self::OpenFolder,
            "run_routine" => Self::RunRoutine,
            "type_text" => Self::TypeText,
            "power" => Self::Power,
            _ => return None,
        })
    }

    pub fn catalogue_id(self) -> &'static str {
        match self {
            Self::OpenApp => "open_app",
            Self::SwitchApp => "switch_app",
            Self::QuitApp => "quit_app",
            Self::SetVolume => "set_volume",
            Self::ChangeVolume => "change_volume",
            Self::SearchWeb => "search_web",
            Self::OpenFolder => "open_folder",
            Self::RunRoutine => "run_routine",
            Self::TypeText => "type_text",
            Self::Power => "power",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
pub enum VolumeDirection {
    Up,
    Down,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
pub enum SearchProvider {
    Google,
    YouTube,
    GoogleScholar,
    Arxiv,
    GitHub,
}

impl SearchProvider {
    pub fn from_catalogue_id(id: &str) -> Option<Self> {
        Some(match id {
            "Google" => Self::Google,
            "YouTube" => Self::YouTube,
            "GoogleScholar" => Self::GoogleScholar,
            "Arxiv" => Self::Arxiv,
            "GitHub" => Self::GitHub,
            _ => return None,
        })
    }
}

impl SearchProvider {
    pub fn name(self) -> &'static str {
        match self {
            Self::Google => "Google",
            Self::YouTube => "YouTube",
            Self::GoogleScholar => "Google Scholar",
            Self::Arxiv => "arXiv",
            Self::GitHub => "GitHub",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
pub enum Folder {
    Downloads,
    Documents,
    Desktop,
}

impl Folder {
    pub fn from_catalogue_id(id: &str) -> Option<Self> {
        Some(match id {
            "Downloads" => Self::Downloads,
            "Documents" => Self::Documents,
            "Desktop" => Self::Desktop,
            _ => return None,
        })
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Downloads => "Downloads",
            Self::Documents => "Documents",
            Self::Desktop => "Desktop",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
pub enum PowerAction {
    ShutDown,
    Restart,
    LogOut,
}

impl PowerAction {
    pub fn from_catalogue_kind(kind: &str) -> Option<Self> {
        Some(match kind {
            "ShutDown" => Self::ShutDown,
            "Restart" => Self::Restart,
            "LogOut" => Self::LogOut,
            _ => return None,
        })
    }
}

/// What the user asked for. Resolved and validated; never executed by the core.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize)]
pub enum JarvisAction {
    OpenApp {
        name: String,
    },
    SwitchApp {
        name: String,
    },
    QuitApp {
        name: String,
    },
    SetVolume {
        level: u8,
    },
    ChangeVolume {
        direction: VolumeDirection,
        step: u8,
    },
    /// `url` is the provider's allowlisted template with the percent-encoded query.
    SearchWeb {
        provider: SearchProvider,
        query: String,
        url: String,
    },
    OpenFolder {
        folder: Folder,
    },
    RunRoutine {
        id: String,
    },
    TypeText {
        text: String,
    },
    Power {
        action: PowerAction,
    },
}

impl JarvisAction {
    pub fn command(&self) -> CommandId {
        match self {
            Self::OpenApp { .. } => CommandId::OpenApp,
            Self::SwitchApp { .. } => CommandId::SwitchApp,
            Self::QuitApp { .. } => CommandId::QuitApp,
            Self::SetVolume { .. } => CommandId::SetVolume,
            Self::ChangeVolume { .. } => CommandId::ChangeVolume,
            Self::SearchWeb { .. } => CommandId::SearchWeb,
            Self::OpenFolder { .. } => CommandId::OpenFolder,
            Self::RunRoutine { .. } => CommandId::RunRoutine,
            Self::TypeText { .. } => CommandId::TypeText,
            Self::Power { .. } => CommandId::Power,
        }
    }
}
