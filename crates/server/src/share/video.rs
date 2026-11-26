//! A shared song as a video: its cover, still, with the song as its sound.
//! Discord plays a video in a link's card where it plays no audio, so this
//! is how a song plays there without leaving the chat.
//!
//! The server's ffmpeg has only ffmpeg's own codecs, and no H.264 encoder
//! among them, while browsers and Discord play H.264 and none of the video
//! codecs ffmpeg has. So the picture is written here, as H.264 that needs
//! no encoder: one picture of uncompressed macroblocks (I_PCM), then
//! pictures that each repeat the one before (every macroblock skipped).
//! ffmpeg only puts it in an MP4 beside the song, made AAC by its own
//! encoder.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use image::DynamicImage;
use image::imageops::FilterType;
use tokio::process::Command;
use uuid::Uuid;

/// The video's width and height: what the card it is shown in is wide.
pub const SIZE: u32 = 352;
/// Pictures a second. Each after the first is a few bytes.
const FPS: u32 = 5;
/// How long ffmpeg may take over one song.
const MUX_LIMIT: Duration = Duration::from_secs(120);
const LOG2_MAX_FRAME_NUM: u32 = 16;

/// Writes bits, most significant first.
struct Bits {
    out: Vec<u8>,
    current: u8,
    count: u32,
}

impl Bits {
    fn new() -> Self {
        Self {
            out: Vec::new(),
            current: 0,
            count: 0,
        }
    }

    fn u(&mut self, value: u32, bits: u32) {
        for i in (0..bits).rev() {
            self.current = (self.current << 1) | ((value >> i) & 1) as u8;
            self.count += 1;
            if self.count == 8 {
                self.out.push(self.current);
                self.current = 0;
                self.count = 0;
            }
        }
    }

    /// Unsigned Exp-Golomb.
    fn ue(&mut self, value: u32) {
        let value = value + 1;
        let length = 32 - value.leading_zeros();
        self.u(0, length - 1);
        self.u(value, length);
    }

    /// Signed Exp-Golomb.
    fn se(&mut self, value: i32) {
        let mapped = if value > 0 {
            2 * value as u32 - 1
        } else {
            2 * value.unsigned_abs()
        };
        self.ue(mapped);
    }

    fn align_with_zeros(&mut self) {
        while self.count != 0 {
            self.u(0, 1);
        }
    }

    fn bytes(&mut self, data: &[u8]) {
        debug_assert_eq!(self.count, 0);
        self.out.extend_from_slice(data);
    }

    fn trailing(mut self) -> Vec<u8> {
        self.u(1, 1);
        self.align_with_zeros();
        self.out
    }
}

