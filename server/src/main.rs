//! Serveur du mod multijoueur Balatro Multi.
//! Protocole : un objet JSON par ligne, dans les deux sens, sur TCP.

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
mod p2p;

use std::collections::{BTreeMap, HashMap, HashSet};
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::{Instant, SystemTime, UNIX_EPOCH};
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

const VERSION: &str = "0.8.0";
const MAX_PLAYERS: usize = 8;
const MAX_TEAMS: u8 = 4;
const MAX_LINE: usize = 256 * 1024;
/// Nombre maximum de jokers partagés par joueur.
const MAX_TEAM_JOKERS: usize = 30;
/// Taille maximale d'une carte échangée (sauvegarde Balatro).
const MAX_CARD: usize = 32 * 1024;

/// Decks de base autorisés (clés internes de Balatro).
const DECKS: &[&str] = &[
    "b_red", "b_blue", "b_yellow", "b_green", "b_black", "b_magic", "b_nebula", "b_ghost",
    "b_abandoned", "b_checkered", "b_zodiac", "b_painted", "b_anaglyph", "b_plasma", "b_erratic",
];
/// Temps laissé à un joueur déconnecté pour revenir dans la partie (--away-grace pour changer).
static AWAY_GRACE_SECS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(180);

fn away_grace() -> u64 {
    AWAY_GRACE_SECS.load(std::sync::atomic::Ordering::Relaxed)
}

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
    /// Équipes : la somme des scores de l'équipe doit battre le Boss.
    Coop,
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
    SetTrades { trades: bool },
    /// Proposer une carte à un joueur. `card` : sauvegarde Balatro de la carte (aperçu).
    TradeOffer { to: u32, kind: String, name: String, card: String },
    /// Réponse du destinataire.
    TradeAnswer { id: u32, accept: bool },
    /// L'expéditeur a retiré la carte de son jeu : on la transmet.
    TradeGive { id: u32, card: String },
    /// L'expéditeur n'a plus la carte (vendue, utilisée...).
    TradeCancel { id: u32 },
    /// Le destinataire propose une de ses cartes en retour.
    TradeCounter { id: u32, kind: String, name: String, card: String },
    /// L'expéditeur accepte ou refuse la contre-offre.
    TradeCounterAnswer { id: u32, accept: bool },
    SetTeamJokers { on: bool },
    /// Les jokers du joueur (sauvegardes Balatro), pour ses coéquipiers.
    Jokers { cards: Vec<String> },
    /// Regarder un joueur (None : arrêter de regarder).
    Watch { target: Option<u32> },
    /// Le plateau du joueur (jokers, consommables, main), envoyé quand quelqu'un le regarde.
    Board { board: Value },
    Start,
    BossResult { ante: u32, score: f64 },
    BossReady { ante: u32 },
    /// Le joueur a raté un blind : il perd une vie au lieu de perdre sa partie.
    BlindLost { ante: u32 },
    Live { live: Live },
    GameOver,
    Ping,
}

