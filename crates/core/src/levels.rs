//! How loud a recording is from moment to moment, band by band, so that a
//! player can draw what moves with the music.
//!
//! Fifty times a second, the audio is mixed to mono and its power worked
//! out in thirty-two bands from 40 Hz to 16 kHz, each about a quarter of an
//! octave wide. A frame's value for a band is the loudest of a few short
//! looks taken within the frame, so that a drum hit lands in the frame it
//! sounds in, at its full height, rather than being spread thin over the
//! frames around it. A value is a byte: 255 for a full-scale sine in the
//! band, and each step down [`DECIBELS_PER_STEP`] quieter.
//!
//! Nothing is scaled to the recording. A player has the whole of it, and
//! can set each band against its own loud passages as it sees fit, which
//! can then change without every file being measured again.

use symphonia::core::dsp::complex::Complex;
use symphonia::core::dsp::fft::Fft;

use crate::loudness::LoudnessError;

/// How long a frame is: 50 frames a second.
pub const FRAME_MS: u16 = 20;
/// How many bands each frame has.
pub const BANDS: usize = 32;
/// Where the lowest band starts and the highest ends.
pub const LOWEST_HZ: f32 = 40.0;
pub const HIGHEST_HZ: f32 = 16_000.0;
/// How much quieter each step down from 255 is. 0 is 95.6 dB below full
/// scale, or anything quieter.
pub const DECIBELS_PER_STEP: f32 = 0.375;
/// Which analysis made a set of levels. Raised whenever anything below
/// changes how they come out, so that what was worked out before is worked
/// out again. Levels by the first analysis were sixteen bands every 50 ms,
/// each scaled to the recording: what [`Levels::to_legacy_bytes`] makes.
pub const ANALYSIS_VERSION: u32 = 2;
/// Three hours of frames. A longer file has levels for its first three
/// hours only.
pub const MAX_FRAMES: usize = 3 * 60 * 60 * 1000 / FRAME_MS as usize;

/// How many looks are taken within a frame, evenly spaced. Each is a
/// window about as long as a frame, so with four of them a click anywhere
/// in the frame is caught within a decibel of its height.
const LOOKS: u64 = 4;
/// Bands that start below this are measured through a window twice as
/// long, which can tell low notes apart; the rest through the short one,
/// which can tell when.
const LONG_BELOW_HZ: f32 = 350.0;
/// Silence, as power: -120 dB.
const POWER_FLOOR: f32 = 1e-12;

/// The levels' bytes begin with this, then a format version.
const MAGIC: &[u8; 4] = b"MLVL";
/// How the bytes are laid out, which is not how they were worked out:
/// that is [`ANALYSIS_VERSION`]. Format 2 holds decibels, each value sent
/// as its difference from the same band a frame before, which compresses
/// to about two thirds.
const FORMAT_VERSION: u8 = 2;
/// The format before: sixteen bands every 50 ms, scaled to the recording.
const LEGACY_FORMAT_VERSION: u8 = 1;
const HEADER_LEN: usize = 12;

/// How loud a recording is, frame by frame and band by band.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Levels {
    pub frame_ms: u16,
    pub bands: u8,
    /// `bands` values for each frame, frame after frame, lowest band first.
    pub values: Vec<u8>,
}

impl Levels {
    pub fn frames(&self) -> usize {
        if self.bands == 0 {
            return 0;
        }
        self.values.len() / usize::from(self.bands)
    }

    /// The bands of frame `index`, lowest first.
    pub fn frame(&self, index: usize) -> &[u8] {
        let bands = usize::from(self.bands);
        &self.values[index * bands..(index + 1) * bands]
    }

    /// How loud a value is, in decibels below full scale.
    pub fn decibels(value: u8) -> f32 {
        (f32::from(value) - 255.0) * DECIBELS_PER_STEP
    }

    /// The levels as sent to players: `MLVL`, the format version (2), the
    /// number of bands, the frame length in milliseconds (u16) and the
    /// number of frames (u32), little-endian, then the first frame's values
    /// and, for every frame after it, each band's difference from the frame
    /// before, wrapping.
    pub fn to_bytes(&self) -> Vec<u8> {
        let bands = usize::from(self.bands);
        let mut bytes = header(FORMAT_VERSION, self.bands, self.frame_ms, self.frames());
        bytes.reserve(self.values.len());
        for (index, &value) in self.values.iter().enumerate() {
            let before = if index < bands {
                0
            } else {
                self.values[index - bands]
            };
            bytes.push(value.wrapping_sub(before));
        }
        bytes
    }

