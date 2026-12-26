use std::path::Path;

use serde::{Deserialize, Serialize};

use crate::error::PineError;
use crate::receipts::sha256_bytes;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MetadataReport {
    pub format: String,
    pub had_exif: bool,
    pub had_gps: bool,
    pub had_xmp: bool,
    pub had_device_info: bool,
    pub had_comments: bool,
    pub removed_tags: Vec<String>,
    pub bytes_before: usize,
    pub bytes_after: usize,
    pub sha256_before: String,
    pub sha256_after: String,
}

fn contains_bytes(haystack: &[u8], needle: &[u8]) -> bool {
    if needle.is_empty() || haystack.len() < needle.len() {
        return false;
    }
    haystack.windows(needle.len()).any(|w| w == needle)
}

fn push_unique(list: &mut Vec<String>, tag: &str) {
    if !list.iter().any(|existing| existing == tag) {
        list.push(tag.to_string());
    }
}

fn inspect_app1_payload(payload: &[u8], report: &mut MetadataReport) {
    if payload.starts_with(b"Exif\0\0") {
        report.had_exif = true;
        push_unique(&mut report.removed_tags, "EXIF");
        // Check for GPS IFD pointer tag (0x8825) in both little- and big-endian, or ASCII GPS markers.
        if contains_bytes(payload, &[0x88, 0x25])
            || contains_bytes(payload, &[0x25, 0x88])
            || contains_bytes(payload, b"GPS")
        {
            report.had_gps = true;
            push_unique(&mut report.removed_tags, "GPS");
        }
        // Common camera/phone device markers (Make 0x010F, Model 0x0110, Apple/iPhone/Android/Samsung).
        if contains_bytes(payload, b"Apple")
            || contains_bytes(payload, b"iPhone")
            || contains_bytes(payload, b"Samsung")
            || contains_bytes(payload, b"Pixel")
            || contains_bytes(payload, b"Canon")
            || contains_bytes(payload, b"Nikon")
            || contains_bytes(payload, b"Sony")
            || contains_bytes(payload, &[0x01, 0x0F])
            || contains_bytes(payload, &[0x0F, 0x01])
            || contains_bytes(payload, &[0x01, 0x10])
            || contains_bytes(payload, &[0x10, 0x01])
        {
            report.had_device_info = true;
            push_unique(&mut report.removed_tags, "DEVICE_MODEL");
        }
    } else if payload.starts_with(b"http://ns.adobe.com/xap") || contains_bytes(payload, b"xmpmeta") {
        report.had_xmp = true;
        push_unique(&mut report.removed_tags, "XMP");
        if contains_bytes(payload, b"GPS") {
            report.had_gps = true;
            push_unique(&mut report.removed_tags, "GPS");
        }
    } else {
        push_unique(&mut report.removed_tags, "APP1_METADATA");
    }
}

