-- Balatro Multi : point d'entrée du mod.
-- (On utilise BMULTI et pas MP pour ne pas entrer en conflit avec le mod Balatro Multiplayer.)
BMULTI = BMULTI or {}
BMULTI.VERSION = "0.8.0"
BMULTI.mod = SMODS.current_mod
BMULTI.cfg = SMODS.current_mod.config

BMULTI.json = SMODS.load_file("json.lua")()
BMULTI.net = SMODS.load_file("net.lua")()
BMULTI.ui = SMODS.load_file("ui.lua")()
SMODS.load_file("game.lua")()
SMODS.load_file("trade.lua")()
SMODS.load_file("teamjokers.lua")()
SMODS.load_file("spectate.lua")()
