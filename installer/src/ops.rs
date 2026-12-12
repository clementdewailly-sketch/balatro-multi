//! Téléchargements GitHub et opérations d'installation.

use crate::paths::{os, Os, BALATRO_APP_ID};
use serde_json::Value;
use std::fs;
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};

/// Dépôt GitHub du mod. Rempli automatiquement par GitHub Actions lors de la compilation.
pub const MOD_REPO: &str = match option_env!("BMULTI_REPO") {
    Some(r) => r,
    None => "TON_PSEUDO/balatro-multi",
};
const MOD_ASSET: &str = "BalatroMulti.zip";
const MOD_DIR: &str = "BalatroMulti";
const LOVELY_REPO: &str = "ethangreen-dev/lovely-injector";
const SMODS_REPO: &str = "Steamodded/smods";
const SMODS_DIR: &str = "smods";
const MAX_DOWNLOAD: u64 = 200 * 1024 * 1024;

pub type Log<'a> = &'a dyn Fn(String);

// ---------- réseau ----------

fn get(url: &str) -> Result<ureq::Response, String> {
    ureq::get(url)
        .set("User-Agent", "bmulti-installer")
        .call()
        .map_err(|e| match e {
            ureq::Error::Status(404, _) => "introuvable (404)".to_string(),
            ureq::Error::Status(403, _) => "GitHub limite les requêtes, réessaie dans quelques minutes".to_string(),
            other => other.to_string(),
        })
}

fn get_json(url: &str) -> Result<Value, String> {
    let body = get(url)?.into_string().map_err(|e| e.to_string())?;
    serde_json::from_str(&body).map_err(|e| e.to_string())
}

fn download(url: &str, log: Log) -> Result<Vec<u8>, String> {
    log(format!("Téléchargement de {url}"));
    let mut bytes = Vec::new();
    get(url)?.into_reader().take(MAX_DOWNLOAD).read_to_end(&mut bytes).map_err(|e| e.to_string())?;
    Ok(bytes)
}

fn latest_release(repo: &str) -> Result<Value, String> {
    get_json(&format!("https://api.github.com/repos/{repo}/releases/latest"))
}

fn find_asset(release: &Value, pred: impl Fn(&str) -> bool) -> Option<String> {
    release["assets"].as_array()?.iter().find_map(|a| {
        let name = a["name"].as_str()?;
        pred(name).then(|| a["browser_download_url"].as_str().map(String::from)).flatten()
    })
}

/// Dernière version publiée du mod : (version, url du zip).
pub fn latest_mod() -> Result<(String, String), String> {
    let rel = latest_release(MOD_REPO).map_err(|e| format!("dépôt {MOD_REPO} : {e}"))?;
    let tag = rel["tag_name"].as_str().unwrap_or("?").trim_start_matches('v').to_string();
    let url = find_asset(&rel, |n| n == MOD_ASSET).ok_or(format!("{MOD_ASSET} absent de la release {tag}"))?;
    Ok((tag, url))
}

// ---------- archives ----------

/// Extrait un zip dans `dest`, en retirant le premier dossier si `strip` est vrai.
fn extract_zip(bytes: &[u8], dest: &Path, strip: bool) -> Result<(), String> {
    let mut archive = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|e| e.to_string())?;
    for i in 0..archive.len() {
        let mut file = archive.by_index(i).map_err(|e| e.to_string())?;
        let Some(path) = file.enclosed_name() else { continue }; // ignore les chemins dangereux
        let rel: PathBuf = path.components().skip(if strip { 1 } else { 0 }).collect();
        if rel.as_os_str().is_empty() {
            continue;
        }
        let out = dest.join(&rel);
        if file.is_dir() {
            fs::create_dir_all(&out).map_err(|e| e.to_string())?;
            continue;
        }
        if let Some(parent) = out.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let mut data = Vec::new();
        file.read_to_end(&mut data).map_err(|e| e.to_string())?;
        fs::write(&out, data).map_err(|e| format!("{} : {e}", out.display()))?;
        #[cfg(unix)]
        if let Some(mode) = file.unix_mode() {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&out, fs::Permissions::from_mode(mode & 0o777));
        }
    }
    Ok(())
}

fn extract_tar_gz(bytes: &[u8], dest: &Path) -> Result<(), String> {
    let mut archive = tar::Archive::new(flate2::read::GzDecoder::new(Cursor::new(bytes)));
    archive.unpack(dest).map_err(|e| e.to_string())
}

/// Remplace un dossier en extrayant d'abord dans un dossier temporaire :
/// si le téléchargement ou l'extraction échoue, l'ancienne version reste intacte.
fn replace_dir_with_zip(bytes: &[u8], parent: &Path, name: &str, strip: bool) -> Result<(), String> {
    fs::create_dir_all(parent).map_err(|e| format!("{} : {e}", parent.display()))?;
    let tmp = parent.join(format!(".{name}.tmp"));
    let _ = fs::remove_dir_all(&tmp);
    extract_zip(bytes, &tmp, strip)?;
    let target = parent.join(name);
    if target.exists() {
        fs::remove_dir_all(&target).map_err(|e| format!("impossible de retirer l'ancienne version : {e}"))?;
    }
    fs::rename(&tmp, &target).map_err(|e| e.to_string())
}

