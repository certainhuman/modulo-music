//! Measuring how loud a recording sounds, so that players can even out the
//! volume between tracks from different sources.
//!
//! Loudness is measured as EBU R 128 describes (ITU-R BS.1770): the
//! integrated loudness of the whole file in LUFS, and its true peak in dBTP.
//! A player turns these into a gain: target loudness minus measured loudness,
//! limited so that the true peak stays below full scale.

use std::fs::File;
use std::path::Path;

use ebur128::{Channel, EbuR128, Mode};
use symphonia::core::codecs::audio::AudioDecoderOptions;
use symphonia::core::errors::Error as DecodeError;
use symphonia::core::formats::probe::Hint;
use symphonia::core::formats::{FormatOptions, TrackType};
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;

use crate::levels::{Levels, LevelsMeter};

/// How loud a file is.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Loudness {
    /// Integrated loudness, in LUFS. Typically between -25 and -5.
    pub integrated_lufs: f64,
    /// The highest true peak of any channel, in dBTP. 0 is full scale, and
    /// lossy files often go a little above it.
    pub true_peak_dbtp: f64,
}

#[derive(Debug, thiserror::Error)]
pub enum LoudnessError {
    /// The container or codec is not one this crate can decode, such as Opus.
    /// Something else, such as ffmpeg, may still be able to.
    #[error("cannot decode this kind of file here: {0}")]
    Unsupported(String),
    #[error("could not read the file: {0}")]
    Io(#[from] std::io::Error),
    #[error("could not decode the audio: {0}")]
    Decode(String),
    /// The audio has too few channels, too many, or no sample rate.
    #[error("unusable audio layout: {0}")]
    Layout(String),
    /// Nothing loud enough to measure: silence, or too short to gate.
    #[error("the audio is silent")]
    Silent,
}

/// Measures audio fed to it as interleaved 32-bit float samples.
///
/// [`measure_file`] uses this with its own decoder. Code that decodes some
/// other way, such as by running ffmpeg, can feed it directly and get the
/// same answer.
pub struct Meter {
    inner: EbuR128,
    channels: u32,
}

/// More channels than any music file has; the meter refuses beyond this.
const MAX_CHANNELS: u32 = 64;

impl Meter {
    pub fn new(channels: u32, sample_rate_hz: u32) -> Result<Self, LoudnessError> {
        if channels == 0 || channels > MAX_CHANNELS {
            return Err(LoudnessError::Layout(format!("{channels} channels")));
        }
        if sample_rate_hz == 0 {
            return Err(LoudnessError::Layout("no sample rate".into()));
        }
        let mut inner = EbuR128::new(channels, sample_rate_hz, Mode::I | Mode::TRUE_PEAK)
            .map_err(|error| LoudnessError::Layout(format!("{error:?}")))?;
        if channels == 1 {
            // A mono recording plays from both speakers, so it is heard
            // 3 dB louder than one channel of a stereo pair would be.
            inner
                .set_channel(0, Channel::DualMono)
                .map_err(|error| LoudnessError::Layout(format!("{error:?}")))?;
        }
        Ok(Self { inner, channels })
    }

    pub fn channels(&self) -> u32 {
        self.channels
    }

    /// Adds samples, interleaved by channel. A trailing partial frame is
    /// ignored.
    pub fn add(&mut self, interleaved: &[f32]) -> Result<(), LoudnessError> {
        let whole = interleaved.len() - interleaved.len() % self.channels as usize;
        if whole == 0 {
            return Ok(());
        }
        self.inner
            .add_frames_f32(&interleaved[..whole])
            .map_err(|error| LoudnessError::Decode(format!("{error:?}")))
    }

