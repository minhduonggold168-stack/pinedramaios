pub mod analyze;
pub mod ffmpeg;
pub mod motion;
pub mod prompt_video;
pub mod timeline;

pub use analyze::{
    parse_audio_stderr, parse_ffprobe_json, parse_scdet_stderr, run_video_analyze, AudioPeak,
    SceneCut, TranscriptSegment, VideoAnalyzeRequest, VideoDossier,
};
pub use ffmpeg::{
    compile_timeline, compile_timeline_with_threads, detect_nvenc, execute_render,
    FfmpegCommandSpec, RenderPreset,
};
pub use motion::{
    generate_svg_scene, is_fframes_on_path, render_motion_graphics, MotionGraphicsRequest,
    MotionGraphicsResult, MotionTemplate,
};
pub use prompt_video::{
    parse_worker_line, run_prompt_to_video, PromptToVideoProgress, PromptToVideoRequest,
    PromptToVideoResult,
};
pub use timeline::{
    AudioMixConfig, CaptionStyle, CaptionTrack, EffectKind, SfxEvent, TimelineClip, TimelineEffect,
    TimelineProject, TrackKind,
};

use thiserror::Error;

#[derive(Debug, Error)]
pub enum NleError {
    #[error("Thiếu dữ liệu đầu vào: {0}")]
    InvalidInput(String),
    #[error("Lỗi I/O: {0}")]
    Io(#[from] std::io::Error),
    #[error("Lỗi chạy lệnh `{cmd}`: {message}")]
    CommandFailed { cmd: String, message: String },
    #[error("Lỗi JSON: {0}")]
    Json(#[from] serde_json::Error),
}