#[cfg(unix)]
fn make_executable(path: &Path) {
    use std::os::unix::fs::PermissionsExt;
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o755));
}
#[cfg(not(unix))]
fn make_executable(_: &Path) {}

// ---------- état ----------

pub fn lovely_installed(game: &Path) -> bool {
    match os() {
        Os::Mac => game.join("liblovely.dylib").exists(),
        _ => LOVELY_DLLS.iter().any(|d| game.join(d).exists()),
    }
}

/// Lovely 0.10+ s'appelle winmm.dll, les versions d'avant version.dll.
const LOVELY_DLLS: [&str; 2] = ["winmm.dll", "version.dll"];

/// Option de lancement Steam à mettre sur Linux (Proton), selon la dll installée.
pub fn linux_launch_option(game: &Path) -> String {
    let dll = if game.join("version.dll").exists() && !game.join("winmm.dll").exists() { "version" } else { "winmm" };
    format!("WINEDLLOVERRIDES=\"{dll}=n,b\" %command%")
}

/// Dossier de Steamodded, quel que soit son nom (smods, smods-main, Steamodded...).
pub fn smods_dir(mods: &Path) -> Option<PathBuf> {
    fs::read_dir(mods).ok()?.flatten().map(|e| e.path()).find(|p| {
        let n = p.file_name().and_then(|n| n.to_str()).unwrap_or("").to_lowercase();
        p.is_dir() && !n.starts_with('.') && (n.starts_with("smods") || n.contains("steamodded"))
    })
}

pub fn mod_version(mods: &Path) -> Option<String> {
    let text = fs::read_to_string(mods.join(MOD_DIR).join("BalatroMulti.json")).ok()?;
    let v: Value = serde_json::from_str(&text).ok()?;
    v["version"].as_str().map(String::from)
}

// ---------- installations ----------

pub fn install_lovely(game: &Path, log: Log) -> Result<(), String> {
    if !game.exists() {
        return Err(format!("dossier du jeu introuvable : {}", game.display()));
    }
    let rel = latest_release(LOVELY_REPO).map_err(|e| format!("Lovely : {e}"))?;
    log(format!("Lovely {}", rel["tag_name"].as_str().unwrap_or("?")));
    if os() == Os::Mac {
        let arch = if cfg!(target_arch = "aarch64") { "aarch64" } else { "x86_64" };
        let url = find_asset(&rel, |n| n.contains(arch) && n.contains("apple") && n.ends_with(".tar.gz"))
            .ok_or("archive Lovely pour Mac introuvable")?;
        extract_tar_gz(&download(&url, log)?, game)?;
        make_executable(&game.join("run_lovely_macos.sh"));
    } else {
        // Windows, et Linux via Proton (c'est la version Windows du jeu qui tourne).
        let url = find_asset(&rel, |n| n.contains("windows") && n.ends_with(".zip"))
            .ok_or("archive Lovely pour Windows introuvable")?;
        let bytes = download(&url, log)?;
        let mut archive = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|e| e.to_string())?;
        let name = LOVELY_DLLS
            .iter()
            .find(|n| archive.index_for_name(n).is_some())
            .ok_or("aucune dll dans l'archive Lovely")?;
        let mut data = Vec::new();
        archive.by_name(name).map_err(|e| e.to_string())?.read_to_end(&mut data).map_err(|e| e.to_string())?;
        // On retire l'ancienne dll pour ne jamais charger Lovely deux fois.
        for old in LOVELY_DLLS.iter().filter(|d| *d != name) {
            let _ = fs::remove_file(game.join(old));
        }
        fs::write(game.join(name), data).map_err(|e| format!("écriture de {name} : {e}"))?;
    }
    log("Lovely installé ✔".into());
    Ok(())
}

pub fn install_steamodded(mods: &Path, log: Log) -> Result<(), String> {
    // Dernière release si elle existe, sinon la branche principale.
    let url = match latest_release(SMODS_REPO) {
        Ok(rel) => {
            log(format!("Steamodded {}", rel["tag_name"].as_str().unwrap_or("?")));
            rel["zipball_url"].as_str().ok_or("release Steamodded invalide")?.to_string()
        }
        Err(_) => {
            log("Steamodded : pas de release, on prend la branche principale".into());
            format!("https://api.github.com/repos/{SMODS_REPO}/zipball")
        }
    };
    let bytes = download(&url, log)?;
    if let Some(old) = smods_dir(mods) {
        if old.file_name().map(|n| n != SMODS_DIR).unwrap_or(false) {
            fs::remove_dir_all(&old).map_err(|e| e.to_string())?;
        }
    }
    replace_dir_with_zip(&bytes, mods, SMODS_DIR, true)?;
    log("Steamodded installé ✔".into());
    Ok(())
}

