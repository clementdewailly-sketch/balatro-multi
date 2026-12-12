// Pas de fenêtre de console sous Windows.
#![cfg_attr(windows, windows_subsystem = "windows")]

mod ops;
mod paths;

use eframe::egui::{self, Color32, FontId, Pos2, Rect, RichText, Sense, Stroke, Vec2};
use paths::{os, Os};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

// Palette inspirée de Balatro.
const RED: Color32 = Color32::from_rgb(254, 95, 85);
const BLUE: Color32 = Color32::from_rgb(0, 157, 255);
const GREEN: Color32 = Color32::from_rgb(75, 194, 146);
const ORANGE: Color32 = Color32::from_rgb(253, 162, 0);
const GOLD: Color32 = Color32::from_rgb(234, 192, 88);
const PURPLE: Color32 = Color32::from_rgb(136, 103, 165);
const PANEL: Color32 = Color32::from_rgb(55, 66, 68);
const PANEL_DARK: Color32 = Color32::from_rgb(30, 38, 40);
const BORDER: Color32 = Color32::from_rgb(98, 113, 116);
const SHADOW: Color32 = Color32::from_rgb(18, 24, 26);
const TEXT_DIM: Color32 = Color32::from_rgb(160, 170, 172);
// Les trois verts du fond "tapis de jeu".
const FELT: [Color32; 3] = [Color32::from_rgb(28, 58, 50), Color32::from_rgb(35, 72, 61), Color32::from_rgb(44, 88, 73)];
const PIXEL: f32 = 8.0;

fn darken(c: Color32, f: f32) -> Color32 {
    Color32::from_rgb((c.r() as f32 * f) as u8, (c.g() as f32 * f) as u8, (c.b() as f32 * f) as u8)
}
fn lighten(c: Color32) -> Color32 {
    let l = |v: u8| (v as f32 + (255.0 - v as f32) * 0.18) as u8;
    Color32::from_rgb(l(c.r()), l(c.g()), l(c.b()))
}

fn setup_style(ctx: &egui::Context) {
    let mut fonts = egui::FontDefinitions::default();
    fonts.font_data.insert("pixel".into(), Arc::new(egui::FontData::from_static(include_bytes!("../assets/PixelifySans-400.ttf"))));
    fonts.font_data.insert("pixel_bold".into(), Arc::new(egui::FontData::from_static(include_bytes!("../assets/PixelifySans-700.ttf"))));
    // La police pixel d'abord ; celles d'egui restent en secours pour les symboles.
    for fam in [egui::FontFamily::Proportional, egui::FontFamily::Monospace] {
        fonts.families.get_mut(&fam).unwrap().insert(0, "pixel".into());
    }
    let mut bold = vec!["pixel_bold".to_string()];
    bold.extend(fonts.families[&egui::FontFamily::Proportional].iter().cloned());
    fonts.families.insert(egui::FontFamily::Name("bold".into()), bold);
    ctx.set_fonts(fonts);

    let mut style = (*ctx.style()).clone();
    use egui::TextStyle::*;
    style.text_styles = [
        (Small, FontId::proportional(14.0)),
        (Body, FontId::proportional(17.0)),
        (Button, FontId::proportional(16.0)),
        (Heading, FontId::new(26.0, bold_family())),
        (Monospace, FontId::monospace(15.0)),
    ]
    .into();
    style.spacing.item_spacing = egui::vec2(8.0, 6.0);

    let v = &mut style.visuals;
    *v = egui::Visuals::dark();
    v.panel_fill = Color32::TRANSPARENT;
    v.extreme_bg_color = PANEL_DARK; // champs de texte
    v.selection.bg_fill = RED;
    v.override_text_color = Some(Color32::WHITE);
    for w in [&mut v.widgets.inactive, &mut v.widgets.hovered, &mut v.widgets.active] {
        w.corner_radius = 4.0.into();
        w.bg_stroke = Stroke::NONE;
    }
    v.widgets.inactive.weak_bg_fill = PANEL_DARK;
    v.widgets.inactive.bg_fill = PANEL_DARK;
    v.widgets.hovered.weak_bg_fill = BORDER;
    v.widgets.hovered.bg_fill = BORDER;
    v.widgets.active.weak_bg_fill = RED;
    v.widgets.active.bg_fill = RED;
    ctx.set_style(style);
}

