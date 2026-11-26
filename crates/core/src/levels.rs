//! How loud a recording is from moment to moment, band by band, so that a
//! player can draw bars that move with the music.
//!
//! Twenty times a second, the audio is mixed to mono, windowed and taken
//! through an FFT, and its power summed into sixteen bands from 40 Hz to
//! 16 kHz, each about half an octave wide. Each band is then scaled to how
//! loud that band gets in the track's own loud passages, so quiet and loud
//! masters move alike, as players even their volume out anyway, while a
//! quiet passage still looks quieter than a loud one. A value is a byte: 0
//! for the band's quiet floor, 255 for its loudest.

use symphonia::core::dsp::complex::Complex;
use symphonia::core::dsp::fft::Fft;

use crate::loudness::LoudnessError;

/// How long a frame is: 20 frames a second.
pub const FRAME_MS: u16 = 50;
/// How many bands each frame has.
pub const BANDS: usize = 16;
/// Where the lowest band starts and the highest ends.
pub const LOWEST_HZ: f32 = 40.0;
pub const HIGHEST_HZ: f32 = 16_000.0;
/// Which analysis made a set of levels. Raised whenever anything below
/// changes how they come out, so that what was worked out before is worked
/// out again.
pub const ANALYSIS_VERSION: u32 = 1;
/// Three hours of frames. A longer file has levels for its first three
/// hours only.
pub const MAX_FRAMES: usize = 3 * 60 * 60 * 1000 / FRAME_MS as usize;

/// How many decibels below a band's loudest its floor is.
const RANGE_DB: f32 = 40.0;
/// A band's loudest is how loud it is in all but its loudest 2% of frames,
/// so that a single crash does not flatten the rest.
const REFERENCE_PERCENTILE: f32 = 0.98;
/// How far above the loudest band's level a quieter band's own may be lifted:
/// further than this, and it would look as busy as the main ones.
const MAX_LIFT_DB: f32 = 15.0;
/// No band is scaled to anything quieter than this, so near-silence stays
/// near the floor rather than being lifted to fill the bars.
const MIN_CEILING_DB: f32 = -40.0;
/// Silence, as power: -120 dB.
const POWER_FLOOR: f32 = 1e-12;

/// The levels' bytes begin with this, then [`FORMAT_VERSION`].
const MAGIC: &[u8; 4] = b"MLVL";
/// How the bytes are laid out, which is not how they were worked out:
/// that is [`ANALYSIS_VERSION`].
const FORMAT_VERSION: u8 = 1;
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

    /// The levels as sent to players: `MLVL`, the format version, the
    /// number of bands, the frame length in milliseconds (u16) and the
    /// number of frames (u32), little-endian, then the values.
    pub fn to_bytes(&self) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(HEADER_LEN + self.values.len());
        bytes.extend_from_slice(MAGIC);
        bytes.push(FORMAT_VERSION);
        bytes.push(self.bands);
        bytes.extend_from_slice(&self.frame_ms.to_le_bytes());
        bytes.extend_from_slice(&(self.frames() as u32).to_le_bytes());
        bytes.extend_from_slice(&self.values);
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
        let values = &bytes[HEADER_LEN..];
        if values.len() != frames.checked_mul(usize::from(bands))? {
            return None;
        }
        Some(Self {
            frame_ms,
            bands,
            values: values.to_vec(),
        })
    }
}

/// Where each band starts and ends, in Hz: `BANDS + 1` edges, evenly spaced
/// in pitch from [`LOWEST_HZ`] to [`HIGHEST_HZ`].
pub fn band_edges_hz() -> [f32; BANDS + 1] {
    let ratio = HIGHEST_HZ / LOWEST_HZ;
    std::array::from_fn(|index| LOWEST_HZ * ratio.powf(index as f32 / BANDS as f32))
}

