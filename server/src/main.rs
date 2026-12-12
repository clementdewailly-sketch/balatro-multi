//! Serveur du mod multijoueur Balatro Multi.
//! Protocole : un objet JSON par ligne, dans les deux sens, sur TCP.

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use igd_next::aio::tokio::{search_gateway, Tokio};
use igd_next::aio::Gateway;
use igd_next::{PortMappingProtocol, SearchOptions};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::net::{IpAddr, SocketAddr, UdpSocket};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc::{unbounded_channel, UnboundedSender};

/// Affiche une ligne de log sans jamais planter (console fermée, etc.).
macro_rules! log {
    ($($t:tt)*) => {{
        use std::io::Write;
        let _ = writeln!(std::io::stdout(), $($t)*);
    }};
}

const VERSION: &str = "0.3.1";
const MAX_PLAYERS: usize = 8;
const MAX_TEAMS: u8 = 4;
const MAX_LINE: usize = 16 * 1024;

/// Decks de base autorisés (clés internes de Balatro).
const DECKS: &[&str] = &[
    "b_red", "b_blue", "b_yellow", "b_green", "b_black", "b_magic", "b_nebula", "b_ghost",
    "b_abandoned", "b_checkered", "b_zodiac", "b_painted", "b_anaglyph", "b_plasma", "b_erratic",
];
/// Difficultés : multiplicateur des blinds appliqué par le mod.
const DIFFICULTIES: &[&str] = &["facile", "normal", "exponentiel", "factoriel", "cauchemar"];

fn clip(s: &str, n: usize) -> String {
    s.chars().filter(|c| !c.is_control()).take(n).collect()
}

/// Ce que fait un joueur en ce moment, envoyé par son jeu plusieurs fois par seconde.
#[derive(Serialize, Deserialize, Clone, Default, Debug)]
#[serde(default)]
struct Live {
    ante: u32,
    phase: String,
    blind: String,
    chips: f64,
    target: f64,
    hands: i32,
    discards: i32,
    dollars: f64,
    /// Ante du Boss que le joueur attend (0 s'il n'attend pas).
    waiting: u32,
}

impl Live {
    fn sanitize(mut self) -> Self {
        self.phase = clip(&self.phase, 24);
        self.blind = clip(&self.blind, 32);
        for v in [&mut self.chips, &mut self.target, &mut self.dollars] {
            if !v.is_finite() {
                *v = 0.0;
            }
        }
        self
    }
}

#[derive(Clone, Copy, PartialEq, Serialize, Deserialize, Debug)]
#[serde(rename_all = "lowercase")]
enum Mode {
    Ffa,
    Teams,
}

#[derive(Clone, Copy, PartialEq, Serialize, Debug)]
#[serde(rename_all = "snake_case")]
enum Phase {
    Lobby,
    InGame,
}

/// Messages envoyés par le jeu au serveur.
#[derive(Deserialize, Debug)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ClientMsg {
    Hello { name: String, version: String },
    SetReady { ready: bool },
    SetTeam { team: u8 },
    SetDeck { deck: String },
    SetMode { mode: Mode },
    SetLives { lives: i32 },
    SetDifficulty { difficulty: String },
    SetSync { sync: bool },
    Start,
    BossResult { ante: u32, score: f64 },
    BossReady { ante: u32 },
    Live { live: Live },
    GameOver,
    Ping,
}

struct Player {
    id: u32,
    name: String,
    team: u8,
    deck: String,
    ready: bool,
    lives: i32,
    alive: bool,
    ante: u32,
    last_score: f64,
    live: Live,
    tx: UnboundedSender<String>,
}