    pub fn finish(self) -> Result<Loudness, LoudnessError> {
        let integrated_lufs = self
            .inner
            .loudness_global()
            .map_err(|error| LoudnessError::Decode(format!("{error:?}")))?;
        if !integrated_lufs.is_finite() {
            return Err(LoudnessError::Silent);
        }
        let mut peak: f64 = 0.0;
        for channel in 0..self.channels {
            let channel_peak = self
                .inner
                .true_peak(channel)
                .map_err(|error| LoudnessError::Decode(format!("{error:?}")))?;
            peak = peak.max(channel_peak);
        }
        if peak <= 0.0 {
            return Err(LoudnessError::Silent);
        }
        Ok(Loudness {
            integrated_lufs,
            true_peak_dbtp: 20.0 * peak.log10(),
        })
    }
}

/// What one decode of a file says about it: how loud it is, and its levels
/// from moment to moment.
#[derive(Debug, Clone, PartialEq)]
pub struct Analysis {
    /// `None` when the audio is silent.
    pub loudness: Option<Loudness>,
    pub levels: Levels,
}

/// Measures loudness and works out levels from the same samples, so that a
/// file is decoded once for both.
pub struct Meters {
    loudness: Meter,
    levels: LevelsMeter,
}

impl Meters {
    pub fn new(channels: u32, sample_rate_hz: u32) -> Result<Self, LoudnessError> {
        Ok(Self {
            loudness: Meter::new(channels, sample_rate_hz)?,
            levels: LevelsMeter::new(channels, sample_rate_hz)?,
        })
    }

    pub fn channels(&self) -> u32 {
        self.loudness.channels()
    }

    /// Adds samples, interleaved by channel. A trailing partial frame is
    /// ignored.
    pub fn add(&mut self, interleaved: &[f32]) -> Result<(), LoudnessError> {
        self.loudness.add(interleaved)?;
        self.levels.add(interleaved);
        Ok(())
    }

    /// Silent audio still has levels, all at the floor; it has no loudness.
    pub fn finish(self) -> Result<Analysis, LoudnessError> {
        let loudness = match self.loudness.finish() {
            Ok(loudness) => Some(loudness),
            Err(LoudnessError::Silent) => None,
            Err(error) => return Err(error),
        };
        Ok(Analysis {
            loudness,
            levels: self.levels.finish(),
        })
    }
}

/// What a file's decoded samples are fed to.
trait Feed: Sized {
    fn open(channels: u32, sample_rate_hz: u32) -> Result<Self, LoudnessError>;
    fn add(&mut self, interleaved: &[f32]) -> Result<(), LoudnessError>;
}

impl Feed for Meter {
    fn open(channels: u32, sample_rate_hz: u32) -> Result<Self, LoudnessError> {
        Meter::new(channels, sample_rate_hz)
    }

    fn add(&mut self, interleaved: &[f32]) -> Result<(), LoudnessError> {
        Meter::add(self, interleaved)
    }
}

impl Feed for Meters {
    fn open(channels: u32, sample_rate_hz: u32) -> Result<Self, LoudnessError> {
        Meters::new(channels, sample_rate_hz)
    }

