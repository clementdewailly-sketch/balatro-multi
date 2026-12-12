# Balatro Multi 0.1.0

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

Tout le monde joue la même seed avec le Deck rouge. À la fin de chaque Boss Blind, chaque joueur envoie son score.
Quand tous les joueurs encore en vie ont fini le boss de l'ante, **le plus petit score perd une vie**.
En équipe, c'est la moyenne de l'équipe qui compte, et les vies sont partagées.
Perdre sa run élimine le joueur. Le dernier joueur ou la dernière équipe en vie gagne.

## Publier une version (toi)

1. Crée un dépôt GitHub (par exemple `balatro-multi`) et pousse tout ce dossier dedans.
2. Mets le même numéro de version à trois endroits : `BalatroMulti/BalatroMulti.json`,
   `BalatroMulti/main.lua` et `server/src/main.rs` (constante `VERSION`).
3. Crée et pousse le tag :
   ```
   git tag v0.1.0
   git push origin v0.1.0
   ```
4. GitHub Actions compile le serveur et l'installeur pour les 3 systèmes, puis crée la release avec :
   `BalatroMulti.zip` (le mod avec les serveurs déjà compilés) et `BalatroMulti-Installeur-windows.exe`,
   `-macos`, `-linux`.

L'installeur sait tout seul dans quel dépôt chercher les mises à jour : GitHub le lui indique au moment de la compilation.
Pour une nouvelle version, change les numéros, pousse un nouveau tag (`v0.2.0`), et tes amis n'ont qu'à cliquer
sur **Mettre à jour**.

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

**Par Internet**, le plus simple est un VPN de jeu (Radmin VPN, ZeroTier, Tailscale). Sinon, l'hôte ouvre le port
TCP 7777 sur sa box.

**Tester seul** : dans Héberger, active « Mode test 1 joueur ».

## Développement

- Compiler : `cargo build --release` (le workspace contient le serveur et l'installeur)
- Tests : `cargo test`
- Serveur à la main : `bmulti-server --port 7777` (options `--allow-solo` et `--exit-when-empty`)
- Protocole : TCP, un objet JSON par ligne, avec un champ `type`.
  - Jeu → serveur : `hello`, `set_ready`, `set_team`, `set_mode`, `set_lives`, `start`, `boss_result`, `game_over`
  - Serveur → jeu : `welcome`, `state`, `start`, `event`, `eliminated`, `game_end`, `error`

Police de l'installeur : Pixelify Sans, sous licence SIL Open Font License (`installer/assets/OFL.txt`).

## À venir

- Mode difficile avec des jokers plus puissants
