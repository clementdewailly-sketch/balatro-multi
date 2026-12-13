# Balatro Multi 0.8.0

Mod multijoueur pour Balatro, de 2 à 8 joueurs, en **Chacun pour soi** ou **En équipe**,
avec une app d'installation et de mise à jour pour Windows, Mac et Linux.

```
BalatroMulti/                le mod (Lua), installé dans le dossier Mods du jeu
server/                      le serveur de partie (Rust)
installer/                   l'app d'installation (Rust + egui)
.github/workflows/release.yml  compile tout et publie une version sur GitHub
build_server.bat             compile le serveur à la main (développement)
```

## Règles

Tout le monde joue la même seed, chacun avec le deck qu'il a choisi dans le lobby.
- **Rater un blind** coûte une vie au lieu de finir la partie (sans récompense pour ce blind). On n'est éliminé qu'en
  perdant sa dernière vie. Mr. Bones sauve toujours sans coûter de vie.
- **Chacun pour soi** : quand tous les joueurs ont fini le Boss d'une ante, le plus petit score perd une vie.
- **En équipe** : pareil, mais c'est la moyenne de l'équipe qui compte, et les vies sont partagées.
- **Coop** : les scores de l'équipe s'additionnent. Si tu rates le Boss seul, le jeu attend que toute ton équipe ait
  fini : si le total dépasse la mise du Boss, la manche est gagnée pour tout le monde. Par défaut, tout le monde est
  dans la même équipe (contre le jeu), mais on peut aussi faire plusieurs équipes Coop.
- Le dernier joueur ou la dernière équipe en vie gagne.

**Échanges** (réglage de l'hôte, activé par défaut) : en boutique ou au choix du blind, clique sur un joker ou un
consommable, puis sur **ENVOYER** dans le panneau des joueurs, et choisis à qui. Le joueur voit la carte et peut :
- **proposer une de ses cartes en retour** : tu vois sa carte et tu acceptes ou refuses l'échange 1 contre 1 ;
- **l'accepter en cadeau** (s'il a de la place) ;
- **refuser**.

Rien ne bouge sans l'accord des deux. Pendant un échange, le serveur garde chaque carte en dépôt jusqu'à ce que les deux
aient donné la leur : si l'un annule (carte vendue entre-temps…), l'autre récupère la sienne. Les cartes arrivent avec
tout leur état (édition, compteurs, valeurs), les cartes éternelles ne peuvent pas être données, et une carte reçue en
plein combat est posée au retour en boutique.

**Jokers d'équipe** (modes En équipe et Coop, réglage de l'hôte) : les jokers de tes coéquipiers apparaissent en petit
sous le panneau des joueurs et **comptent dans ton score**, comme les tiens. Chacun n'achète, ne vend et ne range que ses
propres jokers. Leurs effets passifs (taille de main, emplacements…) restent chez leur propriétaire, et ils ne te coûtent
ni location ni péremption. Ils se mettent à jour en boutique et au choix du blind, jamais en plein calcul de score.

**Spectateur** : dans le tableau des joueurs (TAB en partie, ou le lobby après une élimination), le bouton **Voir**
affiche le jeu d'un autre joueur : ses jokers, ses consommables, sa main, son score et son argent, mis à jour chaque
seconde. Un bandeau rouge **SPECTATEUR** rappelle qu'on regarde le jeu de quelqu'un d'autre, et les boutons
Précédent / Suivant passent d'un joueur à l'autre. Le joueur regardé voit « Regardé par … » dans son panneau. Son
plateau n'est envoyé que tant que quelqu'un le regarde. En pleine run, regarder un autre joueur met ta partie en pause.

**Déconnexion** : un joueur qui perd la connexion garde sa place pendant 3 minutes. En pleine run, le panneau affiche
un bouton **Reconnecter**. Depuis le menu, il suffit de rejoindre avec le même pseudo, puis de cliquer sur
**Continuer**. Pendant son absence, il ne bloque personne.

