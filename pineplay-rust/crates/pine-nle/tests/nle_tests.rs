use pine_nle::{
    compile_timeline, generate_svg_scene, parse_audio_stderr, parse_ffprobe_json, parse_scdet_stderr,
    parse_worker_line, render_motion_graphics, AudioMixConfig, CaptionStyle, CaptionTrack,
    EffectKind, MotionGraphicsRequest, MotionTemplate, PromptToVideoRequest, RenderPreset,
    SfxEvent, TimelineProject, TrackKind,
};
use serde_json::json;

#[test]
fn compiles_timeline_with_sculta_png_motion_clip_and_loudnorm() {
    let mut project = TimelineProject::new("PineDemo", "1920x1080", 30, "16:9");
    let main_id = project.add_clip(TrackKind::Video, "D:/clips/main.mp4", 0.0, 12.0, 0.0);
    let _sculta_png_id = project.add_clip(TrackKind::Broll, "D:/out/flange.png", 0.0, 4.0, 2.0);
    let _motion_id = project.add_clip(TrackKind::Broll, "D:/out/lower_third.mp4", 0.0, 5.0, 6.0);
    let voice_id = project.add_clip(TrackKind::Audio, "D:/audio/voice.wav", 0.0, 12.0, 0.0);

    assert!(project.apply_effect(&main_id, EffectKind::ZoomKeyframe, json!({"to": 1.15})));
    assert!(project.apply_effect(&main_id, EffectKind::LutGrade, json!({"contrast": 1.08, "saturation": 1.15})));
    assert!(project.apply_effect(&main_id, EffectKind::TransitionFade, json!({"duration_sec": 0.5})));
    assert!(project.apply_effect(&voice_id, EffectKind::JCut, json!({"lead_sec": 0.3})));

    project.captions = Some(CaptionTrack {
        style: CaptionStyle::CapcutBold,
        srt_path: "D:/clips/sub.srt".into(),
        highlight_keywords: true,
    });
    project.audio_mix = Some(AudioMixConfig {
        bgm_path: "D:/audio/bgm.mp3".into(),
        ducking_db: -14.0,
        target_lufs: -14.0,
        sfx_events: vec![SfxEvent {
            at_sec: 2.0,
            sfx_name: "whoosh".into(),
            gain_db: -4.0,
        }],
    });

    // Master NVENC 1080p
    let master = compile_timeline(&project, "D:/out/final.mp4", RenderPreset::MasterNvenc1080p, true)
        .expect("master compile must succeed");
    assert!(master.uses_nvenc);
    assert!(master.args.contains(&"h264_nvenc".to_string()));
    assert!(master.fallback_args.contains(&"libx264".to_string()));
    assert!(master.args.contains(&"-loop".to_string()));
    assert!(master.filter_complex.contains("overlay="));
    assert!(master.filter_complex.contains("loudnorm=I=-14:TP=-1.5:LRA=11"));
    assert!(master.filter_complex.contains("subtitles="));
    assert!(master.filter_complex.contains("zoompan="));

    // Proxy preview
    let proxy = compile_timeline(&project, "D:/out/proxy.mp4", RenderPreset::ProxyPreview, true)
        .expect("proxy compile must succeed");
    assert!(!proxy.uses_nvenc);
    assert!(proxy.args.contains(&"ultrafast".to_string()));
    assert!(proxy.args.contains(&"-threads".to_string()));
    assert!(proxy.filter_complex.contains("scale=854:480"));
}

#[test]
fn srt_to_ass_highlights_vietnamese_keywords() {
    let project = TimelineProject::new("SubTest", "1080x1920", 30, "9:16");
    let srt = "1\n00:00:01,000 --> 00:00:03,500\nXin chào PinePlay 2026 rất nhanh\n";
    let ass = project.srt_to_ass(srt, CaptionStyle::CapcutBold, true);
    assert!(ass.contains("PlayResX: 1080"));
    assert!(ass.contains("PlayResY: 1920"));
    assert!(ass.contains(r"{\c&H0000D7FF&}PinePlay{\r}"));
    assert!(ass.contains(r"{\c&H0000D7FF&}2026{\r}"));
}

#[test]
fn generates_valid_svg_for_all_6_motion_templates() {
    let templates = [
        MotionTemplate::TiktokCaptions,
        MotionTemplate::PodcastWaveform,
        MotionTemplate::LowerThird,
        MotionTemplate::TitleCard,
        MotionTemplate::LottieOverlay,
        MotionTemplate::CustomSvgScene,
    ];
    for tpl in templates {
        let req = MotionGraphicsRequest {
            template: tpl,
            aspect_ratio: "9:16".into(),
            duration_sec: 5.0,
            fps: 30,
            params: json!({"title": "Tiêu đề tiếng Việt", "subtitle": "Kiểm thử SVG"}),
            output_path: "out/test.svg".into(),
        };
        let svg = generate_svg_scene(&req);
        assert!(svg.contains("<svg"), "missing <svg for {tpl:?}");
        assert!(svg.contains("Tiêu đề tiếng Việt"), "missing Vietnamese text for {tpl:?}");
    }
}