struct Server {
    players: BTreeMap<u32, Player>,
    host: Option<u32>,
    next_id: u32,
    mode: Mode,
    lives: i32,
    difficulty: String,
    /// Tout le monde s'attend avant chaque Boss.
    sync_boss: bool,
    phase: Phase,
    /// ante -> joueurs arrivés devant le Boss
    boss_ready: BTreeMap<u32, HashSet<u32>>,
    boss_released: HashSet<u32>,
    /// ante -> (joueur -> score du boss)
    results: BTreeMap<u32, HashMap<u32, f64>>,
    team_lives: BTreeMap<u8, i32>,
    started_units: usize,
    allow_solo: bool,
    /// Adresse Internet à partager, quand elle est prête.
    public_addr: Option<String>,
    tunnel: bool,
    /// État de l'accès Internet : searching | upnp | tunnel | failed | off
    net_state: String,
    /// Explication lisible de l'état (pourquoi ça échoue, par exemple).
    net_detail: String,
}

/// Identifiant d'une "unité" qui gagne ou perd des vies :
/// un joueur en chacun pour soi, une équipe en mode équipe.
type Unit = u32;

impl Server {
    fn new(allow_solo: bool) -> Self {
        Server {
            players: BTreeMap::new(),
            host: None,
            next_id: 1,
            mode: Mode::Ffa,
            lives: 4,
            difficulty: "normal".into(),
            sync_boss: true,
            phase: Phase::Lobby,
            boss_ready: BTreeMap::new(),
            boss_released: HashSet::new(),
            results: BTreeMap::new(),
            team_lives: BTreeMap::new(),
            started_units: 0,
            allow_solo,
            public_addr: None,
            tunnel: false,
            net_state: "off".into(),
            net_detail: String::new(),
        }
    }

    // ---------- envoi ----------

    fn send_to(&self, id: u32, msg: &Value) {
        if let Some(p) = self.players.get(&id) {
            let _ = p.tx.send(msg.to_string());
        }
    }

    fn broadcast(&self, msg: &Value) {
        let line = msg.to_string();
        for p in self.players.values() {
            let _ = p.tx.send(line.clone());
        }
    }

    fn event(&self, kind: &str, text: String) {
        log!("[partie] {text}");
        self.broadcast(&json!({"type": "event", "kind": kind, "text": text}));
    }

    fn state(&self) -> Value {
        let players: Vec<Value> = self
            .players
            .values()
            .map(|p| {
                let lives = match self.mode {
                    Mode::Ffa => p.lives,
                    Mode::Teams => *self.team_lives.get(&p.team).unwrap_or(&p.lives),
                };
                json!({
                    "id": p.id, "name": p.name, "team": p.team, "deck": p.deck, "ready": p.ready,
                    "lives": lives, "alive": p.alive, "ante": p.ante, "last_score": p.last_score,
                    "live": p.live,
                })
            })
            .collect();
        let teams: Vec<Value> = self
            .team_lives
            .iter()
            .map(|(t, l)| json!({"team": t, "lives": l, "alive": self.team_alive(*t)}))
            .collect();
        json!({
            "type": "state",
            "phase": self.phase,
            "mode": self.mode,
            "lives": self.lives,
            "difficulty": self.difficulty,
            "sync_boss": self.sync_boss,
            "host": self.host,
            "public_addr": self.public_addr,
            "tunnel": self.tunnel,
            "net_state": self.net_state,
            "net_detail": self.net_detail,
            "players": players,
            "teams": teams,
        })
    }

    fn sync(&self) {
        self.broadcast(&self.state());
    }

    // ---------- outils ----------

    fn name_of(&self, id: u32) -> String {
        self.players.get(&id).map(|p| p.name.clone()).unwrap_or_else(|| "?".into())
    }

    fn team_alive(&self, team: u8) -> bool {
        *self.team_lives.get(&team).unwrap_or(&0) > 0
            && self.players.values().any(|p| p.team == team && p.alive)
    }

    fn unit_of(&self, p: &Player) -> Unit {
        match self.mode {
            Mode::Ffa => p.id,
            Mode::Teams => p.team as u32,
        }
    }

    fn alive_units(&self) -> Vec<Unit> {
        let mut units: Vec<Unit> = self
            .players
            .values()
            .filter(|p| p.alive)
            .map(|p| self.unit_of(p))
            .collect();
        units.sort();
        units.dedup();
        units
    }