/// Une offre d'échange en cours.
struct Offer {
    from: u32,
    to: u32,
    kind: String,
    name: String,
    accepted: bool,
    /// Carte proposée en retour par le destinataire (échange 1 contre 1).
    counter: Option<(String, String)>,
    /// Cartes déjà retirées des jeux, gardées en dépôt jusqu'à ce que les deux aient donné.
    gives: HashMap<u32, String>,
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
    /// Ses jokers, partagés avec l'équipe.
    jokers: Vec<String>,
    /// Le joueur qu'il regarde en spectateur.
    watching: Option<u32>,
    /// Déconnecté pendant la partie : il peut revenir avec le même pseudo.
    away: Option<Instant>,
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
    /// Échanges de cartes autorisés pendant la partie.
    trades: bool,
    /// Équipe / Coop : les jokers des coéquipiers comptent dans le score de chacun.
    team_jokers: bool,
    offers: HashMap<u32, Offer>,
    next_offer: u32,
    phase: Phase,
    /// ante -> joueurs arrivés devant le Boss
    boss_ready: BTreeMap<u32, HashSet<u32>>,
    boss_released: HashSet<u32>,
    /// Coop : (ante, équipe) dont le total a déjà été envoyé
    coop_sent: HashSet<(u32, u8)>,
    /// ante -> (joueur -> score du boss)
    results: BTreeMap<u32, HashMap<u32, f64>>,
    team_lives: BTreeMap<u8, i32>,
    started_units: usize,
    allow_solo: bool,
    /// Code du salon pair-à-pair à partager, quand il est prêt.
    salon: Option<String>,
    /// État de l'accès Internet : searching | online | failed | off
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
            trades: true,
            team_jokers: true,
            offers: HashMap::new(),
            next_offer: 1,
            phase: Phase::Lobby,
            boss_ready: BTreeMap::new(),
            boss_released: HashSet::new(),
            coop_sent: HashSet::new(),
            results: BTreeMap::new(),
            team_lives: BTreeMap::new(),
            started_units: 0,
            allow_solo,
            salon: None,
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
                    Mode::Teams | Mode::Coop => *self.team_lives.get(&p.team).unwrap_or(&p.lives),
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
            "trades": self.trades,
            "team_jokers": self.team_jokers,
            "host": self.host,
            "salon": self.salon,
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
            Mode::Teams | Mode::Coop => p.team as u32,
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
            Mode::Teams | Mode::Coop => format!("L'équipe {}", team_name(unit as u8)),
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
            // Un joueur déconnecté reprend sa place avec le même pseudo.
            let wanted = name.trim().to_lowercase();
            let back = self.players.values().find(|p| p.away.is_some() && p.name.to_lowercase() == wanted).map(|p| p.id);
            let Some(id) = back else {
                return Err("Une partie est déjà en cours. Pour revenir, reconnecte-toi avec le même pseudo.".into());
            };
            let p = self.players.get_mut(&id).unwrap();
            p.tx = tx;
            p.away = None;
            let name = p.name.clone();
            if self.host.is_none() {
                self.host = Some(id);
            }
            self.send_to(id, &json!({"type": "welcome", "id": id, "version": VERSION, "resumed": true}));
            self.event("info", format!("{name} est revenu dans la partie"));
            self.send_team_jokers_to(id);
            self.after_change();
            self.sync();
            return Ok(id);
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
                lives: 0, alive: false, ante: 0, last_score: 0.0, live: Live::default(), jokers: Vec::new(), watching: None, away: None, tx,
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

    fn leave(&mut self, id: u32, tx: &UnboundedSender<String>) {
        // Une vieille connexion qui se ferme après une reconnexion ne doit rien changer.
        let Some(p) = self.players.get(&id) else { return };
        if !p.tx.same_channel(tx) {
            return;
        }
        let name = p.name.clone();
        let watched = p.watching;
        log!("[lobby] {name} est parti");
        if self.phase == Phase::InGame {
            // On garde sa place un moment : il ne bloque personne en attendant.
            let p = self.players.get_mut(&id).unwrap();
            p.away = Some(Instant::now());
            p.watching = None;
            let secs = away_grace();
            let delay = if secs >= 120 { format!("{} minutes", secs / 60) } else { format!("{secs} secondes") };
            self.event("eliminated", format!("{name} s'est déconnecté : il a {delay} pour revenir"));
        } else {
            self.players.remove(&id);
            self.event("info", format!("{name} a quitté le lobby"));
        }
        if self.host == Some(id) {
            self.host = self.players.values().find(|p| p.away.is_none()).map(|p| p.id);
            if let Some(h) = self.host {
                self.event("info", format!("{} est maintenant l'hôte", self.name_of(h)));
            }
        }
        if let Some(t) = watched {
            self.notify_watchers(t);
        }
        if self.phase == Phase::InGame {
            self.after_change();
        }
        self.sync();
    }