/// Real JPEG segment parser that strips APP1 (EXIF/GPS/XMP), APP3–APP13, APP15, and COM comments,
/// preserving image entropy data, quantization/Huffman tables, APP0 (JFIF header), APP2 (ICC), and APP14 (Adobe color).
pub fn scrub_jpeg_bytes(input: &[u8]) -> Result<(Vec<u8>, MetadataReport), PineError> {
    if input.len() < 4 || input[0] != 0xFF || input[1] != 0xD8 {
        return Err(PineError::MetadataScrub("Không phải tệp JPEG hợp lệ.".to_string()));
    }
    let sha_before = sha256_bytes(input);
    let mut report = MetadataReport {
        format: "jpeg".to_string(),
        had_exif: false,
        had_gps: false,
        had_xmp: false,
        had_device_info: false,
        had_comments: false,
        removed_tags: Vec::new(),
        bytes_before: input.len(),
        bytes_after: 0,
        sha256_before: sha_before,
        sha256_after: String::new(),
    };

    let mut out = Vec::with_capacity(input.len());
    out.extend_from_slice(&[0xFF, 0xD8]); // SOI
    let mut pos = 2usize;

    while pos < input.len() {
        if input[pos] != 0xFF {
            return Err(PineError::MetadataScrub(
                "Cấu trúc JPEG marker không hợp lệ.".to_string(),
            ));
        }
        while pos < input.len() && input[pos] == 0xFF {
            pos += 1;
        }
        if pos >= input.len() {
            break;
        }
        let marker = input[pos];
        pos += 1;

        // End of Image
        if marker == 0xD9 {
            out.extend_from_slice(&[0xFF, 0xD9]);
            break;
        }
        // Start of Scan: copy header + entire remaining entropy-coded stream verbatim
        if marker == 0xDA {
            out.extend_from_slice(&[0xFF, marker]);
            out.extend_from_slice(&input[pos..]);
            break;
        }
        // Standalone markers (RST0..RST7, TEM)
        if matches!(marker, 0xD0..=0xD7 | 0x01) {
            out.extend_from_slice(&[0xFF, marker]);
            continue;
        }

        let len_hi = *input.get(pos).ok_or_else(|| {
            PineError::MetadataScrub("Thiếu byte độ dài JPEG segment.".to_string())
        })?;
        let len_lo = *input.get(pos + 1).ok_or_else(|| {
            PineError::MetadataScrub("Thiếu byte độ dài JPEG segment.".to_string())
        })?;
        let seg_len = u16::from_be_bytes([len_hi, len_lo]) as usize;
        if seg_len < 2 || pos + seg_len > input.len() {
            return Err(PineError::MetadataScrub(
                "Độ dài JPEG segment vượt quá kích thước tệp.".to_string(),
            ));
        }
        let payload = &input[pos + 2..pos + seg_len];

        match marker {
            0xE1 => {
                // APP1: EXIF / GPS / XMP
                inspect_app1_payload(payload, &mut report);
            }
            0xFE => {
                // COM comment
                report.had_comments = true;
                push_unique(&mut report.removed_tags, "COMMENT");
            }
            0xE3..=0xED | 0xEF => {
                // APP3..APP13, APP15 (IPTC, vendor metadata, MakerNotes)
                push_unique(&mut report.removed_tags, &format!("APP{}", marker - 0xE0));
            }
            0xE0 => {
                // APP0: keep standard JFIF header without embedded thumbnail.
                if payload.starts_with(b"JFIF\0") && payload.len() >= 14 {
                    let mut clean = payload[..14].to_vec();
                    // Zero out embedded thumbnail dimensions (Xthumbnail=clean[12], Ythumbnail=clean[13]).
                    if clean[12] != 0 || clean[13] != 0 {
                        clean[12] = 0;
                        clean[13] = 0;
                        push_unique(&mut report.removed_tags, "EMBEDDED_THUMBNAIL");
                    }
                    let new_len = (clean.len() + 2) as u16;
                    out.extend_from_slice(&[0xFF, marker]);
                    out.extend_from_slice(&new_len.to_be_bytes());
                    out.extend_from_slice(&clean);
                } else {
                    push_unique(&mut report.removed_tags, "APP0_EXT");
                }
            }
            0xE2 => {
                // Keep ICC color profile only, strip other APP2 blobs (e.g., MPF / HDR gain metadata).
                if payload.starts_with(b"ICC_PROFILE\0") {
                    out.extend_from_slice(&[0xFF, marker]);
                    out.extend_from_slice(&input[pos..pos + seg_len]);
                } else {
                    push_unique(&mut report.removed_tags, "APP2_META");
                }
            }
            _ => {
                out.extend_from_slice(&[0xFF, marker]);
                out.extend_from_slice(&input[pos..pos + seg_len]);
            }
        }

        pos += seg_len;
    }

    report.bytes_after = out.len();
    report.sha256_after = sha256_bytes(&out);
    Ok((out, report))
}

const PNG_SIG: &[u8; 8] = b"\x89PNG\r\n\x1a\n";