    fn unit_label(&self, unit: Unit) -> String {
        match self.mode {
            Mode::Ffa => self.name_of(unit),
            Mode::Teams => format!("L'équipe {}", team_name(unit as u8)),
        }
    }

    fn smallest_team(&self) -> u8 {
        let mut counts = [0usize; MAX_TEAMS as usize];
        for p in self.players.values() {
            counts[(p.team - 1) as usize] += 1;
        }
        // On remplit d'abord les équipes 1 et 2.
        if counts[0] <= counts[1] { 1 } else { 2 }
    }

    // ---------- connexions ----------

    fn join(&mut self, name: &str, tx: UnboundedSender<String>) -> Result<u32, String> {
        if self.phase == Phase::InGame {
            return Err("Une partie est déjà en cours.".into());
        }
        if self.players.len() >= MAX_PLAYERS {
            return Err("Le lobby est plein (8 joueurs max).".into());
        }
        let id = self.next_id;
        self.next_id += 1;
        let mut clean: String = name.trim().chars().filter(|c| !c.is_control()).take(16).collect();
        if clean.is_empty() {
            clean = format!("Joueur {id}");
        }
        let team = self.smallest_team();
        self.players.insert(
            id,
            Player {
                id, name: clean.clone(), team, deck: "b_red".into(), ready: false,
                lives: 0, alive: false, ante: 0, last_score: 0.0, live: Live::default(), tx,
            },
        );
        if self.host.is_none() {
            self.host = Some(id);
        }
        log!("[lobby] {clean} a rejoint (id {id})");
        self.send_to(id, &json!({"type": "welcome", "id": id, "version": VERSION}));
        self.event("info", format!("{clean} a rejoint le lobby"));
        self.sync();
        Ok(id)
    }

    fn leave(&mut self, id: u32) {
        let Some(p) = self.players.remove(&id) else { return };
        log!("[lobby] {} est parti", p.name);
        if self.host == Some(id) {
            self.host = self.players.keys().next().copied();
            if let Some(h) = self.host {
                self.event("info", format!("{} est maintenant l'hôte", self.name_of(h)));
            }
        }
        if self.phase == Phase::InGame {
            self.event("eliminated", format!("{} s'est déconnecté", p.name));
            self.after_change();
        } else {
            self.event("info", format!("{} a quitté le lobby", p.name));
        }
        self.sync();
    }

    // ---------- messages ----------

