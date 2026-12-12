# Balatro Multi 0.3.1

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

Tout le monde joue la même seed, chacun avec le deck qu'il a choisi dans le lobby. À la fin de chaque Boss Blind,
chaque joueur envoie son score. Quand tous les joueurs encore en vie ont fini le boss de l'ante,
**le plus petit score perd une vie**. En équipe, c'est la moyenne de l'équipe qui compte, et les vies sont partagées.
Perdre sa run élimine le joueur. Le dernier joueur ou la dernière équipe en vie gagne.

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

**Par Internet**, rien à configurer dans la plupart des cas. Le serveur demande à la box de l'hôte d'ouvrir le port
tout seul (UPnP, activé par défaut sur la plupart des box), puis affiche l'adresse publique dans le lobby, par exemple
`82.64.12.34:7777`. L'hôte clique sur **Copier** et l'envoie, ses amis la collent dans **Rejoindre**.
Si Windows demande l'autorisation pour le serveur, il faut cliquer sur **Autoriser**.

Si la box refuse (UPnP désactivé) ou si l'opérateur partage l'adresse IP entre plusieurs clients (CGNAT), le serveur
essaie le relais public [bore](https://github.com/ekzhang/bore) (`bore.pub`). Le lobby explique ce qui bloque.
Si rien ne marche, il reste deux solutions :
- un VPN de jeu gratuit comme Radmin VPN : tout le monde rejoint le même réseau, et les amis utilisent l'IP Radmin de l'hôte ;
- ouvrir à la main le port TCP 7777 sur la box, vers le PC de l'hôte.

**Tester seul** : dans Héberger, active « Mode test 1 joueur ».

## Développement

- Compiler : `cargo build --release` (le workspace contient le serveur et l'installeur)
- Tests : `cargo test`
- Serveur à la main : `bmulti-server --port 7777` (options `--allow-solo`, `--exit-when-empty`, `--no-upnp`, `--no-tunnel`, `--tunnel-host HOTE`)
- Protocole : TCP, un objet JSON par ligne, avec un champ `type`.
  - Jeu → serveur : `hello`, `set_ready`, `set_team`, `set_mode`, `set_lives`, `start`, `boss_result`, `game_over`
  - Serveur → jeu : `welcome`, `state`, `start`, `event`, `eliminated`, `game_end`, `error`

Police de l'installeur : Pixelify Sans, sous licence SIL Open Font License (`installer/assets/OFL.txt`).

## À venir

- Mode difficile avec des jokers plus puissants