fn bold_family() -> egui::FontFamily {
    egui::FontFamily::Name("bold".into())
}

/// Texte avec l'ombre portée typique de Balatro.
fn shadow_text(p: &egui::Painter, pos: Pos2, anchor: egui::Align2, text: &str, font: FontId, colour: Color32, depth: f32) {
    p.text(pos + Vec2::splat(depth), anchor, text, font.clone(), Color32::from_black_alpha(150));
    p.text(pos, anchor, text, font, colour);
}

/// Fond animé façon tapis de Balatro, dessiné en gros pixels.
fn paint_background(ctx: &egui::Context) {
    let rect = ctx.screen_rect();
    let p = ctx.layer_painter(egui::LayerId::background());
    let t = ctx.input(|i| i.time) as f32 * 0.25;
    let (cols, rows) = ((rect.width() / PIXEL).ceil() as i32, (rect.height() / PIXEL).ceil() as i32);
    for row in 0..rows {
        let y = row as f32;
        // On regroupe les pixels voisins de même couleur pour dessiner moins de rectangles.
        let mut run_start = 0;
        let mut run_col = None;
        for col in 0..=cols {
            let shade = if col < cols {
                let x = col as f32;
                let v = (x * 0.06 + (y * 0.05 + t).sin() * 2.2).sin() + (y * 0.07 - x * 0.025 + t * 0.7).sin();
                Some(((v + 2.0) / 4.0 * 3.0).clamp(0.0, 2.99) as usize)
            } else {
                None
            };
            if shade != run_col {
                if let Some(c) = run_col {
                    let min = Pos2::new(rect.left() + run_start as f32 * PIXEL, rect.top() + y * PIXEL);
                    let size = Vec2::new((col - run_start) as f32 * PIXEL, PIXEL);
                    p.rect_filled(Rect::from_min_size(min, size), 0.0, FELT[c]);
                }
                run_start = col;
                run_col = shade;
            }
        }
    }
    ctx.request_repaint_after(std::time::Duration::from_millis(80));
}

/// Titre dont les lettres ondulent comme les textes de Balatro.
fn wobbly_title(ui: &mut egui::Ui, text: &str, size: f32, colour: Color32) {
    let font = FontId::new(size, bold_family());
    let t = ui.input(|i| i.time) as f32;
    let widths: Vec<f32> = text
        .chars()
        .map(|c| ui.fonts(|f| f.glyph_width(&font, c)))
        .collect();
    let total: f32 = widths.iter().sum();
    let (rect, _) = ui.allocate_exact_size(egui::vec2(ui.available_width(), size + 10.0), Sense::hover());
    let p = ui.painter();
    let mut x = rect.center().x - total / 2.0;
    for (i, c) in text.chars().enumerate() {
        let dy = (t * 2.5 + i as f32 * 0.45).sin() * 2.5;
        let pos = Pos2::new(x, rect.top() + 4.0 + dy);
        shadow_text(p, pos, egui::Align2::LEFT_TOP, &c.to_string(), font.clone(), colour, 3.0);
        x += widths[i];
    }
}

/// Bouton en relief : une ombre foncée dessous, il s'enfonce quand on clique.
fn pixel_button(ui: &mut egui::Ui, text: &str, colour: Color32, size: Vec2, enabled: bool) -> bool {
    const DEPTH: f32 = 5.0;
    let (rect, resp) = ui.allocate_exact_size(size + egui::vec2(0.0, DEPTH), Sense::click());
    let hovered = enabled && resp.hovered();
    let pressed = enabled && resp.is_pointer_button_down_on();
    if hovered {
        ui.ctx().set_cursor_icon(egui::CursorIcon::PointingHand);
    }
    let base = if !enabled { Color32::from_rgb(90, 100, 102) } else if hovered { lighten(colour) } else { colour };
    let face = Rect::from_min_size(rect.min + egui::vec2(0.0, if pressed { DEPTH - 1.0 } else { 0.0 }), size);
    let p = ui.painter();
    p.rect_filled(Rect::from_min_size(rect.min + egui::vec2(0.0, DEPTH), size), 6.0, darken(base, 0.55));
    p.rect_filled(face, 6.0, base);
    let text_colour = if enabled { Color32::WHITE } else { Color32::from_rgb(170, 176, 178) };
    shadow_text(p, face.center(), egui::Align2::CENTER_CENTER, text, FontId::new(20.0, bold_family()), text_colour, 2.0);
    resp.clicked() && enabled
}