    fn handle(&mut self, id: u32, msg: ClientMsg) {
        let is_host = self.host == Some(id);
        let err = |s: &Server, m: &str| s.send_to(id, &json!({"type": "error", "message": m}));
        match msg {
            ClientMsg::Hello { .. } | ClientMsg::Ping => {}
            ClientMsg::SetReady { ready } => {
                if self.phase == Phase::Lobby {
                    if let Some(p) = self.players.get_mut(&id) {
                        p.ready = ready;
                    }
                    self.sync();
                }
            }
            ClientMsg::SetTeam { team } => {
                if self.phase == Phase::Lobby && (1..=MAX_TEAMS).contains(&team) {
                    if let Some(p) = self.players.get_mut(&id) {
                        p.team = team;
                        p.ready = false;
                    }
                    self.sync();
                }
            }
            ClientMsg::SetDeck { deck } => {
                if self.phase == Phase::Lobby && DECKS.contains(&deck.as_str()) {
                    if let Some(p) = self.players.get_mut(&id) {
                        p.deck = deck;
                        p.ready = false;
                    }
                    self.sync();
                }
            }
            ClientMsg::SetMode { mode } => {
                if !is_host || self.phase != Phase::Lobby {
                    return err(self, "Seul l'hôte peut changer le mode.");
                }
                self.mode = mode;
                if mode == Mode::Teams {
                    // Répartition automatique en deux équipes équilibrées.
                    for (i, p) in self.players.values_mut().enumerate() {
                        p.team = if i % 2 == 0 { 1 } else { 2 };
                    }
                }
                self.settings_changed();
            }
            ClientMsg::SetLives { lives } => {
                if !is_host || self.phase != Phase::Lobby {
                    return err(self, "Seul l'hôte peut changer les vies.");
                }
                self.lives = lives.clamp(1, 9);
                self.settings_changed();
            }
            ClientMsg::SetDifficulty { difficulty } => {
                if !is_host || self.phase != Phase::Lobby {
                    return err(self, "Seul l'hôte peut changer la difficulté.");
                }
                if DIFFICULTIES.contains(&difficulty.as_str()) {
                    self.difficulty = difficulty;
                    self.settings_changed();
                }
            }
            ClientMsg::SetSync { sync } => {
                if !is_host || self.phase != Phase::Lobby {
                    return err(self, "Seul l'hôte peut changer la synchronisation.");
                }
                self.sync_boss = sync;
                self.settings_changed();
            }
            ClientMsg::Start => {
                if !is_host {
                    return err(self, "Seul l'hôte peut lancer la partie.");
                }
                if let Err(m) = self.start() {
                    err(self, &m);
                }
            }
            ClientMsg::BossResult { ante, score } => {
                if self.phase != Phase::InGame {
                    return;
                }
                let score = if score.is_finite() { score.max(0.0) } else { f64::MAX };
                if let Some(p) = self.players.get_mut(&id) {
                    if !p.alive {
                        return;
                    }
                    p.ante = p.ante.max(ante + 1);
                    p.last_score = score;
                }
                self.results.entry(ante).or_default().insert(id, score);
                self.after_change();
                self.sync();
            }
            ClientMsg::BossReady { ante } => {
                if self.phase != Phase::InGame || !self.players.get(&id).map(|p| p.alive).unwrap_or(false) {
                    return;
                }
                if !self.sync_boss || self.boss_released.contains(&ante) {
                    return self.send_to(id, &json!({"type": "boss_go", "ante": ante}));
                }
                self.boss_ready.entry(ante).or_default().insert(id);
                self.check_boss_barriers();
            }
            ClientMsg::Live { live } => {
                if self.phase != Phase::InGame {
                    return;
                }
                if let Some(p) = self.players.get_mut(&id) {
                    p.live = live.sanitize();
                    let msg = json!({"type": "live", "id": id, "live": p.live});
                    self.broadcast(&msg);
                }
            }
            ClientMsg::GameOver => {
                if self.phase != Phase::InGame {
                    return;
                }
                let was_alive = self.players.get(&id).map(|p| p.alive).unwrap_or(false);
                if !was_alive {
                    return;
                }
                if let Some(p) = self.players.get_mut(&id) {
                    p.alive = false;
                }
                let name = self.name_of(id);
                match self.mode {
                    Mode::Ffa => self.event("eliminated", format!("{name} a perdu sa partie et est éliminé")),
                    Mode::Teams => {
                        self.event("eliminated", format!("{name} a perdu sa partie"));
                        let team = self.players[&id].team;
                        if !self.team_alive(team) {
                            self.team_lives.insert(team, 0);
                            self.event("eliminated", format!("L'équipe {} est éliminée", team_name(team)));
                        }
                    }
                }
                self.after_change();
                self.sync();
            }
        }
    }

    fn start(&mut self) -> Result<(), String> {
        if self.phase != Phase::Lobby {
            return Err("La partie est déjà lancée.".into());
        }
        let min = if self.allow_solo { 1 } else { 2 };
        if self.players.len() < min {
            return Err("Il faut au moins 2 joueurs.".into());
        }
        if self.players.values().any(|p| !p.ready) {
            return Err("Tout le monde n'est pas prêt.".into());
        }
        if self.mode == Mode::Teams && !self.allow_solo {
            let first = self.players.values().next().unwrap().team;
            if self.players.values().all(|p| p.team == first) {
                return Err("Il faut au moins 2 équipes différentes.".into());
            }
        }
        self.team_lives.clear();
        self.results.clear();
        self.boss_ready.clear();
        self.boss_released.clear();
        let lives = self.lives;
        for p in self.players.values_mut() {
            p.lives = lives;
            p.alive = true;
            p.ante = 1;
            p.last_score = 0.0;
            p.live = Live::default();
        }
        if self.mode == Mode::Teams {
            let teams: Vec<u8> = self.players.values().map(|p| p.team).collect();
            for t in teams {
                self.team_lives.insert(t, lives);
            }
        }
        self.started_units = self.alive_units().len();
        self.phase = Phase::InGame;
        let seed = make_seed();
        log!("[partie] lancement, seed {seed}, mode {:?}", self.mode);
        self.broadcast(&json!({
            "type": "start", "seed": seed, "mode": self.mode, "lives": lives,
            "difficulty": self.difficulty, "sync_boss": self.sync_boss,
        }));
        self.sync();
        Ok(())
    }