    /// Reads what [`Levels::to_bytes`] wrote, or `None` if it is not that.
    pub fn from_bytes(bytes: &[u8]) -> Option<Self> {
        if bytes.len() < HEADER_LEN || &bytes[..4] != MAGIC || bytes[4] != FORMAT_VERSION {
            return None;
        }
        let bands = bytes[5];
        let frame_ms = u16::from_le_bytes([bytes[6], bytes[7]]);
        let frames = u32::from_le_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]) as usize;
        if bands == 0 || frame_ms == 0 {
            return None;
        }
        let sent = &bytes[HEADER_LEN..];
        if sent.len() != frames.checked_mul(usize::from(bands))? {
            return None;
        }
        let bands_count = usize::from(bands);
        let mut values = Vec::with_capacity(sent.len());
        for (index, &difference) in sent.iter().enumerate() {
            let before = if index < bands_count {
                0
            } else {
                values[index - bands_count]
            };
            values.push(difference.wrapping_add(before));
        }
        Some(Self {
            frame_ms,
            bands,
            values,
        })
    }

    /// The levels as players made before format 2 read them: sixteen bands
    /// every 50 ms, each scaled over the 40 dB under how loud that band gets
    /// in the recording's own loud passages. Each of those bands is two of
    /// these together, and each of those frames the loudest of the frames
    /// it covers.
    pub fn to_legacy_bytes(&self) -> Vec<u8> {
        let bands = usize::from(self.bands);
        let frames = self.frames();
        // How many of these bands go into each of those.
        let together = (bands / LEGACY_BANDS).max(1);
        let frame_ms = u64::from(self.frame_ms.max(1));
        let legacy_frames =
            (frames as u64 * frame_ms).div_ceil(u64::from(LEGACY_FRAME_MS)) as usize;
        let mut decibels = Vec::with_capacity(legacy_frames);
        for legacy in 0..legacy_frames as u64 {
            let from = (legacy * u64::from(LEGACY_FRAME_MS) / frame_ms) as usize;
            let to = (((legacy + 1) * u64::from(LEGACY_FRAME_MS)).div_ceil(frame_ms) as usize)
                .min(frames);
            let mut frame = [0.0f32; LEGACY_BANDS];
            for (band, slot) in frame.iter_mut().enumerate() {
                let mut power = 0.0f32;
                for part in band * together..((band + 1) * together).min(bands) {
                    let loudest = (from..to)
                        .map(|index| self.values[index * bands + part])
                        .max()
                        .unwrap_or(0);
                    power += 10f32.powf(Self::decibels(loudest) / 10.0);
                }
                *slot = 10.0 * power.max(POWER_FLOOR).log10();
            }
            decibels.push(frame);
        }
        legacy_bytes(
            LEGACY_FRAME_MS,
            LEGACY_BANDS as u8,
            &scale_for_legacy(&decibels),
        )
    }
}

/// Values worked out by the first analysis, which were kept scaled, as the
/// bytes players read them from.
pub fn legacy_bytes(frame_ms: u16, bands: u8, values: &[u8]) -> Vec<u8> {
    let frames = if bands == 0 {
        0
    } else {
        values.len() / usize::from(bands)
    };
    let mut bytes = header(LEGACY_FORMAT_VERSION, bands, frame_ms, frames);
    bytes.extend_from_slice(values);
    bytes
}

fn header(version: u8, bands: u8, frame_ms: u16, frames: usize) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(HEADER_LEN);
    bytes.extend_from_slice(MAGIC);
    bytes.push(version);
    bytes.push(bands);
    bytes.extend_from_slice(&frame_ms.to_le_bytes());
    bytes.extend_from_slice(&(frames as u32).to_le_bytes());
    bytes
}

/// Where each band starts and ends, in Hz: `BANDS + 1` edges, evenly spaced
/// in pitch from [`LOWEST_HZ`] to [`HIGHEST_HZ`].
pub fn band_edges_hz() -> [f32; BANDS + 1] {
    let ratio = HIGHEST_HZ / LOWEST_HZ;
    std::array::from_fn(|index| LOWEST_HZ * ratio.powf(index as f32 / BANDS as f32))
}