/// Works out [`Levels`] from audio fed to it as interleaved 32-bit float
/// samples, as [`crate::loudness::Meter`] does loudness.
pub struct LevelsMeter {
    channels: usize,
    rate: u64,
    fft: Fft,
    window: Vec<f32>,
    /// Turns a band's summed |X|² into the power of a sine: a sine of
    /// amplitude A reads A².
    scale: f32,
    /// Each band's FFT bins, `[start, end)`; empty above the Nyquist
    /// frequency.
    bins: [(usize, usize); BANDS],
    /// Mono samples not yet past, the first of them sample `first`.
    pending: Vec<f32>,
    first: u64,
    /// How many mono samples have been added.
    received: u64,
    /// The frame to work out next.
    next: usize,
    spectrum: Vec<Complex<f32>>,
    mono: Vec<f32>,
    /// Each frame's bands, in dB.
    decibels: Vec<[f32; BANDS]>,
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
        // At least a frame's worth, to the next power of two: 4096 samples
        // at 44.1 and 48 kHz, about 11 Hz a bin.
        let size = ((rate * u64::from(FRAME_MS)).div_ceil(1000) as usize)
            .next_power_of_two()
            .clamp(64, symphonia::core::dsp::fft::MAX_SIZE);
        // A periodic Hann window.
        let window: Vec<f32> = (0..size)
            .map(|index| {
                let phase = std::f32::consts::TAU * index as f32 / size as f32;
                0.5 - 0.5 * phase.cos()
            })
            .collect();
        let energy: f32 = window.iter().map(|weight| weight * weight).sum();
        let scale = 4.0 / (size as f32 * energy);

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