/// Real PNG chunk parser that strips `eXIf`, `tEXt`, `zTXt`, `iTXt`, `tIME`, `oFFs`, `pCAL`, `sCAL`.
pub fn scrub_png_bytes(input: &[u8]) -> Result<(Vec<u8>, MetadataReport), PineError> {
    if input.len() < 8 || &input[..8] != PNG_SIG {
        return Err(PineError::MetadataScrub("Không phải tệp PNG hợp lệ.".to_string()));
    }
    let sha_before = sha256_bytes(input);
    let mut report = MetadataReport {
        format: "png".to_string(),
        had_exif: false,
        had_gps: false,
        had_xmp: false,
        had_device_info: false,
        had_comments: false,
        removed_tags: Vec::new(),
        bytes_before: input.len(),
        bytes_after: 0,
        sha256_before: sha_before,
        sha256_after: String::new(),
    };

    let mut out = Vec::with_capacity(input.len());
    out.extend_from_slice(PNG_SIG);
    let mut pos = 8usize;

    while pos < input.len() {
        if pos + 12 > input.len() {
            return Err(PineError::MetadataScrub(
                "Chunk PNG bị cắt cụt.".to_string(),
            ));
        }
        let len_bytes: [u8; 4] = [input[pos], input[pos + 1], input[pos + 2], input[pos + 3]];
        let chunk_len = u32::from_be_bytes(len_bytes) as usize;
        let total = chunk_len
            .checked_add(12)
            .ok_or_else(|| PineError::MetadataScrub("Tràn số độ dài PNG chunk.".to_string()))?;
        if pos + total > input.len() {
            return Err(PineError::MetadataScrub(
                "Độ dài PNG chunk vượt quá kích thước tệp.".to_string(),
            ));
        }
        let chunk_type = &input[pos + 4..pos + 8];
        let payload = &input[pos + 8..pos + 8 + chunk_len];

        match chunk_type {
            b"eXIf" => {
                report.had_exif = true;
                push_unique(&mut report.removed_tags, "EXIF");
                if contains_bytes(payload, b"GPS")
                    || contains_bytes(payload, &[0x88, 0x25])
                    || contains_bytes(payload, &[0x25, 0x88])
                {
                    report.had_gps = true;
                    push_unique(&mut report.removed_tags, "GPS");
                }
            }
            b"tEXt" | b"zTXt" | b"iTXt" => {
                let name = String::from_utf8_lossy(chunk_type).to_string();
                report.had_comments = true;
                if contains_bytes(payload, b"xmp") || contains_bytes(payload, b"XML:com.adobe.xmp") {
                    report.had_xmp = true;
                    push_unique(&mut report.removed_tags, "XMP");
                } else {
                    push_unique(&mut report.removed_tags, &name);
                }
            }
            b"tIME" => {
                push_unique(&mut report.removed_tags, "TIMESTAMP");
            }
            b"oFFs" | b"pCAL" | b"sCAL" => {
                push_unique(&mut report.removed_tags, &String::from_utf8_lossy(chunk_type));
            }
            _ => {
                out.extend_from_slice(&input[pos..pos + total]);
            }
        }

        pos += total;
        if chunk_type == b"IEND" {
            break;
        }
    }

    report.bytes_after = out.len();
    report.sha256_after = sha256_bytes(&out);
    Ok((out, report))
}