/// One way of looking at the audio: through a window of a given length.
struct Look {
    fft: Fft,
    window: Vec<f32>,
    /// Turns a band's summed |X|² into the power of a sine: a sine of
    /// amplitude A reads A².
    scale: f32,
    /// Each band's FFT bins, `[start, end)`; empty above the Nyquist
    /// frequency.
    bins: [(usize, usize); BANDS],
    spectrum: Vec<Complex<f32>>,
}

impl Look {
    fn new(size: usize, sample_rate_hz: u32) -> Self {
        // A periodic Hann window.
        let window: Vec<f32> = (0..size)
            .map(|index| {
                let phase = std::f32::consts::TAU * index as f32 / size as f32;
                0.5 - 0.5 * phase.cos()
            })
            .collect();
        let energy: f32 = window.iter().map(|weight| weight * weight).sum();
        let bin_hz = sample_rate_hz as f32 / size as f32;
        let nyquist_bin = size / 2;
        let edges = band_edges_hz();
        let bins = std::array::from_fn(|band| {
            let (low, high) = (edges[band], edges[band + 1]);
            if low >= sample_rate_hz as f32 / 2.0 {
                return (0, 0);
            }
            let start = ((low / bin_hz).ceil() as usize).clamp(1, nyquist_bin);
            let end = ((high / bin_hz).ceil() as usize).clamp(1, nyquist_bin + 1);
            if start < end {
                return (start, end);
            }
            // Narrower than a bin: the bin nearest its middle.
            let middle = ((low * high).sqrt() / bin_hz).round() as usize;
            let bin = middle.clamp(1, nyquist_bin);
            (bin, bin + 1)
        });
        Self {
            fft: Fft::new(size),
            scale: 4.0 / (size as f32 * energy),
            window,
            bins,
            spectrum: vec![Complex::default(); size],
        }
    }

    fn half(&self) -> u64 {
        self.window.len() as u64 / 2
    }

    /// Raises `loudest`, for each of `bands`, to that band's power in the
    /// window centered on sample `center`, where that is more. `samples`
    /// are the mono samples from `first` up to `received`; what lies
    /// outside them is silence.
    fn take(
        &mut self,
        samples: &[f32],
        first: u64,
        received: u64,
        center: u64,
        bands: std::ops::Range<usize>,
        loudest: &mut [f32; BANDS],
    ) {
        let from = center as i64 - (self.window.len() / 2) as i64;
        for (offset, slot) in self.spectrum.iter_mut().enumerate() {
            let at = from + offset as i64;
            let sample = if at < first as i64 || at >= received as i64 {
                0.0
            } else {
                samples[(at - first as i64) as usize]
            };
            *slot = Complex::new(sample * self.window[offset], 0.0);
        }
        self.fft.fft_inplace(&mut self.spectrum);
        for band in bands {
            let (start, end) = self.bins[band];
            let power: f32 = self.spectrum[start..end]
                .iter()
                .map(|bin| bin.norm_sqr())
                .sum::<f32>()
                * self.scale;
            if power > loudest[band] {
                loudest[band] = power;
            }
        }
    }
}

/// Works out [`Levels`] from audio fed to it as interleaved 32-bit float
/// samples, as [`crate::loudness::Meter`] does loudness.
pub struct LevelsMeter {
    channels: usize,
    rate: u64,
    /// Through a window about a frame long, for the bands from `split` up.
    short: Look,
    /// Through one twice that, for the bands below.
    long: Look,
    split: usize,
    /// Mono samples not yet past, the first of them sample `first`.
    pending: Vec<f32>,
    first: u64,
    /// How many mono samples have been added.
    received: u64,
    /// The frame to work out next.
    next: usize,
    mono: Vec<f32>,
    values: Vec<u8>,
}

/// More channels than any music file has, as for loudness.
const MAX_CHANNELS: u32 = 64;

