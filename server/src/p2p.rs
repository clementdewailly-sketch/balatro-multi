//! Connexion pair-à-pair par code de salon (comme Lumen TeX avec Hyperswarm).
//!
//! L'hôte reçoit un code de 16 caractères. La clé iroh de l'hôte est dérivée de ce code :
//! un ami qui connaît le code retrouve donc l'hôte sans IP ni port. iroh perce les box
//! (connexion directe) et passe sinon par des relais publics sur le port 443.
//! Le jeu, lui, parle toujours en TCP à 127.0.0.1 : ce module fait le pont.

use iroh::endpoint::{presets, Builder, RelayMode};
use iroh::{Endpoint, EndpointAddr, SecretKey};
use rand::Rng;
use sha2::{Digest, Sha256};
use std::net::SocketAddr;
use std::time::Duration;
use tokio::io::{AsyncRead, AsyncWrite, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

pub const ALPN: &[u8] = b"balatro-multi/salon/1";
const ALPHABET: &[u8] = b"23456789ABCDEFGHJKMNPQRSTUVWXYZ";
const CODE_LEN: usize = 16;

pub fn new_code() -> String {
    let mut rng = rand::rng();
    (0..CODE_LEN).map(|_| ALPHABET[rng.random_range(0..ALPHABET.len())] as char).collect()
}

/// Accepte "ABCD-EFGH-…", minuscules et espaces. Renvoie None si ce n'est pas un code valide.
pub fn normalize(input: &str) -> Option<String> {
    let code: String = input.to_uppercase().chars().filter(|c| c.is_ascii_alphanumeric()).collect();
    (code.len() == CODE_LEN && code.bytes().all(|b| ALPHABET.contains(&b))).then_some(code)
}

/// "ABCD-EFGH-JKLM-NPQR" : plus facile à lire et à dicter.
pub fn pretty(code: &str) -> String {
    code.as_bytes().chunks(4).map(|c| String::from_utf8_lossy(c).into_owned()).collect::<Vec<_>>().join("-")
}

fn key_for(code: &str) -> SecretKey {
    let hash = Sha256::digest(format!("balatro-multi/salon/v1:{code}").as_bytes());
    let mut bytes = [0u8; 32];
    bytes.copy_from_slice(&hash);
    SecretKey::from_bytes(&bytes)
}

/// En test, pas de relais ni d'annuaire : tout passe en local.
fn builder(test: bool) -> Builder {
    if test {
        Endpoint::builder(presets::Minimal).relay_mode(RelayMode::Disabled)
    } else {
        Endpoint::builder(presets::N0)
    }
}

/// Recopie les octets dans les deux sens jusqu'à ce qu'un côté ferme.
async fn pipe<R1, W1, R2, W2>(mut a_read: R1, mut a_write: W1, mut b_read: R2, mut b_write: W2)
where
    R1: AsyncRead + Unpin,
    W1: AsyncWrite + Unpin,
    R2: AsyncRead + Unpin,
    W2: AsyncWrite + Unpin,
{
    tokio::select! {
        _ = tokio::io::copy(&mut a_read, &mut b_write) => {}
        _ = tokio::io::copy(&mut b_read, &mut a_write) => {}
    }
    let _ = b_write.shutdown().await;
    let _ = a_write.shutdown().await;
}

/// Côté hôte : ouvre le salon et relaie chaque ami vers le serveur local.
/// `ready` est appelé quand le salon est joignable (ou avec l'erreur).
pub async fn host(code: String, local_port: u16, test: bool, ready: impl Fn(Result<String, String>) + Send + 'static) {
    let mut b = builder(test).secret_key(key_for(&code)).alpns(vec![ALPN.to_vec()]);
    if test {
        b = b.bind_addr("127.0.0.1:0").expect("adresse de test");
    }
    let ep = match b.bind().await {
        Ok(ep) => ep,
        Err(e) => return ready(Err(format!("réseau pair-à-pair indisponible ({e})"))),
    };
    if test {
        // Les tests ont besoin du port local pour se connecter sans annuaire.
        ready(Ok(format!("test {}", ep.bound_sockets().first().map(|a| a.to_string()).unwrap_or_default())));
    } else if tokio::time::timeout(Duration::from_secs(20), ep.online()).await.is_err() {
        ready(Err("le réseau pair-à-pair ne répond pas (pare-feu ou connexion coupée ?)".into()));
        // On continue d'essayer : si le réseau revient, le salon s'ouvre quand même.
        let ep2 = ep.clone();
        tokio::spawn(async move {
            ep2.online().await;
            ready(Ok("online".into()));
        });
    } else {
        ready(Ok("online".into()));
    }

    while let Some(incoming) = ep.accept().await {
        tokio::spawn(async move {
            let Ok(conn) = incoming.await else { return };
            let Ok((send, recv)) = conn.accept_bi().await else { return };
            let Ok(tcp) = TcpStream::connect(("127.0.0.1", local_port)).await else { return };
            let (tcp_read, tcp_write) = tcp.into_split();
            pipe(recv, send, tcp_read, tcp_write).await;
            conn.close(0u32.into(), b"fin");
        });
    }
}

/// Côté ami : écoute sur 127.0.0.1:`listen_port` et relaie le jeu vers l'hôte du salon.
/// S'arrête quand le jeu se déconnecte.
pub async fn join(code: String, listen_port: u16, direct: Option<SocketAddr>) {
    let listener = match TcpListener::bind(("127.0.0.1", listen_port)).await {
        Ok(l) => l,
        Err(e) => {
            eprintln!("Port local {listen_port} indisponible : {e}");
            std::process::exit(1);
        }
    };
    println!("Connexion au salon {} ...", pretty(&code));
    let ep = match builder(direct.is_some()).bind().await {
        Ok(ep) => ep,
        Err(e) => {
            eprintln!("Réseau pair-à-pair indisponible : {e}");
            std::process::exit(1);
        }
    };
    let host_id = key_for(&code).public();
    let addr = match direct {
        Some(a) => EndpointAddr::new(host_id).with_ip_addr(a),
        None => EndpointAddr::from(host_id),
    };

    // Le jeu se connecte une seule fois ; sans lui pendant 2 minutes, on s'arrête.
    let accepted = tokio::time::timeout(Duration::from_secs(120), listener.accept()).await;
    let Ok(Ok((mut game, _))) = accepted else { std::process::exit(0) };

    let conn = match tokio::time::timeout(Duration::from_secs(30), ep.connect(addr, ALPN)).await {
        Ok(Ok(conn)) => conn,
        _ => {
            let msg = r#"{"type":"error","fatal":true,"message":"Salon introuvable : vérifie le code, et que l'hôte est bien dans son lobby."}"#;
            let _ = game.write_all(format!("{msg}\n").as_bytes()).await;
            let _ = game.shutdown().await;
            tokio::time::sleep(Duration::from_millis(300)).await;
            std::process::exit(0);
        }
    };
    let Ok((send, recv)) = conn.open_bi().await else { std::process::exit(0) };
    println!("Connecté au salon !");
    let (game_read, game_write) = game.into_split();
    pipe(game_read, game_write, recv, send).await;
    conn.close(0u32.into(), b"fin");
    ep.close().await;
    std::process::exit(0);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codes() {
        let c = new_code();
        assert_eq!(c.len(), 16);
        assert_eq!(normalize(&pretty(&c).to_lowercase()), Some(c.clone()));
        assert_eq!(normalize(" abcd-efgh-jkmn-pqrs "), Some("ABCDEFGHJKMNPQRS".into()));
        assert_eq!(normalize("ABCD-EFGH-JKMN-PQR0"), None, "0 n'est pas dans l'alphabet");
        assert_eq!(normalize("192.168.1.10:7777"), None);
        assert_eq!(key_for(&c).public(), key_for(&c).public(), "même code, même hôte");
    }
}