    fn add(&mut self, interleaved: &[f32]) -> Result<(), LoudnessError> {
        Meters::add(self, interleaved)
    }
}

/// Decodes the file at `path` and measures it.
///
/// This reads and decodes the whole file, which takes a noticeable fraction
/// of a second per track even in an optimized build, so run it on a thread
/// that may block.
pub fn measure_file(path: impl AsRef<Path>) -> Result<Loudness, LoudnessError> {
    decode_into::<Meter>(path.as_ref())?
        .ok_or(LoudnessError::Silent)?
        .finish()
}

/// Decodes the file at `path` once, and measures its loudness and works out
/// its levels. As slow as [`measure_file`], and to be run the same way.
pub fn analyze_file(path: impl AsRef<Path>) -> Result<Analysis, LoudnessError> {
    decode_into::<Meters>(path.as_ref())?
        .ok_or(LoudnessError::Silent)?
        .finish()
}

/// Decodes the file at `path` into a new `F`, or `None` if it held no audio
/// at all.
fn decode_into<F: Feed>(path: &Path) -> Result<Option<F>, LoudnessError> {
    let file = File::open(path)?;
    let stream = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(extension) = path.extension().and_then(|extension| extension.to_str()) {
        hint.with_extension(extension);
    }

    let mut format = symphonia::default::get_probe()
        .probe(
            &hint,
            stream,
            FormatOptions::default(),
            MetadataOptions::default(),
        )
        .map_err(opening_error)?;
    let track = format
        .default_track(TrackType::Audio)
        .ok_or_else(|| LoudnessError::Unsupported("no audio track".into()))?;
    let track_id = track.id;
    let parameters = track
        .codec_params
        .as_ref()
        .and_then(|parameters| parameters.audio())
        .ok_or_else(|| LoudnessError::Unsupported("no audio track".into()))?;
    let mut decoder = symphonia::default::get_codecs()
        .make_audio_decoder(parameters, &AudioDecoderOptions::default())
        .map_err(opening_error)?;

    let mut meter: Option<(F, u32, u32)> = None;
    let mut samples: Vec<f32> = Vec::new();
    loop {
        let packet = match format.next_packet() {
            Ok(Some(packet)) => packet,
            Ok(None) => break,
            // Some demuxers report the end of the stream this way.
            Err(DecodeError::IoError(error))
                if error.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break;
            }
            Err(error) => return Err(LoudnessError::Decode(error.to_string())),
        };
        if packet.track_id != track_id {
            continue;
        }
        let audio = match decoder.decode(&packet) {
            Ok(audio) => audio,
            // A damaged packet is skipped, as a player would.
            Err(DecodeError::DecodeError(_)) => continue,
            Err(error) => return Err(LoudnessError::Decode(error.to_string())),
        };
        let spec = audio.spec();
        let channels = spec.channels().count() as u32;
        let rate = spec.rate();
        let meter = match &mut meter {
            Some((meter, kept_channels, kept_rate))
                if *kept_channels == channels && *kept_rate == rate =>
            {
                meter
            }
            // Something that resamples to one rate and layout, such as
            // ffmpeg, can still measure it.
            Some(_) => {
                return Err(LoudnessError::Layout(
                    "the number of channels or the sample rate changes partway through".into(),
                ));
            }
            None => &mut meter.insert((F::open(channels, rate)?, channels, rate)).0,
        };
        samples.resize(audio.samples_interleaved(), 0.0);
        audio.copy_to_slice_interleaved(&mut samples);
        meter.add(&samples)?;
    }

    Ok(meter.map(|(meter, _, _)| meter))
}