impl LevelsMeter {
    pub fn new(channels: u32, sample_rate_hz: u32) -> Result<Self, LoudnessError> {
        if channels == 0 || channels > MAX_CHANNELS {
            return Err(LoudnessError::Layout(format!("{channels} channels")));
        }
        if sample_rate_hz == 0 {
            return Err(LoudnessError::Layout("no sample rate".into()));
        }
        let rate = u64::from(sample_rate_hz);
        // At least a frame's worth, to the next power of two: 1024 samples
        // at 44.1 and 48 kHz, 23 and 21 ms.
        let size = ((rate * u64::from(FRAME_MS)).div_ceil(1000) as usize)
            .next_power_of_two()
            .clamp(64, symphonia::core::dsp::fft::MAX_SIZE / 2);
        let edges = band_edges_hz();
        let split = edges[..BANDS]
            .iter()
            .position(|&low| low >= LONG_BELOW_HZ)
            .unwrap_or(BANDS);
        Ok(Self {
            channels: channels as usize,
            rate,
            short: Look::new(size, sample_rate_hz),
            long: Look::new(size * 2, sample_rate_hz),
            split,
            pending: Vec::new(),
            first: 0,
            received: 0,
            next: 0,
            mono: Vec::new(),
            values: Vec::new(),
        })
    }

    pub fn channels(&self) -> u32 {
        self.channels as u32
    }

    /// Adds samples, interleaved by channel. A trailing partial frame is
    /// ignored.
    pub fn add(&mut self, interleaved: &[f32]) {
        // Past three hours, nothing more is kept.
        if self.next >= MAX_FRAMES {
            return;
        }
        let channels = self.channels;
        self.mono.clear();
        self.mono.extend(
            interleaved
                .chunks_exact(channels)
                .map(|frame| frame.iter().sum::<f32>() / channels as f32),
        );
        self.pending.extend_from_slice(&self.mono);
        self.received += self.mono.len() as u64;

        let half = self.long.half();
        // A frame is worked out once all its looks can see all they look at.
        while self.next < MAX_FRAMES && self.center(self.next, LOOKS - 1) + half <= self.received {
            self.analyze(self.next);
            self.next += 1;
        }
        // What no look to come will see again.
        let needed = self.center(self.next, 0).saturating_sub(half);
        let dead = needed.saturating_sub(self.first) as usize;
        if dead > self.long.window.len() {
            self.pending.drain(..dead);
            self.first += dead as u64;
        }
    }

    pub fn finish(mut self) -> Levels {
        let frames = self.frame_count().min(MAX_FRAMES);
        while self.next < frames {
            self.analyze(self.next);
            self.next += 1;
        }
        Levels {
            frame_ms: FRAME_MS,
            bands: BANDS as u8,
            values: self.values,
        }
    }

    /// The sample look `look` of frame `frame` is centered on: the looks
    /// are evenly spaced through the frame, and none drifts.
    fn center(&self, frame: usize, look: u64) -> u64 {
        (2 * (frame as u64 * LOOKS + look) + 1) * self.rate * u64::from(FRAME_MS) / (2000 * LOOKS)
    }

    /// Enough frames to cover every sample added.
    fn frame_count(&self) -> usize {
        (self.received * 1000).div_ceil(self.rate * u64::from(FRAME_MS)) as usize
    }

    fn analyze(&mut self, frame: usize) {
        let mut loudest = [0.0f32; BANDS];
        for look in 0..LOOKS {
            let center = self.center(frame, look);
            self.long.take(
                &self.pending,
                self.first,
                self.received,
                center,
                0..self.split,
                &mut loudest,
            );
            self.short.take(
                &self.pending,
                self.first,
                self.received,
                center,
                self.split..BANDS,
                &mut loudest,
            );
        }
        for power in loudest {
            let decibels = 10.0 * power.max(POWER_FLOOR).log10();
            self.values.push(
                (255.0 + decibels / DECIBELS_PER_STEP)
                    .round()
                    .clamp(0.0, 255.0) as u8,
            );
        }
    }
}

/// How long a frame of the format before was, and how many bands it had.
const LEGACY_FRAME_MS: u16 = 50;
const LEGACY_BANDS: usize = 16;
/// How many decibels below a band's loudest its floor was.
const LEGACY_RANGE_DB: f32 = 40.0;
/// A band's loudest was how loud it is in all but its loudest 2% of frames,
/// so that a single crash did not flatten the rest.
const LEGACY_REFERENCE_PERCENTILE: f32 = 0.98;
/// How far above the loudest band's level a quieter band's own could be
/// lifted: further than this, and it would look as busy as the main ones.
const LEGACY_MAX_LIFT_DB: f32 = 15.0;
/// No band was scaled to anything quieter than this, so near-silence stayed
/// near the floor rather than being lifted to fill the bars.
const LEGACY_MIN_CEILING_DB: f32 = -40.0;

