use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum TrackKind {
    Video,
    Audio,
    Broll,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum EffectKind {
    ZoomKeyframe,
    BlurMask,
    LutGrade,
    JCut,
    LCut,
    SpeedRamp,
    TransitionFade,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CaptionStyle {
    CapcutBold,
    Documentary,
    Minimal,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TimelineEffect {
    pub effect: EffectKind,
    #[serde(default)]
    pub params: Value,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TimelineClip {
    pub clip_id: String,
    pub track: TrackKind,
    pub source: String,
    pub in_sec: f64,
    pub out_sec: f64,
    pub at_sec: f64,
    #[serde(default)]
    pub effects: Vec<TimelineEffect>,
}

impl TimelineClip {
    pub fn duration_sec(&self) -> f64 {
        (self.out_sec - self.in_sec).max(0.1)
    }

    pub fn is_still_image(&self) -> bool {
        let lower = self.source.to_ascii_lowercase();
        lower.ends_with(".png")
            || lower.ends_with(".jpg")
            || lower.ends_with(".jpeg")
            || lower.ends_with(".webp")
            || lower.ends_with(".svg")
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CaptionTrack {
    pub style: CaptionStyle,
    pub srt_path: String,
    pub highlight_keywords: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SfxEvent {
    pub at_sec: f64,
    pub sfx_name: String,
    pub gain_db: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AudioMixConfig {
    pub bgm_path: String,
    pub ducking_db: f64,
    pub target_lufs: f64,
    #[serde(default)]
    pub sfx_events: Vec<SfxEvent>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TimelineProject {
    pub project_name: String,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub aspect_ratio: String,
    pub clips: Vec<TimelineClip>,
    pub captions: Option<CaptionTrack>,
    pub audio_mix: Option<AudioMixConfig>,
}

impl TimelineProject {
    pub fn new(project_name: impl Into<String>, resolution: &str, fps: u32, aspect_ratio: &str) -> Self {
        let (width, height) = parse_resolution(resolution).unwrap_or((1920, 1080));
        Self {
            project_name: project_name.into(),
            width,
            height,
            fps,
            aspect_ratio: aspect_ratio.to_string(),
            clips: Vec::new(),
            captions: None,
            audio_mix: None,
        }
    }

    pub fn add_clip(&mut self, track: TrackKind, source: impl Into<String>, in_sec: f64, out_sec: f64, at_sec: f64) -> String {
        let clip_id = format!("clip_{}", self.clips.len() + 1);
        self.clips.push(TimelineClip {
            clip_id: clip_id.clone(),
            track,
            source: source.into(),
            in_sec: in_sec.max(0.0),
            out_sec: out_sec.max(in_sec + 0.1),
            at_sec: at_sec.max(0.0),
            effects: Vec::new(),
        });
        clip_id
    }

    pub fn apply_effect(&mut self, clip_id: &str, effect: EffectKind, params: Value) -> bool {
        if let Some(clip) = self.clips.iter_mut().find(|c| c.clip_id == clip_id) {
            clip.effects.push(TimelineEffect { effect, params });
            return true;
        }
        false
    }

    pub fn total_duration_sec(&self) -> f64 {
        self.clips
            .iter()
            .map(|c| c.at_sec + c.duration_sec())
            .fold(0.0_f64, f64::max)
            .max(1.0)
    }

    pub fn to_ass_header(&self, style: CaptionStyle) -> String {
        let (font_size, bold, primary_colour, outline) = match style {
            CaptionStyle::CapcutBold => (68, -1, "&H0000F5FF", 4),
            CaptionStyle::Documentary => (44, 0, "&H00FFFFFF", 2),
            CaptionStyle::Minimal => (38, 0, "&H00F2F2F2", 1),
        };
        format!(
            "[Script Info]\nScriptType: v4.00+\nPlayResX: {}\nPlayResY: {}\n\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,Segoe UI,{font_size},{primary_colour},&H00FFFFFF,&H00000000,&H80000000,{bold},0,0,0,100,100,0,0,1,{outline},1,2,40,40,60,1\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n",
            self.width, self.height
        )
    }

    pub fn srt_to_ass(&self, srt_content: &str, style: CaptionStyle, highlight_keywords: bool) -> String {
        let mut ass = self.to_ass_header(style);
        for block in srt_content.replace("\r\n", "\n").split("\n\n") {
            let lines: Vec<&str> = block.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
            if lines.len() < 2 {
                continue;
            }
            let ts_idx = if lines[0].contains("-->") { 0 } else { 1 };
            if ts_idx >= lines.len() || !lines[ts_idx].contains("-->") {
                continue;
            }
            let Some((s_raw, e_raw)) = lines[ts_idx].split_once("-->") else {
                continue;
            };
            let start = srt_ts_to_ass_ts(s_raw.trim());
            let end = srt_ts_to_ass_ts(e_raw.trim());
            let mut text = lines[ts_idx + 1..].join(r"\N");
            if highlight_keywords {
                let words: Vec<String> = text
                    .split(' ')
                    .map(|w| {
                        let clean_len = w.chars().filter(|c| c.is_alphanumeric()).count();
                        if clean_len >= 6 || w.chars().any(|c| c.is_ascii_digit()) {
                            format!(r"{{\c&H0000D7FF&}}{w}{{\r}}")
                        } else {
                            w.to_string()
                        }
                    })
                    .collect();
                text = words.join(" ");
            }
            ass.push_str(&format!("Dialogue: 0,{start},{end},Default,,0,0,0,,{text}\n"));
        }
        ass
    }
}

fn srt_ts_to_ass_ts(raw: &str) -> String {
    let normalized = raw.replace(',', ".");
    let parts: Vec<&str> = normalized.split(':').collect();
    if parts.len() != 3 {
        return "0:00:00.00".to_string();
    }
    let h: u32 = parts[0].parse().unwrap_or(0);
    let m: u32 = parts[1].parse().unwrap_or(0);
    let sec_parts: Vec<&str> = parts[2].split('.').collect();
    let s: u32 = sec_parts[0].parse().unwrap_or(0);
    let ms: u32 = sec_parts
        .get(1)
        .and_then(|v| v.chars().take(2).collect::<String>().parse::<u32>().ok())
        .unwrap_or(0);
    format!("{h}:{m:02}:{s:02}.{ms:02}")
}

pub fn parse_resolution(res: &str) -> Option<(u32, u32)> {
    let (w, h) = res.split_once('x')?;
    Some((w.trim().parse().ok()?, h.trim().parse().ok()?))
}