/// Panneau sombre avec bordure, ombre dure et étiquette de couleur.
fn card(ui: &mut egui::Ui, label: &str, colour: Color32, add: impl FnOnce(&mut egui::Ui)) {
    egui::Frame::new()
        .fill(PANEL)
        .stroke(Stroke::new(2.0_f32, BORDER))
        .corner_radius(8.0_f32)
        .inner_margin(12.0_f32)
        .shadow(egui::Shadow { offset: [0, 5], blur: 0, spread: 0, color: SHADOW })
        .show(ui, |ui| {
            ui.set_width(ui.available_width());
            tag(ui, label, colour, None);
            ui.add_space(2.0);
            add(ui);
        });
    ui.add_space(8.0);
}

/// Petite étiquette colorée, comme les tags de Balatro.
fn tag(ui: &mut egui::Ui, text: &str, colour: Color32, min_width: Option<f32>) {
    let font = FontId::new(15.0, bold_family());
    let text_w = ui.fonts(|f| f.layout_no_wrap(text.to_string(), font.clone(), Color32::WHITE).size().x);
    let size = egui::vec2((text_w + 18.0).max(min_width.unwrap_or(0.0)), 22.0);
    let (rect, _) = ui.allocate_exact_size(size + egui::vec2(0.0, 3.0), Sense::hover());
    let face = Rect::from_min_size(rect.min, size);
    let p = ui.painter();
    p.rect_filled(face.translate(egui::vec2(0.0, 3.0)), 4.0, darken(colour, 0.5));
    p.rect_filled(face, 4.0, colour);
    shadow_text(p, face.center(), egui::Align2::CENTER_CENTER, text, font, Color32::WHITE, 1.5);
}

/// Ce que partagent l'interface et les tâches en arrière-plan.
#[derive(Default)]
struct Shared {
    busy: bool,
    log: Vec<String>,
    latest: Option<String>,
    latest_err: Option<String>,
    refresh: bool,
}

#[derive(Default)]
struct Status {
    lovely: bool,
    smods: bool,
    mod_version: Option<String>,
}

struct App {
    game: String,
    mods: String,
    remove_prereqs: bool,
    status: Status,
    shared: Arc<Mutex<Shared>>,
}

impl App {
    fn new(cc: &eframe::CreationContext) -> Self {
        setup_style(&cc.egui_ctx);
        let found = paths::detect();
        let show = |p: Option<PathBuf>| p.map(|p| p.display().to_string()).unwrap_or_default();
        let mut app = App {
            game: show(found.game_dir),
            mods: show(found.mods_dir),
            remove_prereqs: false,
            status: Status::default(),
            shared: Arc::new(Mutex::new(Shared::default())),
        };
        app.refresh_status();
        app.check_latest(cc.egui_ctx.clone());
        app
    }

    fn game_dir(&self) -> PathBuf {
        PathBuf::from(self.game.trim())
    }
    fn mods_dir(&self) -> PathBuf {
        PathBuf::from(self.mods.trim())
    }

    fn refresh_status(&mut self) {
        let (game, mods) = (self.game_dir(), self.mods_dir());
        self.status = Status {
            lovely: !self.game.trim().is_empty() && ops::lovely_installed(&game),
            smods: ops::smods_dir(&mods).is_some(),
            mod_version: ops::mod_version(&mods),
        };
    }

    fn check_latest(&self, ctx: egui::Context) {
        let shared = self.shared.clone();
        std::thread::spawn(move || {
            let res = ops::latest_mod();
            let mut s = shared.lock().unwrap();
            match res {
                Ok((v, _)) => s.latest = Some(v),
                Err(e) => {
                    s.log.push(format!("✖ Vérification des mises à jour : {e}"));
                    s.latest_err = Some(e);
                }
            }
            ctx.request_repaint();
        });
    }