#[tokio::test]
async fn motion_graphics_render_writes_svg_gracefully_without_fframes() {
    let tmp = tempfile::tempdir().unwrap();
    let out_svg = tmp.path().join("intro.svg");
    let req = MotionGraphicsRequest {
        template: MotionTemplate::TitleCard,
        aspect_ratio: "16:9".into(),
        duration_sec: 3.0,
        fps: 30,
        params: json!({"title": "PinePlay v0.8.2"}),
        output_path: out_svg.to_string_lossy().into_owned(),
    };
    let res = render_motion_graphics(&req).await.unwrap();
    assert!(res.ok);
    assert!(std::path::Path::new(&res.svg_path).exists());
    let content = std::fs::read_to_string(&res.svg_path).unwrap();
    assert!(content.contains("PinePlay v0.8.2"));
}

#[test]
fn parses_ffprobe_scdet_and_audio_outputs() {
    let probe_json = r#"{
        "format": {"duration": "42.5"},
        "streams": [
            {"codec_type": "video", "codec_name": "h264", "width": 1920, "height": 1080, "r_frame_rate": "30000/1001"},
            {"codec_type": "audio", "codec_name": "aac"}
        ]
    }"#;
    let (dur, w, h, fps, vcodec, acodec) = parse_ffprobe_json(probe_json).unwrap();
    assert!((dur - 42.5).abs() < 0.01);
    assert_eq!((w, h), (1920, 1080));
    assert!((fps - 29.97).abs() < 0.05);
    assert_eq!(vcodec.as_deref(), Some("h264"));
    assert_eq!(acodec.as_deref(), Some("aac"));

    let sc_stderr = "[scdet @ 0x1] lavfi.scd.score: 18.42, lavfi.scd.time: 3.20\n[scdet @ 0x1] lavfi.scd.score: 25.10, lavfi.scd.time: 10.50\n";
    let cuts = parse_scdet_stderr(sc_stderr);
    assert_eq!(cuts.len(), 2);
    assert!((cuts[1].time_sec - 10.5).abs() < 0.001);

    let aud_stderr = "[Parsed_ebur128_0] t: 2.0  M: -9.5 S: -12.0\nI: -14.2 LUFS\nPeak level dB: -1.1\n";
    let (peaks, lufs) = parse_audio_stderr(aud_stderr);
    assert_eq!(lufs, Some(-14.2));
    assert_eq!(peaks.len(), 2);
}

#[test]
fn parses_prompt_to_video_worker_jsonl_and_request_serde() {
    let req = PromptToVideoRequest {
        mode: "prompt".into(),
        prompt: "5 mẹo dựng video".into(),
        voice: "vi-VN-HoaiMyNeural".into(),
        aspect_ratio: "9:16".into(),
        output_path: "out/ai.mp4".into(),
        script_text: None,
        source_video: None,
        rate: Some("+10%".into()),
        pitch: Some("+0Hz".into()),
        subtitle_style: Some("tiktok".into()),
        broll_paths: vec![],
        bgm_path: None,
        preset: Some("proxy_preview".into()),
        ollama_url: None,
        ollama_model: None,
        ffmpeg_threads: Some(4),
    };
    let s = serde_json::to_string(&req).unwrap();
    assert!(s.contains("vi-VN-HoaiMyNeural"));
    assert!(s.contains("ffmpeg_threads"));

    let (p, r) = parse_worker_line(r#"{"type":"progress","step":"tts","percent":35,"message":"TTS..."}"#);
    assert!(r.is_none());
    assert_eq!(p.unwrap().step, "tts");

    let (p2, r2) = parse_worker_line(r#"{"type":"result","ok":true,"output_path":"out/ai.mp4","audio_path":"out/ai.mp3","duration_sec":4.2,"tts_engine":"edge-tts (en-US-AriaNeural)","fallback_warning":"Tạm dùng en-US-AriaNeural"}"#);
    assert!(p2.is_none());
    let res = r2.unwrap();
    assert!(res.ok);
    assert_eq!(res.output_path.as_deref(), Some("out/ai.mp4"));
    assert_eq!(res.tts_engine.as_deref(), Some("edge-tts (en-US-AriaNeural)"));
    assert!(res.fallback_warning.unwrap().contains("en-US-AriaNeural"));
}