pub fn install_mod(mods: &Path, log: Log) -> Result<(), String> {
    let (version, url) = latest_mod()?;
    log(format!("Balatro Multi {version}"));
    let bytes = download(&url, log)?;
    replace_dir_with_zip(&bytes, mods, MOD_DIR, true)?;
    for bin in ["bmulti-server-linux", "bmulti-server-macos"] {
        make_executable(&mods.join(MOD_DIR).join("bin").join(bin));
    }
    log(format!("Balatro Multi {version} installé ✔"));
    Ok(())
}

pub fn uninstall(mods: &Path, game: &Path, prereqs: bool, log: Log) -> Result<(), String> {
    let dir = mods.join(MOD_DIR);
    if dir.exists() {
        fs::remove_dir_all(&dir).map_err(|e| e.to_string())?;
        log("Balatro Multi désinstallé ✔".into());
    } else {
        log("Balatro Multi n'était pas installé".into());
    }
    if prereqs {
        if let Some(s) = smods_dir(mods) {
            fs::remove_dir_all(&s).map_err(|e| e.to_string())?;
            log("Steamodded désinstallé ✔".into());
        }
        let files: &[&str] = match os() {
            Os::Mac => &["liblovely.dylib", "run_lovely_macos.sh"],
            _ => &LOVELY_DLLS,
        };
        for f in files {
            let _ = fs::remove_file(game.join(f));
        }
        log("Lovely désinstallé ✔".into());
    }
    Ok(())
}

pub fn play(game: &Path) -> Result<(), String> {
    use std::process::Command;
    let url = format!("steam://rungameid/{BALATRO_APP_ID}");
    let res = match os() {
        // Sur Mac, Lovely doit lancer le jeu lui-même.
        Os::Mac if lovely_installed(game) => Command::new("sh").arg("run_lovely_macos.sh").current_dir(game).spawn(),
        Os::Mac => Command::new("open").arg(&url).spawn(),
        Os::Windows => Command::new("explorer").arg(&url).spawn(),
        Os::Linux => Command::new("xdg-open").arg(&url).spawn(),
    };
    res.map(|_| ()).map_err(|e| format!("impossible de lancer le jeu : {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn make_zip(entries: &[(&str, &str)]) -> Vec<u8> {
        let mut w = zip::ZipWriter::new(Cursor::new(Vec::new()));
        let opts = zip::write::SimpleFileOptions::default();
        for (name, content) in entries {
            w.start_file(*name, opts).unwrap();
            w.write_all(content.as_bytes()).unwrap();
        }
        w.finish().unwrap().into_inner()
    }

    #[test]
    fn remplace_le_mod_et_garde_l_ancien_si_echec() {
        let tmp = std::env::temp_dir().join(format!("bmulti-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        let mods = tmp.join("Mods");

        let v1 = make_zip(&[("BalatroMulti/BalatroMulti.json", r#"{"version":"0.1.0"}"#), ("BalatroMulti/old.lua", "x")]);
        replace_dir_with_zip(&v1, &mods, MOD_DIR, true).unwrap();
        assert_eq!(mod_version(&mods).as_deref(), Some("0.1.0"));

        // Un zip corrompu ne doit pas toucher la version installée.
        assert!(replace_dir_with_zip(b"pas un zip", &mods, MOD_DIR, true).is_err());
        assert_eq!(mod_version(&mods).as_deref(), Some("0.1.0"));

        let v2 = make_zip(&[("BalatroMulti/BalatroMulti.json", r#"{"version":"0.2.0"}"#), ("BalatroMulti/bin/bmulti-server-linux", "bin")]);
        replace_dir_with_zip(&v2, &mods, MOD_DIR, true).unwrap();
        assert_eq!(mod_version(&mods).as_deref(), Some("0.2.0"));
        assert!(!mods.join("BalatroMulti/old.lua").exists(), "les anciens fichiers doivent disparaître");

        // Steamodded : zip GitHub avec un dossier racine au nom variable.
        let sm = make_zip(&[("Steamodded-smods-abc123/src/core.lua", "--")]);
        replace_dir_with_zip(&sm, &mods, SMODS_DIR, true).unwrap();
        assert!(mods.join("smods/src/core.lua").exists());
        assert_eq!(smods_dir(&mods), Some(mods.join("smods")));

        let game = tmp.join("Balatro");
        fs::create_dir_all(&game).unwrap();
        fs::write(game.join("winmm.dll"), "dll").unwrap();
        assert!(lovely_installed(&game) || os() == Os::Mac);
        assert!(linux_launch_option(&game).contains("winmm=n,b"));
        uninstall(&mods, &game, true, &|_| {}).unwrap();
        assert!(mod_version(&mods).is_none() && smods_dir(&mods).is_none());
        assert!(!game.join("winmm.dll").exists() || os() == Os::Mac);
        let _ = fs::remove_dir_all(&tmp);
    }
}