    /// Lance une tâche en arrière-plan pour ne jamais figer la fenêtre.
    fn run(&self, ctx: &egui::Context, job: impl FnOnce(ops::Log) -> Result<(), String> + Send + 'static) {
        let shared = self.shared.clone();
        let ctx = ctx.clone();
        shared.lock().unwrap().busy = true;
        std::thread::spawn(move || {
            let log = |line: String| {
                shared.lock().unwrap().log.push(line);
                ctx.request_repaint();
            };
            if let Err(e) = job(&log) {
                log(format!("✖ Erreur : {e}"));
            }
            let mut s = shared.lock().unwrap();
            s.busy = false;
            s.refresh = true;
            ctx.request_repaint();
        });
    }

    fn install_all(&self, ctx: &egui::Context, force_prereqs: bool) {
        let (game, mods) = (self.game_dir(), self.mods_dir());
        let need_lovely = force_prereqs || !self.status.lovely;
        let need_smods = force_prereqs || !self.status.smods;
        self.run(ctx, move |log| {
            if need_lovely {
                ops::install_lovely(&game, log)?;
            }
            if need_smods {
                ops::install_steamodded(&mods, log)?;
            }
            ops::install_mod(&mods, log)?;
            log("Tout est prêt, bon jeu ! ✔".into());
            Ok(())
        });
    }
}

fn status_line(ui: &mut egui::Ui, name: &str, state: (&str, Color32), detail: &str) {
    ui.horizontal(|ui| {
        tag(ui, state.0, state.1, Some(70.0));
        ui.label(RichText::new(name).family(bold_family()).size(18.0));
        ui.label(RichText::new(detail).color(TEXT_DIM));
    });
}

