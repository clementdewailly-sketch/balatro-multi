//! Détection du dossier de Balatro et du dossier Mods selon le système.

use std::path::{Path, PathBuf};

pub const BALATRO_APP_ID: &str = "2379780";

#[derive(Clone, Copy, PartialEq)]
pub enum Os {
    Windows,
    Mac,
    Linux,
}

pub fn os() -> Os {
    if cfg!(windows) {
        Os::Windows
    } else if cfg!(target_os = "macos") {
        Os::Mac
    } else {
        Os::Linux
    }
}

fn home() -> Option<PathBuf> {
    std::env::var_os("HOME").or_else(|| std::env::var_os("USERPROFILE")).map(PathBuf::from)
}

/// Dossiers d'installation de Steam les plus courants.
fn steam_roots() -> Vec<PathBuf> {
    let mut roots = Vec::new();
    match os() {
        Os::Windows => {
            for var in ["ProgramFiles(x86)", "ProgramFiles"] {
                if let Some(p) = std::env::var_os(var) {
                    roots.push(PathBuf::from(p).join("Steam"));
                }
            }
            roots.push(PathBuf::from(r"C:\Program Files (x86)\Steam"));
        }
        Os::Mac => {
            if let Some(h) = home() {
                roots.push(h.join("Library/Application Support/Steam"));
            }
        }
        Os::Linux => {
            if let Some(h) = home() {
                roots.push(h.join(".local/share/Steam"));
                roots.push(h.join(".steam/steam"));
                roots.push(h.join(".var/app/com.valvesoftware.Steam/.local/share/Steam"));
            }
        }
    }
    roots
}

/// Lit les bibliothèques Steam déclarées dans libraryfolders.vdf.
pub fn parse_library_paths(vdf: &str) -> Vec<PathBuf> {
    vdf.lines()
        .filter_map(|line| {
            let line = line.trim();
            if !line.starts_with("\"path\"") {
                return None;
            }
            // "path"   "D:\\SteamLibrary"  ->  ["", "path", "   ", "D:\\\\SteamLibrary", ""]
            line.split('"').nth(3).map(|p| PathBuf::from(p.replace("\\\\", "\\")))
        })
        .collect()
}

fn steam_libraries() -> Vec<PathBuf> {
    let mut libs: Vec<PathBuf> = Vec::new();
    for root in steam_roots().into_iter().filter(|r| r.exists()) {
        libs.push(root.clone());
        if let Ok(vdf) = std::fs::read_to_string(root.join("steamapps/libraryfolders.vdf")) {
            libs.extend(parse_library_paths(&vdf));
        }
    }
    libs.dedup();
    libs
}

/// Dossier Mods de Balatro. Sur Linux, le jeu tourne via Proton :
/// ses fichiers sont dans le préfixe Wine de la bibliothèque Steam.
pub fn mods_dir_for(library: Option<&Path>) -> Option<PathBuf> {
    match os() {
        Os::Windows => std::env::var_os("APPDATA").map(|a| PathBuf::from(a).join("Balatro").join("Mods")),
        Os::Mac => home().map(|h| h.join("Library/Application Support/Balatro/Mods")),
        Os::Linux => library.map(|l| {
            l.join("steamapps/compatdata")
                .join(BALATRO_APP_ID)
                .join("pfx/drive_c/users/steamuser/AppData/Roaming/Balatro/Mods")
        }),
    }
}

pub struct Detected {
    pub game_dir: Option<PathBuf>,
    pub mods_dir: Option<PathBuf>,
}

pub fn detect() -> Detected {
    for lib in steam_libraries() {
        let game = lib.join("steamapps/common/Balatro");
        if game.exists() {
            return Detected { game_dir: Some(game), mods_dir: mods_dir_for(Some(&lib)) };
        }
    }
    Detected { game_dir: None, mods_dir: mods_dir_for(None) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lit_libraryfolders() {
        let vdf = "\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"C:\\\\Program Files (x86)\\\\Steam\"\n\t}\n\t\"1\"\n\t{\n\t\t\"path\"\t\t\"/home/bebou/Jeux\"\n\t}\n}";
        let libs = parse_library_paths(vdf);
        assert_eq!(libs, vec![PathBuf::from(r"C:\Program Files (x86)\Steam"), PathBuf::from("/home/bebou/Jeux")]);
    }
}