fn opening_error(error: DecodeError) -> LoudnessError {
    match error {
        DecodeError::Unsupported(what) => LoudnessError::Unsupported(what.to_owned()),
        DecodeError::IoError(error) => LoudnessError::Io(error),
        other => LoudnessError::Decode(other.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use std::f64::consts::TAU;
    use std::io::Write as _;

    use super::*;

    /// A sine wave at `frequency` Hz with peaks at `amplitude` (1.0 is full
    /// scale), `seconds` long, as interleaved samples.
    fn sine(channels: u32, rate: u32, frequency: f64, amplitude: f64, seconds: f64) -> Vec<f32> {
        let frames = (rate as f64 * seconds) as usize;
        let mut samples = Vec::with_capacity(frames * channels as usize);
        for frame in 0..frames {
            let value = amplitude * (TAU * frequency * frame as f64 / rate as f64).sin();
            for _ in 0..channels {
                samples.push(value as f32);
            }
        }
        samples
    }

    /// 16-bit PCM WAV bytes for interleaved samples.
    fn wav(channels: u16, rate: u32, samples: &[f32]) -> Vec<u8> {
        let data_len = (samples.len() * 2) as u32;
        let mut bytes = Vec::with_capacity(44 + data_len as usize);
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&(36 + data_len).to_le_bytes());
        bytes.extend_from_slice(b"WAVEfmt ");
        bytes.extend_from_slice(&16u32.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes());
        bytes.extend_from_slice(&channels.to_le_bytes());
        bytes.extend_from_slice(&rate.to_le_bytes());
        bytes.extend_from_slice(&(rate * u32::from(channels) * 2).to_le_bytes());
        bytes.extend_from_slice(&(channels * 2).to_le_bytes());
        bytes.extend_from_slice(&16u16.to_le_bytes());
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&data_len.to_le_bytes());
        for sample in samples {
            let value = (sample.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i16;
            bytes.extend_from_slice(&value.to_le_bytes());
        }
        bytes
    }

    // EBU Tech 3341's first test signal: a 1 kHz sine peaking at -23 dBFS in
    // both channels of a stereo signal reads -23 LUFS.
    const REFERENCE_AMPLITUDE: f64 = 0.070_794_578; // 10^(-23/20)
    const REFERENCE_LUFS: f64 = -23.0;

    #[test]
    fn the_ebu_reference_tone_measures_minus_23() {
        let mut meter = Meter::new(2, 48_000).unwrap();
        meter
            .add(&sine(2, 48_000, 1000.0, REFERENCE_AMPLITUDE, 10.0))
            .unwrap();
        let loudness = meter.finish().unwrap();

        assert!(
            (loudness.integrated_lufs - REFERENCE_LUFS).abs() < 0.5,
            "{loudness:?}"
        );
        assert!(
            (loudness.true_peak_dbtp - -23.0).abs() < 0.5,
            "{loudness:?}"
        );
    }

    #[test]
    fn halving_the_amplitude_takes_6_db_off() {
        let measure = |amplitude| {
            let mut meter = Meter::new(2, 44_100).unwrap();
            meter.add(&sine(2, 44_100, 1000.0, amplitude, 5.0)).unwrap();
            meter.finish().unwrap()
        };
        let loud = measure(0.5);
        let quiet = measure(0.25);

        let difference = loud.integrated_lufs - quiet.integrated_lufs;
        assert!((difference - 6.02).abs() < 0.1, "{loud:?} {quiet:?}");
    }

    #[test]
    fn a_mono_file_counts_as_heard_from_both_speakers() {
        let mut mono = Meter::new(1, 48_000).unwrap();
        mono.add(&sine(1, 48_000, 1000.0, REFERENCE_AMPLITUDE, 5.0))
            .unwrap();
        let mut stereo = Meter::new(2, 48_000).unwrap();
        stereo
            .add(&sine(2, 48_000, 1000.0, REFERENCE_AMPLITUDE, 5.0))
            .unwrap();

        let mono = mono.finish().unwrap();
        let stereo = stereo.finish().unwrap();
        assert!(
            (mono.integrated_lufs - stereo.integrated_lufs).abs() < 0.1,
            "{mono:?} {stereo:?}"
        );
    }

    #[test]
    fn silence_has_no_loudness() {
        let mut meter = Meter::new(2, 48_000).unwrap();
        meter.add(&vec![0.0; 48_000 * 2 * 3]).unwrap();
        assert!(matches!(meter.finish(), Err(LoudnessError::Silent)));
    }

    #[test]
    fn a_wav_file_is_decoded_and_measured() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("tone.wav");
        let samples = sine(2, 48_000, 1000.0, REFERENCE_AMPLITUDE, 5.0);
        std::fs::File::create(&path)
            .unwrap()
            .write_all(&wav(2, 48_000, &samples))
            .unwrap();

        let loudness = measure_file(&path).unwrap();

        assert!(
            (loudness.integrated_lufs - REFERENCE_LUFS).abs() < 0.5,
            "{loudness:?}"
        );
    }

    #[test]
    fn a_wav_file_is_analyzed_in_one_decode() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("tone.wav");
        let samples = sine(2, 48_000, 1000.0, REFERENCE_AMPLITUDE, 5.0);
        std::fs::write(&path, wav(2, 48_000, &samples)).unwrap();

        let analysis = analyze_file(&path).unwrap();

        let loudness = analysis.loudness.unwrap();
        assert!(
            (loudness.integrated_lufs - REFERENCE_LUFS).abs() < 0.5,
            "{loudness:?}"
        );
        assert_eq!(analysis.levels.frames(), 250);
        // 1 kHz is in the eighteenth band, where nothing else is as loud.
        let frame = analysis.levels.frame(125);
        assert_eq!(frame.iter().max(), Some(&frame[17]), "{frame:?}");
        assert!(frame[17] > 150, "{frame:?}");
    }

    #[test]
    fn a_silent_wav_has_levels_but_no_loudness() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("silence.wav");
        std::fs::write(&path, wav(2, 48_000, &vec![0.0; 48_000 * 2 * 2])).unwrap();

        let analysis = analyze_file(&path).unwrap();

        assert_eq!(analysis.loudness, None);
        assert_eq!(analysis.levels.frames(), 100);
        assert!(analysis.levels.values.iter().all(|&value| value == 0));
    }

    #[test]
    fn a_file_that_is_not_audio_is_unsupported() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("notes.txt");
        std::fs::write(&path, b"not audio at all, just some words").unwrap();

        assert!(matches!(
            measure_file(&path),
            Err(LoudnessError::Unsupported(_))
        ));
    }
}