/// A NAL unit, with its start code, and with emulation prevention so that
/// nothing in it reads as a start code.
fn nal(ref_idc: u8, kind: u8, rbsp: &[u8], out: &mut Vec<u8>) {
    out.extend_from_slice(&[0, 0, 0, 1, (ref_idc << 5) | kind]);
    let mut zeros = 0;
    for &byte in rbsp {
        if zeros >= 2 && byte <= 3 {
            out.push(3);
            zeros = 0;
        }
        out.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
}

/// The sequence parameter set: Constrained Baseline, level 4.2, one
/// reference picture, colors as BT.709, and timing at [`FPS`].
fn sps(width_mbs: u32, height_mbs: u32, out: &mut Vec<u8>) {
    let mut b = Bits::new();
    b.u(66, 8); // profile_idc: Baseline
    b.u(0b1100_0000, 8); // constraint_set0 and 1: Constrained Baseline
    b.u(42, 8); // level_idc
    b.ue(0); // seq_parameter_set_id
    b.ue(LOG2_MAX_FRAME_NUM - 4);
    b.ue(2); // pic_order_cnt_type: in decoding order
    b.ue(1); // max_num_ref_frames
    b.u(0, 1); // gaps_in_frame_num_value_allowed_flag
    b.ue(width_mbs - 1);
    b.ue(height_mbs - 1);
    b.u(1, 1); // frame_mbs_only_flag
    b.u(1, 1); // direct_8x8_inference_flag
    b.u(0, 1); // frame_cropping_flag
    b.u(1, 1); // vui_parameters_present_flag
    b.u(0, 1); // aspect_ratio_info_present_flag
    b.u(0, 1); // overscan_info_present_flag
    b.u(1, 1); // video_signal_type_present_flag
    b.u(5, 3); // video_format: unspecified
    b.u(0, 1); // video_full_range_flag
    b.u(1, 1); // colour_description_present_flag
    b.u(1, 8); // colour_primaries: BT.709
    b.u(1, 8); // transfer_characteristics: BT.709
    b.u(1, 8); // matrix_coefficients: BT.709
    b.u(0, 1); // chroma_loc_info_present_flag
    b.u(1, 1); // timing_info_present_flag
    b.u(1, 32); // num_units_in_tick
    b.u(2 * FPS, 32); // time_scale
    b.u(1, 1); // fixed_frame_rate_flag
    b.u(0, 1); // nal_hrd_parameters_present_flag
    b.u(0, 1); // vcl_hrd_parameters_present_flag
    b.u(0, 1); // pic_struct_present_flag
    b.u(1, 1); // bitstream_restriction_flag
    b.u(1, 1); // motion_vectors_over_pic_boundaries_flag
    b.ue(0); // max_bytes_per_pic_denom: no limit
    b.ue(0); // max_bits_per_mb_denom: no limit
    b.ue(11); // log2_max_mv_length_horizontal
    b.ue(11); // log2_max_mv_length_vertical
    b.ue(0); // max_num_reorder_frames
    b.ue(1); // max_dec_frame_buffering
    nal(3, 7, &b.trailing(), out);
}

fn pps(out: &mut Vec<u8>) {
    let mut b = Bits::new();
    b.ue(0); // pic_parameter_set_id
    b.ue(0); // seq_parameter_set_id
    b.u(0, 1); // entropy_coding_mode_flag: CAVLC
    b.u(0, 1); // bottom_field_pic_order_in_frame_present_flag
    b.ue(0); // num_slice_groups_minus1
    b.ue(0); // num_ref_idx_l0_default_active_minus1
    b.ue(0); // num_ref_idx_l1_default_active_minus1
    b.u(0, 1); // weighted_pred_flag
    b.u(0, 2); // weighted_bipred_idc
    b.se(0); // pic_init_qp_minus26
    b.se(0); // pic_init_qs_minus26
    b.se(0); // chroma_qp_index_offset
    b.u(1, 1); // deblocking_filter_control_present_flag
    b.u(0, 1); // constrained_intra_pred_flag
    b.u(0, 1); // redundant_pic_cnt_present_flag
    nal(3, 8, &b.trailing(), out);
}

/// The picture in 4:2:0 YCbCr as BT.709 limited range: luma, then the two
/// chroma planes at half size.
pub struct Planes {
    pub size: u32,
    pub y: Vec<u8>,
    pub cb: Vec<u8>,
    pub cr: Vec<u8>,
}

impl Planes {
    pub fn of(image: &DynamicImage, size: u32) -> Self {
        let rgb = image
            .resize_to_fill(size, size, FilterType::Lanczos3)
            .to_rgb8();
        let n = size as usize;
        let mut y = vec![0u8; n * n];
        let mut cb_full = vec![0f64; n * n];
        let mut cr_full = vec![0f64; n * n];
        for (i, pixel) in rgb.pixels().enumerate() {
            let [r, g, b] = pixel.0.map(|c| f64::from(c) / 255.0);
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            y[i] = (16.0 + 219.0 * luma).round().clamp(16.0, 235.0) as u8;
            cb_full[i] = (b - luma) / 1.8556;
            cr_full[i] = (r - luma) / 1.5748;
        }
        let half = n / 2;
        let mut cb = vec![0u8; half * half];
        let mut cr = vec![0u8; half * half];
        for row in 0..half {
            for col in 0..half {
                let at = |plane: &[f64]| {
                    let (r, c) = (row * 2, col * 2);
                    (plane[r * n + c]
                        + plane[r * n + c + 1]
                        + plane[(r + 1) * n + c]
                        + plane[(r + 1) * n + c + 1])
                        / 4.0
                };
                let chroma = |value: f64| (128.0 + 224.0 * value).round().clamp(16.0, 240.0) as u8;
                cb[row * half + col] = chroma(at(&cb_full));
                cr[row * half + col] = chroma(at(&cr_full));
            }
        }
        Self { size, y, cb, cr }
    }
}

/// The first picture: every macroblock as its samples.
fn idr(planes: &Planes, out: &mut Vec<u8>) {
    let n = planes.size as usize;
    let half = n / 2;
    let mut b = Bits::new();
    b.ue(0); // first_mb_in_slice
    b.ue(7); // slice_type: I, as is every slice of the picture
    b.ue(0); // pic_parameter_set_id
    b.u(0, LOG2_MAX_FRAME_NUM); // frame_num
    b.ue(0); // idr_pic_id
    b.u(0, 1); // no_output_of_prior_pics_flag
    b.u(0, 1); // long_term_reference_flag
    b.se(0); // slice_qp_delta
    b.ue(1); // disable_deblocking_filter_idc: off
    for my in 0..n / 16 {
        for mx in 0..n / 16 {
            b.ue(25); // mb_type: I_PCM
            b.align_with_zeros();
            for row in 0..16 {
                let start = (my * 16 + row) * n + mx * 16;
                b.bytes(&planes.y[start..start + 16]);
            }
            for plane in [&planes.cb, &planes.cr] {
                for row in 0..8 {
                    let start = (my * 8 + row) * half + mx * 8;
                    b.bytes(&plane[start..start + 8]);
                }
            }
        }
    }
    nal(3, 5, &b.trailing(), out);
}

/// A picture the same as the one before: every macroblock skipped.
fn repeat(frame_num: u32, macroblocks: u32, out: &mut Vec<u8>) {
    let mut b = Bits::new();
    b.ue(0); // first_mb_in_slice
    b.ue(5); // slice_type: P, as is every slice of the picture
    b.ue(0); // pic_parameter_set_id
    b.u(frame_num % (1 << LOG2_MAX_FRAME_NUM), LOG2_MAX_FRAME_NUM);
    b.u(0, 1); // num_ref_idx_active_override_flag
    b.u(0, 1); // ref_pic_list_modification_flag_l0
    b.u(0, 1); // adaptive_ref_pic_marking_mode_flag: sliding window
    b.se(0); // slice_qp_delta
    b.ue(1); // disable_deblocking_filter_idc: off
    b.ue(macroblocks); // mb_skip_run: all of them
    nal(2, 1, &b.trailing(), out);
}

/// An H.264 stream of `planes`, still, lasting at least `seconds`.
pub fn still(planes: &Planes, seconds: f64) -> Vec<u8> {
    let mbs = planes.size / 16;
    let frames = (seconds * f64::from(FPS)).ceil() as u32 + FPS;
    let mut out = Vec::with_capacity(planes.y.len() * 3 / 2 + 1024 + frames as usize * 12);
    sps(mbs, mbs, &mut out);
    pps(&mut out);
    idr(planes, &mut out);
    for n in 1..frames {
        repeat(n, mbs * mbs, &mut out);
    }
    out
}

/// Songs' videos, kept in a folder by the audio they were made from, and
/// made one at a time per song.
pub struct Videos {
    dir: PathBuf,
    ffmpeg: PathBuf,
    making: Mutex<HashSet<Uuid>>,
}

impl Videos {
    pub fn new(dir: PathBuf, ffmpeg: PathBuf) -> Self {
        Self {
            dir,
            ffmpeg,
            making: Mutex::new(HashSet::new()),
        }
    }

    /// Where the video of rendition `rendition` is, or will be.
    pub fn path(&self, rendition: Uuid) -> PathBuf {
        self.dir.join(format!("{rendition}.mp4"))
    }

    /// Whether the video of `rendition` is ready.
    pub fn ready(&self, rendition: Uuid) -> bool {
        self.path(rendition).is_file()
    }

    /// Makes the video of `rendition` from `audio` and `cover`, `seconds`
    /// long, in the background, unless it is made or being made.
    pub fn make(
        self: &Arc<Self>,
        rendition: Uuid,
        audio: PathBuf,
        cover: DynamicImage,
        seconds: f64,
    ) {
        if self.ready(rendition) {
            return;
        }
        {
            let mut making = self
                .making
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if !making.insert(rendition) {
                return;
            }
        }
        let videos = Arc::clone(self);
        tokio::spawn(async move {
            if let Err(error) = videos.make_now(rendition, &audio, cover, seconds).await {
                tracing::warn!(%error, %rendition, "could not make a shared song's video");
            }
            videos
                .making
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .remove(&rendition);
        });
    }

    async fn make_now(
        &self,
        rendition: Uuid,
        audio: &Path,
        cover: DynamicImage,
        seconds: f64,
    ) -> Result<(), String> {
        tokio::fs::create_dir_all(&self.dir)
            .await
            .map_err(|error| error.to_string())?;
        let stream = tokio::task::spawn_blocking(move || still(&Planes::of(&cover, SIZE), seconds))
            .await
            .map_err(|error| error.to_string())?;
        let raw = self.dir.join(format!("{rendition}.h264.part"));
        let part = self.dir.join(format!("{rendition}.mp4.part"));
        tokio::fs::write(&raw, &stream)
            .await
            .map_err(|error| error.to_string())?;
        let mut command = Command::new(&self.ffmpeg);
        command
            .args(["-hide_banner", "-loglevel", "error", "-nostdin", "-y"])
            .args([
                "-fflags",
                "+genpts",
                "-framerate",
                &FPS.to_string(),
                "-f",
                "h264",
                "-i",
            ])
            .arg(&raw)
            .arg("-i")
            .arg(audio)
            .args(["-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy"])
            .args(["-c:a", "aac", "-b:a", "160k", "-ac", "2", "-ar", "48000"])
            // -shortest drops the sound of a raw stream's MP4, so the
            // length is given.
            .args(["-t", &format!("{seconds:.3}")])
            .args(["-movflags", "+faststart", "-f", "mp4"])
            .arg(&part)
            .kill_on_drop(true);
        let finished = tokio::time::timeout(MUX_LIMIT, command.output()).await;
        let _ = tokio::fs::remove_file(&raw).await;
        let output = match finished {
            Ok(Ok(output)) => output,
            Ok(Err(error)) => return Err(format!("ffmpeg did not run: {error}")),
            Err(_) => return Err("ffmpeg took too long".to_owned()),
        };
        if !output.status.success() {
            let _ = tokio::fs::remove_file(&part).await;
            return Err(format!(
                "ffmpeg failed: {}",
                String::from_utf8_lossy(&output.stderr).trim()
            ));
        }
        tokio::fs::rename(&part, self.path(rendition))
            .await
            .map_err(|error| error.to_string())
    }

    /// Removes the videos of renditions not in `wanted`, and anything left
    /// half made.
    pub async fn keep_only(&self, wanted: &HashSet<Uuid>) -> u64 {
        let Ok(mut entries) = tokio::fs::read_dir(&self.dir).await else {
            return 0;
        };
        let mut removed = 0;
        let making = self
            .making
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .clone();
        while let Ok(Some(entry)) = entries.next_entry().await {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            let id = name
                .split('.')
                .next()
                .and_then(|id| Uuid::parse_str(id).ok());
            let keep = id.is_some_and(|id| {
                making.contains(&id) || (wanted.contains(&id) && name.ends_with(".mp4"))
            });
            if !keep && tokio::fs::remove_file(entry.path()).await.is_ok() {
                removed += 1;
            }
        }
        removed
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgb, RgbImage};

    #[test]
    fn exp_golomb_codes_are_right() {
        let mut b = Bits::new();
        // 0 -> 1, 1 -> 010, 2 -> 011, 3 -> 00100
        b.ue(0);
        b.ue(1);
        b.ue(2);
        b.ue(3);
        assert_eq!(b.trailing(), vec![0b1010_0110, 0b0100_1000]);
        let mut b = Bits::new();
        // 1 -> 010, -1 -> 011
        b.se(1);
        b.se(-1);
        assert_eq!(b.trailing(), vec![0b0100_1110]);
    }

    #[test]
    fn nothing_in_a_unit_reads_as_a_start_code() {
        let mut out = Vec::new();
        nal(3, 5, &[0, 0, 1, 0, 0, 0, 0, 3, 7], &mut out);
        assert_eq!(&out[5..], &[0, 0, 3, 1, 0, 0, 3, 0, 0, 3, 3, 7]);
    }

    fn picture() -> DynamicImage {
        let mut img = RgbImage::from_pixel(64, 64, Rgb([200, 40, 90]));
        for x in 0..32 {
            for y in 0..64 {
                img.put_pixel(x, y, Rgb([10, 30, 160]));
            }
        }
        DynamicImage::ImageRgb8(img)
    }

    #[test]
    fn the_stream_is_one_picture_and_its_repeats() {
        let planes = Planes::of(&picture(), 32);
        let stream = still(&planes, 2.0);
        let units: Vec<u8> = stream
            .windows(5)
            .filter(|w| w[..4] == [0, 0, 0, 1])
            .map(|w| w[4] & 0x1f)
            .collect();
        // SPS, PPS, the IDR picture, then a repeat for every fifth of a
        // second and a second more.
        assert_eq!(&units[..3], &[7, 8, 5]);
        assert_eq!(units.len() - 3, 2 * FPS as usize + FPS as usize - 1);
        assert!(units[3..].iter().all(|&kind| kind == 1));
    }

    fn ffmpeg_is_there() -> bool {
        let there = std::process::Command::new("ffmpeg")
            .arg("-version")
            .output()
            .is_ok();
        if !there {
            eprintln!("ffmpeg is not on PATH, so this test checks nothing");
        }
        there
    }

    #[test]
    fn ffmpeg_decodes_the_picture_as_it_was() {
        if !ffmpeg_is_there() {
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let planes = Planes::of(&picture(), 32);
        let path = dir.path().join("still.h264");
        std::fs::write(&path, still(&planes, 1.0)).unwrap();
        let out = std::process::Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-i"])
            .arg(&path)
            .args(["-f", "rawvideo", "-pix_fmt", "yuv420p", "-"])
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{}",
            String::from_utf8_lossy(&out.stderr)
        );
        let frame = 32 * 32 * 3 / 2;
        assert_eq!(out.stdout.len() % frame, 0);
        assert!(out.stdout.len() / frame >= 5, "too few pictures");
        // Every picture is the first, and the first is the samples given.
        let first = &out.stdout[..frame];
        let mut expected = planes.y.clone();
        expected.extend(&planes.cb);
        expected.extend(&planes.cr);
        assert_eq!(first, expected.as_slice());
        assert!(out.stdout.chunks(frame).all(|picture| picture == first));
    }
}