/// Scales each band to its own loud passages, within limits, as the first
/// analysis did: 0 for the band's quiet floor, 255 for its loudest.
fn scale_for_legacy(decibels: &[[f32; LEGACY_BANDS]]) -> Vec<u8> {
    let mut values = Vec::with_capacity(decibels.len() * LEGACY_BANDS);
    if decibels.is_empty() {
        return values;
    }
    let mut column = Vec::with_capacity(decibels.len());
    let references: [f32; LEGACY_BANDS] = std::array::from_fn(|band| {
        column.clear();
        column.extend(decibels.iter().map(|frame| frame[band]));
        let at = ((column.len() - 1) as f32 * LEGACY_REFERENCE_PERCENTILE).round() as usize;
        let (_, reference, _) = column.select_nth_unstable_by(at, f32::total_cmp);
        *reference
    });
    let loudest = references.iter().copied().fold(f32::MIN, f32::max);
    let ceilings = references.map(|reference| {
        reference
            .max(loudest - LEGACY_MAX_LIFT_DB)
            .max(LEGACY_MIN_CEILING_DB)
    });
    for frame in decibels {
        for band in 0..LEGACY_BANDS {
            let floor = ceilings[band] - LEGACY_RANGE_DB;
            let height = ((frame[band] - floor) / LEGACY_RANGE_DB).clamp(0.0, 1.0);
            values.push((height * 255.0).round() as u8);
        }
    }
    values
}

#[cfg(test)]
mod tests {
    use std::f64::consts::TAU;

    use super::*;

    /// A sine wave as interleaved samples, as in the loudness tests.
    fn sine(channels: u32, rate: u32, frequency: f64, amplitude: f64, seconds: f64) -> Vec<f32> {
        let frames = (rate as f64 * seconds).round() as usize;
        let mut samples = Vec::with_capacity(frames * channels as usize);
        for frame in 0..frames {
            let value = amplitude * (TAU * frequency * frame as f64 / rate as f64).sin();
            for _ in 0..channels {
                samples.push(value as f32);
            }
        }
        samples
    }

    fn levels_of(channels: u32, rate: u32, samples: &[f32]) -> Levels {
        let mut meter = LevelsMeter::new(channels, rate).unwrap();
        // In uneven pieces, as a decoder hands them over.
        for piece in samples.chunks(1234 * channels as usize) {
            meter.add(piece);
        }
        meter.finish()
    }

    /// The middle of band `band`, in Hz.
    fn middle_of(band: usize) -> f64 {
        let edges = band_edges_hz();
        f64::from((edges[band] * edges[band + 1]).sqrt())
    }

    /// The value a sine of `amplitude` in a band reads.
    fn value_of(amplitude: f64) -> i32 {
        (255.0 + 20.0 * amplitude.log10() / f64::from(DECIBELS_PER_STEP)).round() as i32
    }

    /// The frames away from the start and end, where a tone's onset and
    /// end do not spread across the bands.
    fn middle_frames(levels: &Levels) -> impl Iterator<Item = &[u8]> {
        let frames = levels.frames();
        (6..frames - 6).map(move |index| levels.frame(index))
    }