    /// Un réglage de l'hôte a changé : chacun doit revalider "prêt".
    fn settings_changed(&mut self) {
        for p in self.players.values_mut() {
            p.ready = false;
        }
        self.sync();
    }

    /// Appelé après chaque résultat, défaite ou déconnexion.
    fn after_change(&mut self) {
        self.resolve_antes();
        self.check_boss_barriers();
        self.check_winner();
    }

    /// Le Boss d'une ante démarre quand tous les joueurs encore en vie sont arrivés devant.
    fn check_boss_barriers(&mut self) {
        if self.phase != Phase::InGame {
            return;
        }
        let alive: Vec<u32> = self.players.values().filter(|p| p.alive).map(|p| p.id).collect();
        let ready: Vec<u32> = self
            .boss_ready
            .iter()
            .filter(|(_, arrived)| alive.iter().all(|id| arrived.contains(id)))
            .map(|(ante, _)| *ante)
            .collect();
        for ante in ready {
            self.boss_ready.remove(&ante);
            self.boss_released.insert(ante);
            log!("[partie] tout le monde est prêt pour le Boss de l'ante {ante}");
            self.broadcast(&json!({"type": "boss_go", "ante": ante}));
        }
    }

    /// Compare les scores des boss, ante par ante, dès que tous les joueurs encore en vie ont joué.
    fn resolve_antes(&mut self) {
        while let Some((&ante, _)) = self.results.iter().next() {
            let required: Vec<u32> = self.players.values().filter(|p| p.alive).map(|p| p.id).collect();
            let scores = &self.results[&ante];
            if required.iter().any(|id| !scores.contains_key(id)) {
                return; // on attend les retardataires
            }
            let scores = self.results.remove(&ante).unwrap();

            // Score de chaque unité (joueur, ou moyenne de l'équipe).
            let mut unit_scores: BTreeMap<Unit, (f64, u32)> = BTreeMap::new();
            for id in &required {
                let unit = self.unit_of(&self.players[id]);
                let e = unit_scores.entry(unit).or_insert((0.0, 0));
                e.0 += scores[id];
                e.1 += 1;
            }
            if unit_scores.len() < 2 {
                continue;
            }
            let avg: Vec<(Unit, f64)> = unit_scores.iter().map(|(u, (s, n))| (*u, s / *n as f64)).collect();
            let min = avg.iter().map(|(_, s)| *s).fold(f64::INFINITY, f64::min);
            let losers: Vec<Unit> = avg.iter().filter(|(_, s)| *s == min).map(|(u, _)| *u).collect();
            if losers.len() == avg.len() {
                self.event("info", format!("Ante {ante} : égalité parfaite, personne ne perd de vie"));
                continue;
            }
            for unit in losers {
                self.lose_life(unit, ante);
            }
        }
    }