fn scan_isobmff_boxes(data: &[u8], report: &mut MetadataReport, depth: u8) {
    if depth > 4 {
        return;
    }
    let mut pos = 0usize;
    while pos + 8 <= data.len() {
        let size32 = u32::from_be_bytes([data[pos], data[pos + 1], data[pos + 2], data[pos + 3]]) as usize;
        let box_type = &data[pos + 4..pos + 8];
        let (header_len, box_size) = if size32 == 1 {
            if pos + 16 > data.len() {
                break;
            }
            let size64 = u64::from_be_bytes([
                data[pos + 8],
                data[pos + 9],
                data[pos + 10],
                data[pos + 11],
                data[pos + 12],
                data[pos + 13],
                data[pos + 14],
                data[pos + 15],
            ]);
            if size64 < 16 || pos as u64 + size64 > data.len() as u64 {
                break;
            }
            (16usize, size64 as usize)
        } else if size32 == 0 {
            (8usize, data.len() - pos)
        } else if size32 >= 8 && pos + size32 <= data.len() {
            (8usize, size32)
        } else {
            break;
        };

        let payload = &data[pos + header_len..pos + box_size];
        match box_type {
            b"udta" => {
                push_unique(&mut report.removed_tags, "QUICKTIME_UDTA");
                scan_isobmff_boxes(payload, report, depth + 1);
            }
            b"meta" => {
                push_unique(&mut report.removed_tags, "QUICKTIME_META");
                if payload.len() > 4 {
                    scan_isobmff_boxes(&payload[4..], report, depth + 1);
                }
            }
            b"\xa9xyz" | b"loci" => {
                report.had_gps = true;
                push_unique(&mut report.removed_tags, "GPS");
            }
            b"\xa9mak" | b"\xa9mod" | b"\xa9swr" => {
                report.had_device_info = true;
                push_unique(&mut report.removed_tags, "DEVICE_MODEL");
            }
            b"\xa9day" => {
                push_unique(&mut report.removed_tags, "CREATION_DATE");
            }
            b"XMP_" => {
                report.had_xmp = true;
                push_unique(&mut report.removed_tags, "XMP");
            }
            b"moov" | b"trak" | b"mdia" | b"ilst" => {
                scan_isobmff_boxes(payload, report, depth + 1);
            }
            _ => {}
        }
        pos += box_size;
    }
}

/// Inspects JPEG, PNG, or QuickTime/MP4 bytes for privacy-sensitive metadata without modifying them.
pub fn inspect_media_bytes(input: &[u8]) -> MetadataReport {
    let hash = sha256_bytes(input);
    if input.len() >= 4 && input[0] == 0xFF && input[1] == 0xD8 {
        if let Ok((_, mut rep)) = scrub_jpeg_bytes(input) {
            rep.bytes_after = input.len();
            rep.sha256_after = hash;
            return rep;
        }
    }
    if input.len() >= 8 && &input[..8] == PNG_SIG {
        if let Ok((_, mut rep)) = scrub_png_bytes(input) {
            rep.bytes_after = input.len();
            rep.sha256_after = hash;
            return rep;
        }
    }
    let mut rep = MetadataReport {
        format: if input.len() >= 12 && &input[4..8] == b"ftyp" {
            "mp4_mov".to_string()
        } else {
            "unknown".to_string()
        },
        had_exif: false,
        had_gps: false,
        had_xmp: false,
        had_device_info: false,
        had_comments: false,
        removed_tags: Vec::new(),
        bytes_before: input.len(),
        bytes_after: input.len(),
        sha256_before: hash.clone(),
        sha256_after: hash,
    };
    if rep.format == "mp4_mov" {
        scan_isobmff_boxes(input, &mut rep, 0);
    }
    rep
}

/// Reads an image file (JPEG/PNG), strips privacy metadata, and writes the clean copy to `output`.
pub fn scrub_image_file(input: &Path, output: &Path) -> Result<MetadataReport, PineError> {
    let bytes = std::fs::read(input)?;
    let (clean, report) = if bytes.len() >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
        scrub_jpeg_bytes(&bytes)?
    } else if bytes.len() >= 8 && &bytes[..8] == PNG_SIG {
        scrub_png_bytes(&bytes)?
    } else {
        return Err(PineError::MetadataScrub(
            "Chỉ hỗ trợ scrub trực tiếp JPEG/PNG trong Rust (HEIC/video dùng ImageIO/AVFoundation)."
                .to_string(),
        ));
    };
    if let Some(parent) = output.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)?;
        }
    }
    std::fs::write(output, clean)?;
    Ok(report)
}

pub fn inspect_media_file(path: &Path) -> Result<MetadataReport, PineError> {
    let bytes = std::fs::read(path)?;
    Ok(inspect_media_bytes(&bytes))
}
