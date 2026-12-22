#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    pineplay_tauri_lib::run();
}