    /// Joueurs en jeu et connectés : ce sont eux qu'on attend (Boss, résultats).
    fn present_alive(&self) -> Vec<u32> {
        self.players.values().filter(|p| p.alive && p.away.is_none()).map(|p| p.id).collect()
    }

    /// Élimine les joueurs partis depuis trop longtemps. Appelé régulièrement.
    fn expire_away(&mut self) {
        if self.phase != Phase::InGame {
            return;
        }
        let late: Vec<u32> = self
            .players
            .values()
            .filter(|p| p.alive && p.away.map(|t| t.elapsed().as_secs() >= away_grace()).unwrap_or(false))
            .map(|p| p.id)
            .collect();
        if late.is_empty() {
            return;
        }
        for id in late {
            self.players.get_mut(&id).unwrap().alive = false;
            self.event("eliminated", format!("{} n'est pas revenu à temps : éliminé", self.name_of(id)));
        }
        self.after_change();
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
                } else if mode == Mode::Coop {
                    // Par défaut, tout le monde ensemble contre le jeu.
                    for p in self.players.values_mut() {
                        p.team = 1;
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
            ClientMsg::SetTrades { trades } => {
                if !is_host || self.phase != Phase::Lobby {
                    return err(self, "Seul l'hôte peut changer les échanges.");
                }
                self.trades = trades;
                self.settings_changed();
            }
            ClientMsg::TradeOffer { to, kind, name, card } => {
                if self.phase != Phase::InGame || !self.trades {
                    return err(self, "Les échanges sont désactivés.");
                }
                let present = self.present_alive();
                if to == id || !present.contains(&id) || !present.contains(&to) {
                    return err(self, "Ce joueur ne peut pas recevoir de carte maintenant.");
                }
                if (kind != "joker" && kind != "consumable") || card.len() > MAX_CARD {
                    return err(self, "Carte invalide.");
                }
                if self.offers.values().any(|o| o.from == id && !o.accepted) {
                    return err(self, "Tu as déjà une offre en attente.");
                }
                let offer_id = self.next_offer;
                self.next_offer += 1;
                let name = clip(&name, 40);
                let from_name = self.name_of(id);
                self.send_to(to, &json!({
                    "type": "trade_offer", "id": offer_id, "from": id, "from_name": from_name,
                    "kind": kind, "name": name, "card": card,
                }));
                self.send_to(id, &json!({"type": "trade_sent", "id": offer_id, "to_name": self.name_of(to), "name": name}));
                self.offers.insert(offer_id, Offer { from: id, to, kind, name, accepted: false, counter: None, gives: HashMap::new() });
            }
            ClientMsg::TradeAnswer { id: offer_id, accept } => {
                // Réponse à un don (sans contrepartie).
                let Some(o) = self.offers.get_mut(&offer_id) else { return };
                if o.to != id || o.accepted || o.counter.is_some() {
                    return;
                }
                let (from, name) = (o.from, o.name.clone());
                if accept {
                    o.accepted = true;
                    self.send_to(from, &json!({"type": "trade_confirm", "id": offer_id, "role": "from", "to_name": self.name_of(id)}));
                } else {
                    self.offers.remove(&offer_id);
                    self.send_to(from, &json!({"type": "trade_refused", "id": offer_id, "by": self.name_of(id), "name": name}));
                }
            }
            ClientMsg::TradeCounter { id: offer_id, kind, name, card } => {
                let Some(o) = self.offers.get_mut(&offer_id) else { return };
                if o.to != id || o.accepted || o.counter.is_some() {
                    return;
                }
                if (kind != "joker" && kind != "consumable") || card.len() > MAX_CARD {
                    return err(self, "Carte invalide.");
                }
                let name = clip(&name, 40);
                o.counter = Some((kind.clone(), name.clone()));
                let from = o.from;
                let to_name = self.name_of(id);
                self.send_to(from, &json!({
                    "type": "trade_counter", "id": offer_id, "from_name": to_name, "kind": kind, "name": name, "card": card,
                }));
                self.send_to(id, &json!({"type": "trade_counter_sent", "id": offer_id, "name": name}));
            }
            ClientMsg::TradeCounterAnswer { id: offer_id, accept } => {
                let Some(o) = self.offers.get_mut(&offer_id) else { return };
                if o.from != id || o.accepted || o.counter.is_none() {
                    return;
                }
                let (to, counter_name) = (o.to, o.counter.clone().unwrap().1);
                if accept {
                    o.accepted = true;
                    self.send_to(id, &json!({"type": "trade_confirm", "id": offer_id, "role": "from", "to_name": self.name_of(to)}));
                    self.send_to(to, &json!({"type": "trade_confirm", "id": offer_id, "role": "to", "to_name": self.name_of(id)}));
                } else {
                    self.offers.remove(&offer_id);
                    self.send_to(to, &json!({"type": "trade_refused", "id": offer_id, "by": self.name_of(id), "name": counter_name}));
                }
            }
            ClientMsg::TradeGive { id: offer_id, card } => {
                let Some(o) = self.offers.get_mut(&offer_id) else { return };
                let giver_ok = o.from == id || (o.to == id && o.counter.is_some());
                if !o.accepted || !giver_ok || o.gives.contains_key(&id) || card.len() > MAX_CARD {
                    return;
                }
                o.gives.insert(id, card);
                // Don : on transmet tout de suite. Échange : on attend que les deux aient donné.
                let complete = o.gives.contains_key(&o.from) && (o.counter.is_none() || o.gives.contains_key(&o.to));
                if !complete {
                    return;
                }
                let mut o = self.offers.remove(&offer_id).unwrap();
                let (from_name, to_name) = (self.name_of(o.from), self.name_of(o.to));
                let from_card = o.gives.remove(&o.from).unwrap();
                self.send_to(o.to, &json!({
                    "type": "trade_receive", "id": offer_id, "from_name": from_name, "kind": o.kind, "name": o.name, "card": from_card,
                }));
                match o.counter.take() {
                    None => self.event("info", format!("{from_name} a donné {} à {to_name}", o.name)),
                    Some((kind, name)) => {
                        let to_card = o.gives.remove(&o.to).unwrap();
                        self.send_to(o.from, &json!({
                            "type": "trade_receive", "id": offer_id, "from_name": to_name, "kind": kind, "name": name, "card": to_card,
                        }));
                        self.event("info", format!("{from_name} et {to_name} ont échangé {} contre {name}", o.name));
                    }
                }
            }
            ClientMsg::TradeCancel { id: offer_id } => {
                let ok = self.offers.get(&offer_id).map(|o| o.from == id || o.to == id).unwrap_or(false);
                if ok {
                    self.drop_offer(offer_id);
                }
            }
            ClientMsg::SetTeamJokers { on } => {
                if !is_host || self.phase != Phase::Lobby {
                    return err(self, "Seul l'hôte peut changer les jokers d'équipe.");
                }
                self.team_jokers = on;
                self.settings_changed();
            }
            ClientMsg::Watch { target } => {
                if self.phase != Phase::InGame {
                    return;
                }
                let target = target.filter(|t| *t != id && self.players.contains_key(t));
                let old = self.players.get(&id).and_then(|p| p.watching);
                if let Some(p) = self.players.get_mut(&id) {
                    p.watching = target;
                }
                for t in [old, target].into_iter().flatten() {
                    self.notify_watchers(t);
                }
            }
            ClientMsg::Board { board } => {
                if self.phase != Phase::InGame {
                    return;
                }
                let name = self.name_of(id);
                let msg = json!({"type": "board", "id": id, "name": name, "board": board}).to_string();
                for p in self.players.values() {
                    if p.watching == Some(id) && p.away.is_none() {
                        let _ = p.tx.send(msg.clone());
                    }
                }
            }
            ClientMsg::Jokers { cards } => {
                if self.phase != Phase::InGame || self.mode == Mode::Ffa || !self.team_jokers {
                    return;
                }
                if cards.len() > MAX_TEAM_JOKERS || cards.iter().any(|c| c.len() > MAX_CARD) {
                    return;
                }
                let Some(p) = self.players.get_mut(&id) else { return };
                if !p.alive {
                    return;
                }
                p.jokers = cards;
                self.share_jokers(id);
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
            ClientMsg::BlindLost { ante } => {
                if self.phase != Phase::InGame || !self.players.get(&id).map(|p| p.alive).unwrap_or(false) {
                    return;
                }
                let unit = self.unit_of(&self.players[&id]);
                let name = self.name_of(id);
                self.lose_life(unit, format!("{name} a raté un blind (ante {ante})"));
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
                    Mode::Teams | Mode::Coop => {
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
        self.coop_sent.clear();
        self.offers.clear();
        self.boss_ready.clear();
        self.boss_released.clear();
        let lives = self.lives;
        for p in self.players.values_mut() {
            p.lives = lives;
            p.alive = true;
            p.ante = 1;
            p.last_score = 0.0;
            p.live = Live::default();
            p.jokers.clear();
        }
        if self.mode != Mode::Ffa {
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

    /// Annule une offre : chacun est prévenu, et une carte déjà en dépôt est rendue à son propriétaire.
    fn drop_offer(&mut self, offer_id: u32) {
        let Some(o) = self.offers.remove(&offer_id) else { return };
        let names = [(o.from, o.kind.clone(), o.name.clone())]
            .into_iter()
            .chain(o.counter.clone().map(|(k, n)| (o.to, k, n)));
        for (owner, kind, name) in names {
            if let Some(card) = o.gives.get(&owner) {
                self.send_to(owner, &json!({
                    "type": "trade_receive", "id": offer_id, "from_name": "échange annulé", "kind": kind, "name": name,
                    "card": card, "returned": true,
                }));
            }
        }
        for who in [o.from, o.to] {
            self.send_to(who, &json!({"type": "trade_cancelled", "id": offer_id, "name": o.name}));
        }
    }

    /// Dit à un joueur qui le regarde (il envoie son plateau seulement s'il y a quelqu'un).
    fn notify_watchers(&self, target: u32) {
        let names: Vec<String> = self
            .players
            .values()
            .filter(|p| p.watching == Some(target) && p.away.is_none())
            .map(|p| p.name.clone())
            .collect();
        self.send_to(target, &json!({"type": "watchers", "names": names}));
    }

    /// Envoie les jokers d'un joueur à ses coéquipiers présents.
    fn share_jokers(&self, id: u32) {
        let Some(p) = self.players.get(&id) else { return };
        let msg = json!({"type": "team_jokers", "id": id, "name": p.name, "cards": p.jokers});
        for mate in self.players.values() {
            if mate.id != id && mate.team == p.team && mate.away.is_none() {
                let _ = mate.tx.send(msg.to_string());
            }
        }
    }

    /// Un joueur (re)vient : il reçoit les jokers de toute son équipe.
    fn send_team_jokers_to(&self, id: u32) {
        let Some(me) = self.players.get(&id) else { return };
        for mate in self.players.values() {
            if mate.id != id && mate.team == me.team && mate.alive && !mate.jokers.is_empty() {
                self.send_to(id, &json!({"type": "team_jokers", "id": mate.id, "name": mate.name, "cards": mate.jokers}));
            }
        }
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
        // Les offres d'un joueur éliminé ou parti tombent à l'eau.
        let present = self.present_alive();
        let dead: Vec<u32> = self
            .offers
            .iter()
            .filter(|(_, o)| !present.contains(&o.from) || !present.contains(&o.to))
            .map(|(k, _)| *k)
            .collect();
        for k in dead {
            self.drop_offer(k);
        }
        // Les jokers d'un joueur éliminé ne comptent plus pour son équipe.
        let gone: Vec<u32> = self.players.values().filter(|p| !p.alive && !p.jokers.is_empty()).map(|p| p.id).collect();
        for id in gone {
            self.players.get_mut(&id).unwrap().jokers.clear();
            self.share_jokers(id);
        }
        self.check_coop();
        self.resolve_antes();
        self.check_boss_barriers();
        self.check_winner();
    }

    /// Coop : dès que toute l'équipe a fini le Boss d'une ante, on envoie le total de l'équipe.
    /// Chaque joueur compare ce total à la mise du Boss chez lui.
    fn check_coop(&mut self) {
        if self.mode != Mode::Coop || self.phase != Phase::InGame {
            return;
        }
        let present = self.present_alive();
        let mut to_send = Vec::new();
        for (ante, scores) in &self.results {
            let teams: HashSet<u8> = present.iter().map(|id| self.players[id].team).collect();
            for team in teams {
                if self.coop_sent.contains(&(*ante, team)) {
                    continue;
                }
                let members: Vec<u32> = present.iter().copied().filter(|id| self.players[id].team == team).collect();
                if members.iter().any(|id| !scores.contains_key(id)) {
                    continue; // on attend le reste de l'équipe
                }
                let total: f64 = scores.iter().filter(|(id, _)| self.players.get(id).map(|p| p.team) == Some(team)).map(|(_, s)| s).sum();
                to_send.push((*ante, team, total, members));
            }
        }
        for (ante, team, total, members) in to_send {
            self.coop_sent.insert((ante, team));
            log!("[partie] coop : équipe {} totalise {total} à l'ante {ante}", team_name(team));
            for id in members {
                self.send_to(id, &json!({"type": "team_boss", "ante": ante, "total": total}));
            }
        }
    }

    /// Le Boss d'une ante démarre quand tous les joueurs encore en vie sont arrivés devant.
    fn check_boss_barriers(&mut self) {
        if self.phase != Phase::InGame {
            return;
        }
        let alive = self.present_alive();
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
            let required = self.present_alive();
            let scores = &self.results[&ante];
            if required.iter().any(|id| !scores.contains_key(id)) {
                return; // on attend les retardataires
            }
            let scores = self.results.remove(&ante).unwrap();
            if self.mode == Mode::Coop {
                continue;
            }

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
                let label = self.unit_label(unit);
                self.lose_life(unit, format!("{label} a le plus petit score de l'ante {ante}"));
            }
        }
    }

    fn lose_life(&mut self, unit: Unit, reason: String) {
        let label = self.unit_label(unit);
        let left = match self.mode {
            Mode::Ffa => {
                let p = self.players.get_mut(&unit).unwrap();
                p.lives -= 1;
                p.lives
            }
            Mode::Teams | Mode::Coop => {
                let l = self.team_lives.entry(unit as u8).or_insert(1);
                *l -= 1;
                *l
            }
        };
        let who = if self.mode == Mode::Ffa { String::new() } else { format!(" : {label}") };
        self.event("life_lost", format!("{reason}{who} perd une vie ({left} restante(s))"));
        if left <= 0 {
            let mut out = Vec::new();
            for p in self.players.values_mut() {
                let hit = match self.mode {
                    Mode::Ffa => p.id == unit,
                    Mode::Teams | Mode::Coop => p.team as u32 == unit,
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
                Mode::Teams | Mode::Coop => format!("L'équipe {} remporte la partie !", team_name(u as u8)),
            },
            None if self.started_units < 2 && self.mode == Mode::Coop => {
                let ante = self.players.values().map(|p| p.ante).max().unwrap_or(1);
                format!("L'équipe est tombée à l'ante {ante}. Bien joué !")
            }
            None if self.started_units < 2 => "Partie de test terminée.".to_string(),
            None => "Personne ne survit... égalité !".to_string(),
        };
        log!("[partie] fin : {text}");
        let winner_id = if self.mode == Mode::Ffa { alive.first().copied() } else { None };
        let winner_team = if self.mode != Mode::Ffa { alive.first().copied() } else { None };
        self.broadcast(&json!({"type": "game_end", "text": text, "winner_id": winner_id, "winner_team": winner_team}));
        self.phase = Phase::Lobby;
        self.results.clear();
        self.boss_ready.clear();
        self.boss_released.clear();
        self.coop_sent.clear();
        self.offers.clear();
        self.players.retain(|_, p| p.away.is_none());
        for p in self.players.values_mut() {
            p.ready = false;
            p.watching = None;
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
            s.leave(id, &tx);
        }
        my_id.is_some() && s.players.is_empty()
    };
    if exit_when_empty && empty {
        log!("Plus personne dans le lobby, arrêt du serveur.");
        std::process::exit(0);
    }
    drop(tx);
    let _ = writer.await;
}

fn set_net(server: &Arc<Mutex<Server>>, state: &str, detail: String, salon: Option<String>) {
    log!("[réseau] {detail}");
    let mut s = server.lock().unwrap();
    s.net_state = state.into();
    s.net_detail = detail;
    s.salon = salon;
    s.sync();
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let mut port: u16 = 7777;
    let mut allow_solo = false;
    let mut exit_when_empty = false;
    let mut salon = true;
    let mut p2p_test = false;
    let mut join: Option<String> = None;
    let mut listen: u16 = 47790;
    let mut direct: Option<SocketAddr> = None;
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--port" => {
                i += 1;
                port = args.get(i).and_then(|p| p.parse().ok()).unwrap_or(port);
            }
            "--allow-solo" => allow_solo = true,
            "--exit-when-empty" => exit_when_empty = true,
            "--no-salon" => salon = false,
            "--away-grace" => {
                i += 1;
                if let Some(v) = args.get(i).and_then(|v| v.parse().ok()) {
                    AWAY_GRACE_SECS.store(v, std::sync::atomic::Ordering::Relaxed);
                }
            }
            "--p2p-test" => p2p_test = true,
            "--join" => {
                i += 1;
                join = args.get(i).cloned();
            }
            "--listen" => {
                i += 1;
                listen = args.get(i).and_then(|p| p.parse().ok()).unwrap_or(listen);
            }
            "--direct" => {
                i += 1;
                direct = args.get(i).and_then(|a| a.parse().ok());
            }
            other => log!("Option inconnue : {other}"),
        }
        i += 1;
    }

    // Mode ami : simple pont entre le jeu (127.0.0.1) et le salon de l'hôte.
    if let Some(code) = join {
        let Some(code) = p2p::normalize(&code) else {
            log!("Code de salon invalide.");
            std::process::exit(1);
        };
        return p2p::join(code, listen, direct).await;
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
    {
        let server = server.clone();
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(std::time::Duration::from_secs(1)).await;
                server.lock().unwrap().expire_away();
            }
        });
    }
    if salon {
        let code = p2p::new_code();
        let srv = server.clone();
        set_net(&server, "searching", "Ouverture du salon sur le réseau pair-à-pair...".into(), None);
        tokio::spawn(p2p::host(code.clone(), port, p2p_test, move |res| match res {
            Ok(info) => {
                log!("Code du salon : {} ({info})", p2p::pretty(&code));
                set_net(&srv, "online", "Salon ouvert".into(), Some(p2p::pretty(&code)));
            }
            Err(e) => set_net(&srv, "failed", format!("Salon impossible à ouvrir : {e}."), None),
        }));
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