impl eframe::App for App {
    fn update(&mut self, ctx: &egui::Context, _frame: &mut eframe::Frame) {
        let (busy, latest, latest_err, log) = {
            let mut s = self.shared.lock().unwrap();
            if std::mem::take(&mut s.refresh) {
                drop(s);
                self.refresh_status();
                s = self.shared.lock().unwrap();
            }
            (s.busy, s.latest.clone(), s.latest_err.clone(), s.log.clone())
        };

        paint_background(ctx);
        egui::CentralPanel::default()
            .frame(egui::Frame::new().inner_margin(18.0_f32))
            .show(ctx, |ui| {
            wobbly_title(ui, "BALATRO MULTI", 46.0, RED);
            ui.vertical_centered(|ui| {
                ui.label(RichText::new("Installeur et mises à jour").color(GOLD).size(18.0));
            });
            ui.add_space(10.0);

            card(ui, "DOSSIERS", BLUE, |ui| {
                let mut changed = false;
                egui::Grid::new("dirs").num_columns(2).spacing([8.0, 6.0]).show(ui, |ui| {
                    ui.label(RichText::new("Jeu").color(TEXT_DIM));
                    changed |= ui.add(egui::TextEdit::singleline(&mut self.game).desired_width(f32::INFINITY)).changed();
                    ui.end_row();
                    ui.label(RichText::new("Mods").color(TEXT_DIM));
                    changed |= ui.add(egui::TextEdit::singleline(&mut self.mods).desired_width(f32::INFINITY)).changed();
                    ui.end_row();
                });
                if ui.small_button("Détecter à nouveau").clicked() {
                    let d = paths::detect();
                    self.game = d.game_dir.map(|p| p.display().to_string()).unwrap_or_default();
                    self.mods = d.mods_dir.map(|p| p.display().to_string()).unwrap_or_default();
                    changed = true;
                }
                if self.game.trim().is_empty() {
                    ui.label(RichText::new("Balatro introuvable : colle le chemin du dossier du jeu (Steam > clic droit > Gérer > Parcourir les fichiers locaux).").color(ORANGE));
                }
                if changed {
                    self.refresh_status();
                }
            });

            card(ui, "ÉTAT", PURPLE, |ui| {
                let ok = ("OK", GREEN);
                let missing = ("ABSENT", RED);
                status_line(ui, "Lovely", if self.status.lovely { ok } else { missing }, "injecteur de mods");
                status_line(ui, "Steamodded", if self.status.smods { ok } else { missing }, "chargeur de mods");
                let installed = self.status.mod_version.clone();
                let (state, detail) = match (&installed, &latest, &latest_err) {
                    (None, Some(v), _) => (missing, format!("dernière version : {v}")),
                    (None, None, _) => (missing, "pas encore installé".to_string()),
                    (Some(i), Some(v), _) if i != v => (("MAJ", ORANGE), format!("{i}  ->  {v} disponible")),
                    (Some(i), Some(_), _) => (ok, format!("version {i}, à jour")),
                    (Some(i), None, Some(_)) => (ok, format!("version {i} (vérification impossible)")),
                    (Some(i), None, None) => (ok, format!("version {i} (vérification...)")),
                };
                status_line(ui, "Balatro Multi", state, &detail);
            });

            let ready = !busy && !self.game.trim().is_empty() && !self.mods.trim().is_empty();
            let w = (ui.available_width() - 16.0) / 3.0;
            ui.horizontal(|ui| {
                let label = if self.status.mod_version.is_some() { "METTRE À JOUR" } else { "INSTALLER" };
                if pixel_button(ui, label, GREEN, egui::vec2(w, 46.0), ready) {
                    self.install_all(ctx, false);
                }
                let can_play = !busy && self.status.mod_version.is_some();
                if pixel_button(ui, "JOUER", BLUE, egui::vec2(w, 46.0), can_play) {
                    if let Err(e) = ops::play(&self.game_dir()) {
                        self.shared.lock().unwrap().log.push(format!("✖ {e}"));
                    }
                }
                if pixel_button(ui, "DÉSINSTALLER", RED, egui::vec2(w, 46.0), ready) {
                    let (game, mods, prereqs) = (self.game_dir(), self.mods_dir(), self.remove_prereqs);
                    self.run(ctx, move |log| ops::uninstall(&mods, &game, prereqs, log));
                }
            });
            ui.horizontal(|ui| {
                ui.checkbox(&mut self.remove_prereqs, "Désinstaller aussi Lovely et Steamodded");
                ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                    if ui.add_enabled(ready, egui::Button::new("Réinstaller les prérequis").small()).clicked() {
                        self.install_all(ctx, true);
                    }
                });
            });
            ui.add_space(8.0);

            if os() == Os::Linux {
                card(ui, "LINUX / PROTON", ORANGE, |ui| {
                    ui.label(RichText::new("Ajoute ceci dans les options de lancement Steam de Balatro :").color(TEXT_DIM));
                    let launch = ops::linux_launch_option(&self.game_dir());
                    ui.horizontal(|ui| {
                        ui.code(&launch);
                        if ui.small_button("Copier").clicked() {
                            ctx.copy_text(launch.clone());
                        }
                    });
                });
            }

            card(ui, "JOURNAL", GOLD, |ui| {
                egui::Frame::new().fill(PANEL_DARK).corner_radius(4.0_f32).inner_margin(8.0_f32).show(ui, |ui| {
                    ui.set_width(ui.available_width());
                    ui.set_min_height(ui.available_height().max(60.0) - 30.0);
                    if busy {
                        ui.horizontal(|ui| {
                            ui.spinner();
                            ui.label(RichText::new("En cours...").color(GOLD));
                        });
                    }
                    egui::ScrollArea::vertical().stick_to_bottom(true).auto_shrink([false, true]).show(ui, |ui| {
                        if log.is_empty() {
                            ui.label(RichText::new("Rien pour l'instant.").color(TEXT_DIM));
                        }
                        for line in &log {
                            let colour = if line.starts_with('✖') { RED } else if line.ends_with('✔') { GREEN } else { Color32::LIGHT_GRAY };
                            ui.label(RichText::new(line).color(colour).monospace());
                        }
                    });
                });
            });
        });
    }
}

fn main() -> eframe::Result {
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("Balatro Multi - Installeur")
            .with_inner_size([660.0, 800.0])
            .with_min_inner_size([600.0, 600.0]),
        ..Default::default()
    };
    eframe::run_native("Balatro Multi - Installeur", options, Box::new(|cc| Ok(Box::new(App::new(cc)))))
}