    fn lose_life(&mut self, unit: Unit, ante: u32) {
        let label = self.unit_label(unit);
        let left = match self.mode {
            Mode::Ffa => {
                let p = self.players.get_mut(&unit).unwrap();
                p.lives -= 1;
                p.lives
            }
            Mode::Teams => {
                let l = self.team_lives.entry(unit as u8).or_insert(1);
                *l -= 1;
                *l
            }
        };
        self.event("life_lost", format!("{label} a le plus petit score de l'ante {ante} et perd une vie ({left} restante(s))"));
        if left <= 0 {
            let mut out = Vec::new();
            for p in self.players.values_mut() {
                let hit = match self.mode {
                    Mode::Ffa => p.id == unit,
                    Mode::Teams => p.team as u32 == unit,
                };
                if hit && p.alive {
                    p.alive = false;
                    out.push(p.id);
                }
            }
            for id in out {
                self.send_to(id, &json!({"type": "eliminated"}));
            }
            self.event("eliminated", format!("{label} n'a plus de vies : éliminé !"));
        }
    }

    fn check_winner(&mut self) {
        if self.phase != Phase::InGame {
            return;
        }
        let alive = self.alive_units();
        let over = if self.started_units >= 2 { alive.len() <= 1 } else { alive.is_empty() };
        if !over {
            return;
        }
        let text = match alive.first() {
            Some(&u) => match self.mode {
                Mode::Ffa => format!("{} remporte la partie !", self.name_of(u)),
                Mode::Teams => format!("L'équipe {} remporte la partie !", team_name(u as u8)),
            },
            None if self.started_units < 2 => "Partie de test terminée.".to_string(),
            None => "Personne ne survit... égalité !".to_string(),
        };
        log!("[partie] fin : {text}");
        let winner_id = if self.mode == Mode::Ffa { alive.first().copied() } else { None };
        let winner_team = if self.mode == Mode::Teams { alive.first().copied() } else { None };
        self.broadcast(&json!({"type": "game_end", "text": text, "winner_id": winner_id, "winner_team": winner_team}));
        self.phase = Phase::Lobby;
        self.results.clear();
        self.boss_ready.clear();
        self.boss_released.clear();
        for p in self.players.values_mut() {
            p.ready = false;
        }
    }
}

fn team_name(team: u8) -> &'static str {
    match team {
        1 => "Rouge",
        2 => "Bleue",
        3 => "Verte",
        _ => "Dorée",
    }
}

/// Seed au format Balatro : 8 caractères, sans 0 ni O.
fn make_seed() -> String {
    const CHARS: &[u8] = b"123456789ABCDEFGHIJKLMNPQRSTUVWXYZ";
    let mut x = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos() as u64 ^ 0x9E37_79B9_7F4A_7C15;
    (0..8)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            CHARS[(x % CHARS.len() as u64) as usize] as char
        })
        .collect()
}

async fn handle_conn(stream: TcpStream, server: Arc<Mutex<Server>>, exit_when_empty: bool) {
    let _ = stream.set_nodelay(true);
    let (read, mut write) = stream.into_split();
    let (tx, mut rx) = unbounded_channel::<String>();

    // Tâche d'écriture : vide la file de messages vers le socket.
    let writer = tokio::spawn(async move {
        while let Some(line) = rx.recv().await {
            if write.write_all(line.as_bytes()).await.is_err() || write.write_all(b"\n").await.is_err() {
                break;
            }
        }
        let _ = write.shutdown().await;
    });

    let mut lines = BufReader::new(read).lines();
    let mut my_id: Option<u32> = None;

    while let Ok(Some(line)) = lines.next_line().await {
        if line.len() > MAX_LINE {
            break;
        }
        let msg: ClientMsg = match serde_json::from_str(&line) {
            Ok(m) => m,
            Err(_) => continue, // message inconnu : on l'ignore
        };
        let mut s = server.lock().unwrap();
        match (my_id, msg) {
            (None, ClientMsg::Hello { name, version }) => {
                if version != VERSION {
                    let m = format!("Versions différentes : serveur {VERSION}, mod {version}.");
                    let _ = tx.send(json!({"type": "error", "message": m, "fatal": true}).to_string());
                    break;
                }
                match s.join(&name, tx.clone()) {
                    Ok(id) => my_id = Some(id),
                    Err(m) => {
                        let _ = tx.send(json!({"type": "error", "message": m, "fatal": true}).to_string());
                        break;
                    }
                }
            }
            (None, _) => {}
            (Some(id), msg) => s.handle(id, msg),
        }
    }

    let empty = {
        let mut s = server.lock().unwrap();
        if let Some(id) = my_id {
            s.leave(id);
        }
        my_id.is_some() && s.players.is_empty()
    };
    if exit_when_empty && empty {
        log!("Plus personne dans le lobby, arrêt du serveur.");
        close_port().await;
        std::process::exit(0);
    }
    drop(tx);
    let _ = writer.await;
}