    #[test]
    fn a_tone_lands_in_its_band_at_its_level() {
        // A low band is narrower than a 46 ms window can tell apart: a
        // tone in one reads a little under its level, with the rest of it
        // in the bands beside.
        for (band, within) in [(6, 8), (16, 3), (27, 3)] {
            let levels = levels_of(2, 48_000, &sine(2, 48_000, middle_of(band), 0.5, 2.0));
            for frame in middle_frames(&levels) {
                // Half of full scale is 6 dB down.
                assert!(
                    (i32::from(frame[band]) - value_of(0.5)).abs() <= within,
                    "band {band}: {frame:?}"
                );
                assert_eq!(
                    frame.iter().max(),
                    Some(&frame[band]),
                    "band {band}: {frame:?}"
                );
                for (other, &value) in frame.iter().enumerate() {
                    if other.abs_diff(band) >= 4 {
                        // More than 37 dB under it.
                        assert!(
                            i32::from(value) + 100 < i32::from(frame[band]),
                            "band {band}, band {other}: {frame:?}"
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn there_is_a_frame_for_every_20_ms() {
        for (rate, seconds, frames) in [
            (48_000, 2.0, 100),
            (44_100, 1.01, 51),
            (22_050, 1.0, 50),
            (8_000, 0.5, 25),
        ] {
            let levels = levels_of(1, rate, &sine(1, rate, 440.0, 0.5, seconds));
            assert_eq!(levels.frames(), frames, "{rate} Hz, {seconds} s");
            assert_eq!((levels.frame_ms, levels.bands), (20, 32));
        }
    }

    #[test]
    fn silence_is_all_at_the_floor() {
        let levels = levels_of(2, 48_000, &vec![0.0; 48_000 * 2 * 3]);
        assert_eq!(levels.frames(), 150);
        assert!(levels.values.iter().all(|&value| value == 0));
    }

    #[test]
    fn a_quiet_recording_reads_quiet() {
        let tone = middle_of(16);
        let loud = levels_of(2, 48_000, &sine(2, 48_000, tone, 0.5, 2.0));
        let quiet = levels_of(2, 48_000, &sine(2, 48_000, tone, 0.05, 2.0));
        // A tenth of the amplitude is 20 dB down: 53 steps.
        for (loud, quiet) in middle_frames(&loud).zip(middle_frames(&quiet)) {
            let apart = i32::from(loud[16]) - i32::from(quiet[16]);
            assert!((apart - 53).abs() <= 2, "{loud:?} {quiet:?}");
        }
        // And -80 dBFS reads as that, not as loud as the recording gets.
        let faint = levels_of(2, 48_000, &sine(2, 48_000, tone, 0.0001, 2.0));
        for frame in middle_frames(&faint) {
            assert!(
                (i32::from(frame[16]) - value_of(0.0001)).abs() <= 3,
                "{frame:?}"
            );
        }
    }

    #[test]
    fn a_click_lands_in_the_frame_it_sounds_in() {
        const RATE: u32 = 48_000;
        // A millisecond of a high tone, wherever in frame 50 it falls.
        let band = 27;
        let mut heights = Vec::new();
        for into_frame_ms in [0.5, 5.0, 10.0, 15.0, 19.0] {
            let mut samples = vec![0.0f32; RATE as usize * 2];
            let start = ((50.0 * 20.0 + into_frame_ms) * f64::from(RATE) / 1000.0) as usize;
            for (offset, sample) in sine(1, RATE, middle_of(band), 0.8, 0.001)
                .iter()
                .enumerate()
            {
                samples[start + offset] = *sample;
            }
            let levels = levels_of(1, RATE, &samples);
            let height = i32::from(levels.frame(50)[band]);
            heights.push(height);
            // Nothing of it two frames either side.
            for other in [47, 48, 52, 53] {
                assert!(
                    i32::from(levels.frame(other)[band]) + 80 < height,
                    "{into_frame_ms} ms in, frame {other}: {:?}",
                    levels.frame(other)
                );
            }
            // And no frame has more of it than its own.
            for other in [49, 51] {
                assert!(
                    i32::from(levels.frame(other)[band]) <= height,
                    "{into_frame_ms} ms in, frame {other}"
                );
            }
        }
        // As high wherever in the frame it fell, within 2 dB.
        let (lowest, highest) = (heights.iter().min().unwrap(), heights.iter().max().unwrap());
        assert!(highest - lowest <= 6, "{heights:?}");
    }

    #[test]
    fn mono_and_stereo_agree() {
        let tone = middle_of(12);
        let mono = levels_of(1, 44_100, &sine(1, 44_100, tone, 0.3, 1.5));
        let stereo = levels_of(2, 44_100, &sine(2, 44_100, tone, 0.3, 1.5));
        assert_eq!(mono, stereo);
    }

    #[test]
    fn a_band_above_what_the_rate_can_hold_stays_at_the_floor() {
        // 22.05 kHz holds up to 11 kHz: the top bands are all above it.
        let levels = levels_of(1, 22_050, &sine(1, 22_050, 5_000.0, 0.5, 1.0));
        assert!((0..levels.frames()).all(|index| levels.frame(index)[31] == 0));
    }

    #[test]
    fn the_looks_do_not_drift() {
        // A click 30 seconds in is in frame 1500 at any sample rate.
        for rate in [44_100, 48_000, 22_050] {
            let mut samples = vec![0.0f32; rate as usize * 31];
            let start = (30.0 * f64::from(rate) + 0.010 * f64::from(rate)) as usize;
            for (offset, sample) in sine(1, rate, 3_000.0, 0.8, 0.001).iter().enumerate() {
                samples[start + offset] = *sample;
            }
            let levels = levels_of(1, rate, &samples);
            let loudest = (0..levels.frames())
                .max_by_key(|&index| {
                    levels
                        .frame(index)
                        .iter()
                        .map(|&v| u32::from(v))
                        .sum::<u32>()
                })
                .unwrap();
            assert_eq!(loudest, 1500, "{rate} Hz");
        }
    }

    #[test]
    fn levels_survive_bytes() {
        let levels = levels_of(1, 48_000, &sine(1, 48_000, 440.0, 0.5, 1.0));
        let bytes = levels.to_bytes();
        assert_eq!(&bytes[..4], b"MLVL");
        assert_eq!(bytes[4], 2);
        assert_eq!(bytes.len(), 12 + 50 * 32);
        assert_eq!(Levels::from_bytes(&bytes), Some(levels.clone()));
        // The first frame as it is, and each one after as how far it is
        // from the one before.
        assert_eq!(&bytes[12..12 + 32], levels.frame(0));
        for band in 0..32 {
            assert_eq!(
                bytes[12 + 20 * 32 + band],
                levels.frame(20)[band].wrapping_sub(levels.frame(19)[band])
            );
        }
        // The tone's own band is steady once the tone is: a step at most.
        assert!((20..30).all(|frame| matches!(bytes[12 + frame * 32 + 13], 0 | 1 | 255)));

        let mut wrong = bytes.clone();
        wrong[0] = b'X';
        assert_eq!(Levels::from_bytes(&wrong), None);
        assert_eq!(Levels::from_bytes(&bytes[..bytes.len() - 1]), None);
        assert_eq!(Levels::from_bytes(&bytes[..8]), None);
        // The format before is not read as this one.
        assert_eq!(Levels::from_bytes(&levels.to_legacy_bytes()), None);
    }

    #[test]
    fn players_made_before_get_what_they_read() {
        // Loud for two seconds, then a tenth of the amplitude.
        let tone = middle_of(16);
        let mut samples = sine(1, 48_000, tone, 0.5, 2.0);
        samples.extend(sine(1, 48_000, tone, 0.05, 2.0));
        let bytes = levels_of(1, 48_000, &samples).to_legacy_bytes();
        assert_eq!(&bytes[..4], b"MLVL");
        // Format 1, sixteen bands, 50 ms, eighty frames.
        assert_eq!(bytes[4], 1);
        assert_eq!(bytes[5], 16);
        assert_eq!(u16::from_le_bytes([bytes[6], bytes[7]]), 50);
        assert_eq!(
            u32::from_le_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]),
            80
        );
        assert_eq!(bytes.len(), 12 + 80 * 16);
        let frame = |index: usize| &bytes[12 + index * 16..12 + (index + 1) * 16];
        // Band 16 of these is in band 8 of those: at the top while loud,
        // and half way down the 40 dB while 20 dB quieter.
        assert!(frame(20)[8] >= 250, "{:?}", frame(20));
        assert!(frame(60)[8].abs_diff(128) <= 8, "{:?}", frame(60));
        for (band, &value) in frame(20).iter().enumerate() {
            if band.abs_diff(8) >= 3 {
                assert_eq!(value, 0, "band {band}: {:?}", frame(20));
            }
        }
    }

    #[test]
    fn levels_kept_from_before_go_out_as_they_were() {
        let bytes = legacy_bytes(50, 16, &[7; 48]);
        assert_eq!(&bytes[..6], b"MLVL\x01\x10");
        assert_eq!(
            u32::from_le_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]),
            3
        );
        assert_eq!(&bytes[12..], &[7; 48]);
    }
}