Réglages de l'hôte (visibles par tous, modifiables seulement par lui) :
- **Mode** : Chacun pour soi ou En équipe
- **Vies** : de 1 à 9
- **Difficulté** : multiplie la mise des blinds selon l'ante
  - Facile : x0,6
  - Normal : comme le jeu de base
  - Exponentiel : x1,5 de plus à chaque ante (x17 à l'ante 8)
  - Factoriel : racine de ante! (x200 à l'ante 8)
  - Cauchemar : ante! (x40 320 à l'ante 8)
- **Synchro Boss** : chacun attend que tout le monde soit arrivé avant de lancer le Boss, pour que la partie avance au rythme de tous

Changer un réglage remet tout le monde à « pas prêt ». La partie démarre quand tous les joueurs, hôte compris, sont prêts.

En jeu, le panneau sous les consommables montre en direct ce que fait chaque joueur : ante, blind, score, boutique ou attente du Boss.
Le bouton « - » le replie, et **TAB** (ou le bouton TAB) ouvre le tableau complet.

## Publier une version

C'est automatique. Pour sortir une nouvelle version :
1. Mets le même numéro de version à trois endroits : `BalatroMulti/BalatroMulti.json`,
   `BalatroMulti/main.lua` et `server/src/main.rs` (constante `VERSION`).
2. Envoie sur `main`.

GitHub Actions voit qu'il n'existe pas encore de release pour ce numéro : il compile le serveur et l'installeur
pour Windows, Mac et Linux, crée le tag `vX.Y.Z` et publie la release avec `BalatroMulti.zip` et les installeurs.
Si le numéro n'a pas changé, il ne fait rien. Tes amis n'ont qu'à cliquer sur **Mettre à jour** dans l'installeur.

L'installeur sait tout seul dans quel dépôt chercher les mises à jour : GitHub le lui indique au moment de la compilation.

## Installer (les joueurs)

Télécharge l'installeur de ton système dans la dernière release, lance-le, puis clique sur **Installer**.
L'app détecte Balatro dans Steam, installe Lovely et Steamodded s'il le faut, puis le mod.
**Jouer** lance le jeu, et **Désinstaller** retire le mod (et les prérequis si la case est cochée).

- **Windows** : SmartScreen peut afficher « Éditeur inconnu ». Clique sur « Informations complémentaires », puis « Exécuter quand même ».
- **Mac** : dans le Terminal, `chmod +x BalatroMulti-Installeur-macos && xattr -d com.apple.quarantine BalatroMulti-Installeur-macos`,
  puis lance-le. Sur Mac, il faut lancer le jeu avec le bouton **Jouer** (Lovely ne passe pas par Steam).
- **Linux** (Proton) : `chmod +x BalatroMulti-Installeur-linux`, puis ajoute l'option de lancement Steam affichée
  par l'installeur (`WINEDLLOVERRIDES=...`).

Si Balatro n'est pas trouvé, colle le chemin de son dossier
(Steam > clic droit sur Balatro > Gérer > Parcourir les fichiers locaux).

## Jouer

- Un bouton **MULTIJOUEUR** apparaît en haut à droite du menu principal.
- **Héberger** : « Lancer et entrer » démarre le serveur (une fenêtre de console s'ouvre, laisse-la ouverte)
  et te connecte. Le serveur s'arrête tout seul quand tout le monde est parti.
- **Rejoindre** : entre l'IP de l'hôte. Le bouton « Coller » récupère l'IP copiée, et `ip:port` marche aussi.
- Dans le lobby, l'hôte choisit le mode et le nombre de vies, puis lance quand tout le monde est prêt.
- En jeu, **TAB** affiche le tableau des scores.

**Par Internet**, rien à configurer. Comme Lumen TeX, la connexion est pair-à-pair, avec un **code de salon** :
- l'hôte clique sur **Héberger**, et le lobby affiche un code du genre `NHA6-HPBE-3BPN-JKVY`, avec un bouton **Copier** ;
- ses amis collent ce code dans **Rejoindre**, et c'est tout.

Sous le capot, [iroh](https://github.com/n0-computer/iroh) relie les PC directement en perçant les box. Quand c'est
impossible, il passe par des relais publics sur le port HTTPS (443), donc rien à ouvrir sur la box et pas de souci
d'adresse IP partagée. Côté ami, le mod lance un petit pont local (`bmulti-server --join CODE`), qui s'arrête tout seul
à la déconnexion. Si Windows demande l'autorisation pour `bmulti-server`, il faut cliquer sur **Autoriser**.

Sur le même Wi-Fi, l'adresse IP de l'hôte marche aussi dans **Rejoindre**.

**Tester seul** : dans Héberger, active « Mode test 1 joueur ».

## Développement

- Compiler : `cargo build --release` (le workspace contient le serveur et l'installeur)
- Tests : `cargo test`
- Serveur à la main : `bmulti-server --port 7777` (options `--allow-solo`, `--exit-when-empty`, `--no-salon`, `--away-grace SECONDES`). Pont vers un salon : `bmulti-server --join CODE --listen 47790`
- Protocole : TCP, un objet JSON par ligne, avec un champ `type`.
  - Jeu → serveur : `hello`, `set_ready`, `set_team`, `set_deck`, `set_mode`, `set_lives`, `set_difficulty`, `set_sync`, `set_trades`, `set_team_jokers`, `start`, `watch`, `board`, `trade_offer`, `trade_answer`, `trade_counter`, `trade_counter_answer`, `trade_give`, `trade_cancel`, `jokers`, `live`, `boss_ready`, `boss_result`, `blind_lost`, `game_over`
  - Serveur → jeu : `welcome`, `state`, `start`, `event`, `live`, `boss_go`, `team_boss`, `trade_offer`, `trade_sent`, `trade_counter`, `trade_counter_sent`, `trade_confirm`, `trade_refused`, `trade_cancelled`, `trade_receive`, `team_jokers`, `watchers`, `board`, `eliminated`, `game_end`, `error`

Police de l'installeur : Pixelify Sans, sous licence SIL Open Font License (`installer/assets/OFL.txt`).

## À venir

- Mode difficile avec des jokers plus puissants