        Ok(Self {
            channels: channels as usize,
            rate,
            fft: Fft::new(size),
            window,
            scale,
            bins,
            pending: Vec::new(),
            first: 0,
            received: 0,
            next: 0,
            spectrum: vec![Complex::default(); size],
            mono: Vec::new(),
            decibels: Vec::new(),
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

        let half = self.window.len() as u64 / 2;
        while self.next < MAX_FRAMES && self.center(self.next) + half <= self.received {
            self.analyze(self.next);
            self.next += 1;
        }
        // What no frame to come will look at again.
        let needed = self.center(self.next).saturating_sub(half);
        let dead = needed.saturating_sub(self.first) as usize;
        if dead > self.window.len() {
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
        scale_to_bytes(&self.decibels)
    }

    /// Where frame `index` starts, in samples, without drift.
    fn start(&self, index: usize) -> u64 {
        index as u64 * self.rate * u64::from(FRAME_MS) / 1000
    }

    /// The sample frame `index`'s window is centered on.
    fn center(&self, index: usize) -> u64 {
        (self.start(index) + self.start(index + 1)) / 2
    }

    /// Enough frames to cover every sample added.
    fn frame_count(&self) -> usize {
        (self.received * 1000).div_ceil(self.rate * u64::from(FRAME_MS)) as usize
    }

    fn analyze(&mut self, index: usize) {
        let size = self.window.len();
        let from = self.center(index) as i64 - (size / 2) as i64;
        for (offset, slot) in self.spectrum.iter_mut().enumerate() {
            let at = from + offset as i64;
            let sample = if at < self.first as i64 || at >= self.received as i64 {
                0.0
            } else {
                self.pending[(at - self.first as i64) as usize]
            };
            *slot = Complex::new(sample * self.window[offset], 0.0);
        }
        self.fft.fft_inplace(&mut self.spectrum);

        let mut frame = [0.0; BANDS];
        for (band, &(start, end)) in self.bins.iter().enumerate() {
            let power: f32 = self.spectrum[start..end]
                .iter()
                .map(|bin| bin.norm_sqr())
                .sum::<f32>()
                * self.scale;
            frame[band] = 10.0 * power.max(POWER_FLOOR).log10();
        }
        self.decibels.push(frame);
    }
}

/// Scales each band to its own loud passages, within limits, and makes
/// bytes of it.
fn scale_to_bytes(decibels: &[[f32; BANDS]]) -> Levels {
    let mut values = Vec::with_capacity(decibels.len() * BANDS);
    if !decibels.is_empty() {
        let mut column = Vec::with_capacity(decibels.len());
        let references: [f32; BANDS] = std::array::from_fn(|band| {
            column.clear();
            column.extend(decibels.iter().map(|frame| frame[band]));
            let at = ((column.len() - 1) as f32 * REFERENCE_PERCENTILE).round() as usize;
            let (_, reference, _) = column.select_nth_unstable_by(at, f32::total_cmp);
            *reference
        });
        let loudest = references.iter().copied().fold(f32::MIN, f32::max);
        let ceilings =
            references.map(|reference| reference.max(loudest - MAX_LIFT_DB).max(MIN_CEILING_DB));
        for frame in decibels {
            for band in 0..BANDS {
                let floor = ceilings[band] - RANGE_DB;
                let height = ((frame[band] - floor) / RANGE_DB).clamp(0.0, 1.0);
                values.push((height * 255.0).round() as u8);
            }
        }
    }
    Levels {
        frame_ms: FRAME_MS,
        bands: BANDS as u8,
        values,
    }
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

    /// The frames away from the start and end, where a tone's onset and
    /// end do not spread across the bands.
    fn middle_frames(levels: &Levels) -> impl Iterator<Item = &[u8]> {
        let frames = levels.frames();
        (4..frames - 4).map(move |index| levels.frame(index))
    }

    #[test]
    fn a_tone_lands_in_its_band() {
        for band in [3, 8, 13] {
            let levels = levels_of(2, 48_000, &sine(2, 48_000, middle_of(band), 0.5, 2.0));
            for frame in middle_frames(&levels) {
                assert!(frame[band] >= 250, "band {band}: {frame:?}");
                for (other, &value) in frame.iter().enumerate() {
                    if other.abs_diff(band) >= 2 {
                        assert_eq!(value, 0, "band {band}, band {other}: {frame:?}");
                    }
                }
            }
        }
    }

    #[test]
    fn there_is_a_frame_for_every_50_ms() {
        for (rate, seconds, frames) in [
            (48_000, 2.0, 40),
            (44_100, 1.01, 21),
            (22_050, 1.0, 20),
            (8_000, 0.5, 10),
        ] {
            let levels = levels_of(1, rate, &sine(1, rate, 440.0, 0.5, seconds));
            assert_eq!(levels.frames(), frames, "{rate} Hz, {seconds} s");
            assert_eq!((levels.frame_ms, levels.bands), (50, 16));
        }
    }

    #[test]
    fn silence_is_all_at_the_floor() {
        let levels = levels_of(2, 48_000, &vec![0.0; 48_000 * 2 * 3]);
        assert_eq!(levels.frames(), 60);
        assert!(levels.values.iter().all(|&value| value == 0));
    }

    #[test]
    fn quiet_and_loud_recordings_look_alike() {
        let tone = middle_of(8);
        let loud = levels_of(2, 48_000, &sine(2, 48_000, tone, 0.5, 2.0));
        let quiet = levels_of(2, 48_000, &sine(2, 48_000, tone, 0.02, 2.0));
        for (loud, quiet) in middle_frames(&loud).zip(middle_frames(&quiet)) {
            assert!(loud[8].abs_diff(quiet[8]) <= 2, "{loud:?} {quiet:?}");
        }
    }

    #[test]
    fn a_quieter_passage_looks_quieter() {
        let tone = middle_of(8);
        let mut samples = sine(1, 48_000, tone, 0.5, 2.0);
        // A tenth of the amplitude, 20 dB down: half way down the 40 dB.
        samples.extend(sine(1, 48_000, tone, 0.05, 2.0));
        let levels = levels_of(1, 48_000, &samples);
        let quiet = levels.frame(60)[8];
        assert!(quiet.abs_diff(128) <= 8, "{:?}", levels.frame(60));
        assert!(levels.frame(20)[8] >= 250, "{:?}", levels.frame(20));
    }

    #[test]
    fn near_silence_is_not_made_loud() {
        // -80 dBFS.
        let levels = levels_of(2, 48_000, &sine(2, 48_000, middle_of(8), 0.0001, 2.0));
        assert!(levels.values.iter().all(|&value| value <= 10));
    }

    #[test]
    fn mono_and_stereo_agree() {
        let tone = middle_of(6);
        let mono = levels_of(1, 44_100, &sine(1, 44_100, tone, 0.3, 1.5));
        let stereo = levels_of(2, 44_100, &sine(2, 44_100, tone, 0.3, 1.5));
        assert_eq!(mono, stereo);
    }

    #[test]
    fn a_band_above_what_the_rate_can_hold_stays_at_the_floor() {
        // 22.05 kHz holds up to 11 kHz: the top band is all above it.
        let levels = levels_of(1, 22_050, &sine(1, 22_050, 5_000.0, 0.5, 1.0));
        assert!((0..levels.frames()).all(|index| levels.frame(index)[15] == 0));
    }

    #[test]
    fn levels_survive_bytes() {
        let levels = levels_of(1, 48_000, &sine(1, 48_000, 440.0, 0.5, 1.0));
        let bytes = levels.to_bytes();
        assert_eq!(&bytes[..4], b"MLVL");
        assert_eq!(bytes.len(), 12 + 20 * 16);
        assert_eq!(Levels::from_bytes(&bytes), Some(levels));

        let mut wrong = bytes.clone();
        wrong[0] = b'X';
        assert_eq!(Levels::from_bytes(&wrong), None);
        assert_eq!(Levels::from_bytes(&bytes[..bytes.len() - 1]), None);
        assert_eq!(Levels::from_bytes(&bytes[..8]), None);
    }
}