fn set_net(server: &Arc<Mutex<Server>>, state: &str, detail: String, addr: Option<String>) {
    log!("[réseau] {detail}");
    let mut s = server.lock().unwrap();
    s.net_state = state.into();
    s.net_detail = detail;
    s.public_addr = addr;
    s.sync();
}

/// Adresse privée ou partagée par l'opérateur (CGNAT) : injoignable depuis Internet.
fn is_unreachable(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let o = v4.octets();
            v4.is_private() || v4.is_loopback() || v4.is_link_local() || v4.is_unspecified()
                || (o[0] == 100 && (o[1] & 0xC0) == 64)
        }
        IpAddr::V6(v6) => v6.is_loopback() || v6.is_unspecified(),
    }
}

/// Adresse de ce PC sur le réseau de la box.
fn local_ip_towards(gateway: SocketAddr) -> Option<IpAddr> {
    let sock = UdpSocket::bind("0.0.0.0:0").ok()?;
    sock.connect(gateway).ok()?;
    sock.local_addr().ok().map(|a| a.ip())
}

/// Port ouvert sur la box, gardé pour le libérer en quittant.
static MAPPING: std::sync::OnceLock<tokio::sync::Mutex<Option<(Gateway<Tokio>, u16)>>> = std::sync::OnceLock::new();

const LEASE: u32 = 3600;

/// Demande à la box (UPnP) d'ouvrir le port vers ce PC. Renvoie l'adresse publique.
async fn open_port_upnp(port: u16, ssdp: Option<SocketAddr>) -> Result<(String, Gateway<Tokio>, u16), String> {
    let mut opts = SearchOptions::default();
    opts.timeout = Some(Duration::from_secs(5));
    if let Some(addr) = ssdp {
        // Mode test : fausse box locale, qu'on autorise explicitement.
        opts.broadcast_address = addr;
        opts.allowed_gateway_ips = vec![addr.ip()];
    }
    let gw = search_gateway(opts)
        .await
        .map_err(|_| "aucune box ne répond à l'ouverture automatique (UPnP désactivé ?)".to_string())?;
    let ext_ip = gw.get_external_ip().await.map_err(|e| format!("la box ne donne pas son adresse ({e})"))?;
    if is_unreachable(ext_ip) {
        return Err(format!("ta connexion a une adresse partagée par l'opérateur ({ext_ip}), l'ouverture de port ne peut pas marcher"));
    }
    let local_ip = local_ip_towards(gw.addr).ok_or("adresse locale introuvable")?;
    let mut last = String::new();
    for ext in port..port.saturating_add(5) {
        match gw.add_port(PortMappingProtocol::TCP, ext, SocketAddr::new(local_ip, port), LEASE, "Balatro Multi").await {
            Ok(()) => return Ok((format!("{ext_ip}:{ext}"), gw, ext)),
            Err(e) => last = e.to_string(),
        }
    }
    Err(format!("la box refuse d'ouvrir le port ({last})"))
}

/// Libère le port ouvert sur la box (au mieux, en 2 secondes max).
async fn close_port() {
    if let Some(lock) = MAPPING.get() {
        if let Some((gw, ext)) = lock.lock().await.take() {
            let _ = tokio::time::timeout(Duration::from_secs(2), gw.remove_port(PortMappingProtocol::TCP, ext)).await;
        }
    }
}

