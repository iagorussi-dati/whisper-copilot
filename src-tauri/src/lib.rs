pub mod audio;
mod commands;
mod config;
pub mod diarization;
mod llm;
mod summary;
pub mod transcription;

use std::sync::Mutex;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let _ = dotenvy::dotenv();
    env_logger::Builder::from_default_env()
        .filter_level(log::LevelFilter::Info)
        .init();
    let _ = rustls::crypto::ring::default_provider().install_default();

    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_fs::init())
        .manage(Mutex::new(commands::AppState::default()))
        .invoke_handler(tauri::generate_handler![
            commands::list_audio_devices,
            commands::test_device,
            commands::start_monitor,
            commands::stop_monitor,
            commands::validate_groq,
            commands::validate_aws,
            commands::save_config,
            commands::load_config,
            commands::start_meeting,
            commands::stop_meeting,
            commands::generate_summary,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