/// Rend le lobby joignable depuis Internet : d'abord en ouvrant le port sur la box (UPnP),
/// sinon par un relais bore. L'état est affiché dans le lobby.
async fn run_network(port: u16, tunnel_host: Option<String>, ssdp: Option<SocketAddr>, server: Arc<Mutex<Server>>) {
    set_net(&server, "searching", "Ouverture automatique du port sur ta box...".into(), None);
    let upnp_err = match open_port_upnp(port, ssdp).await {
        Ok((addr, gw, ext)) => {
            set_net(&server, "upnp", format!("Port ouvert sur ta box : {addr}"), Some(addr.clone()));
            let local = local_ip_towards(gw.addr);
            *MAPPING.get_or_init(|| tokio::sync::Mutex::new(None)).lock().await = Some((gw.clone(), ext));
            // Renouvelle l'ouverture avant la fin du bail.
            loop {
                tokio::time::sleep(Duration::from_secs(LEASE as u64 / 2)).await;
                let Some(ip) = local else { break };
                if let Err(e) = gw.add_port(PortMappingProtocol::TCP, ext, SocketAddr::new(ip, port), LEASE, "Balatro Multi").await {
                    log!("[réseau] renouvellement du port refusé : {e}");
                }
            }
            return;
        }
        Err(e) => e,
    };
    let Some(host) = tunnel_host else {
        set_net(&server, "failed", format!("Accès Internet impossible : {upnp_err}."), None);
        return;
    };
    loop {
        match bore_cli::client::Client::new("127.0.0.1", port, &host, 0, None).await {
            Ok(client) => {
                let addr = format!("{host}:{}", client.remote_port());
                set_net(&server, "tunnel", format!("Relais Internet actif : {addr}"), Some(addr));
                let _ = client.listen().await;
            }
            Err(_) => set_net(
                &server,
                "failed",
                format!("Accès Internet impossible : {upnp_err}, et le relais {host} ne répond pas."),
                None,
            ),
        }
        tokio::time::sleep(Duration::from_secs(30)).await;
    }
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut port: u16 = 7777;
    let mut allow_solo = false;
    let mut exit_when_empty = false;
    let mut tunnel_host = Some("bore.pub".to_string());
    let mut upnp = true;
    let mut ssdp: Option<SocketAddr> = None;
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--port" => {
                i += 1;
                port = args.get(i).and_then(|p| p.parse().ok()).unwrap_or(port);
            }
            "--allow-solo" => allow_solo = true,
            "--exit-when-empty" => exit_when_empty = true,
            "--no-tunnel" => tunnel_host = None,
            "--no-upnp" => upnp = false,
            "--upnp-ssdp" => {
                i += 1;
                ssdp = args.get(i).and_then(|a| a.parse().ok());
            }
            "--tunnel-host" => {
                i += 1;
                tunnel_host = args.get(i).cloned();
            }
            other => log!("Option inconnue : {other}"),
        }
        i += 1;
    }

    let listener = match TcpListener::bind(("0.0.0.0", port)).await {
        Ok(l) => l,
        Err(e) => {
            log!("Impossible d'ouvrir le port {port} : {e}");
            std::process::exit(1);
        }
    };
    log!("Balatro Multi - serveur {VERSION} en écoute sur le port {port}");
    if allow_solo {
        log!("(mode test : partie possible à 1 joueur)");
    }

    let server = Arc::new(Mutex::new(Server::new(allow_solo)));
    if upnp || tunnel_host.is_some() {
        server.lock().unwrap().tunnel = true;
        let host = tunnel_host;
        if upnp {
            tokio::spawn(run_network(port, host, ssdp, server.clone()));
        } else {
            // Relais seulement (utile pour les tests).
            tokio::spawn(run_network(port, host, Some("127.0.0.1:9".parse().unwrap()), server.clone()));
        }
    }
    loop {
        match listener.accept().await {
            Ok((stream, addr)) => {
                log!("[réseau] connexion de {addr}");
                tokio::spawn(handle_conn(stream, server.clone(), exit_when_empty));
            }
            Err(e) => log!("[réseau] erreur : {e}"),
        }
    }
}
