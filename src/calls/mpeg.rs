//! Speech for a call, as MPEG audio.
//!
//! The meeting server takes speech only as `audio/mp3`, and decodes it with ffmpeg, which reads all
//! three MPEG audio layers. This writes Layer I (ISO/IEC 11172-3, and 13818-3 for 24 kHz): it needs
//! no psychoacoustic model or Huffman tables, so it fits in one page, and at 192 kbit/s speech
//! sounds the same as the original. The Rust encoders for Layer III are LGPL, and none is needed.

use std::f64::consts::PI;
use std::sync::OnceLock;

/// What Heron's voices render at.
pub const SAMPLE_RATE: usize = 24_000;
/// Samples in one frame: 12 from each of 32 bands.
const FRAME: usize = 384;
/// Bytes in one frame at 192 kbit/s and 24 kHz.
const FRAME_BYTES: usize = 384;
/// MPEG-2 Layer I, no checksum, 192 kbit/s, 24 kHz, no padding, one channel.
const HEADER: [u8; 4] = [0xFF, 0xF7, 0xC4, 0xC0];
const BANDS: usize = 32;
/// What the 32 allocations of 4 bits and the header leave for scale factors and samples.
const BUDGET: usize = FRAME_BYTES * 8 - 32 - BANDS * 4;

/// The first half and the middle of the standard's window (table C.1 of ISO/IEC 11172-3), in
/// 1/65536ths and 32 times its size, as the decoder uses it. The second half mirrors it.
#[rustfmt::skip]
const WINDOW: [i32; 257] = [
    0, -1, -1, -1, -1, -1, -1, -2, -2, -2, -2, -3, -3, -4, -4, -5,
    -5, -6, -7, -7, -8, -9, -10, -11, -13, -14, -16, -17, -19, -21, -24, -26,
    -29, -31, -35, -38, -41, -45, -49, -53, -58, -63, -68, -73, -79, -85, -91, -97,
    -104, -111, -117, -125, -132, -139, -147, -154, -161, -169, -176, -183, -190, -196, -202, -208,
    213, 218, 222, 225, 227, 228, 228, 227, 224, 221, 215, 208, 200, 189, 177, 163,
    146, 127, 106, 83, 57, 29, -2, -36, -72, -111, -153, -197, -244, -294, -347, -401,
    -459, -519, -581, -645, -711, -779, -848, -919, -991, -1064, -1137, -1210, -1283, -1356, -1428, -1498,
    -1567, -1634, -1698, -1759, -1817, -1870, -1919, -1962, -2001, -2032, -2057, -2075, -2085, -2087, -2080, -2063,
    2037, 2000, 1952, 1893, 1822, 1739, 1644, 1535, 1414, 1280, 1131, 970, 794, 605, 402, 185,
    -45, -288, -545, -814, -1095, -1388, -1692, -2006, -2330, -2663, -3004, -3351, -3705, -4063, -4425, -4788,
    -5153, -5517, -5879, -6237, -6589, -6935, -7271, -7597, -7910, -8209, -8491, -8755, -8998, -9219, -9416, -9585,
    -9727, -9838, -9916, -9959, -9966, -9935, -9863, -9750, -9592, -9389, -9139, -8840, -8492, -8092, -7640, -7134,
    6574, 5959, 5288, 4561, 3776, 2935, 2037, 1082, 70, -998, -2122, -3300, -4533, -5818, -7154, -8540,
    -9975, -11455, -12980, -14548, -16155, -17799, -19478, -21189, -22929, -24694, -26482, -28289, -30112, -31947, -33791, -35640,
    -37489, -39336, -41176, -43006, -44821, -46617, -48390, -50137, -51853, -53534, -55178, -56778, -58333, -59838, -61289, -62684,
    -64019, -65290, -66494, -67629, -68692, -69679, -70590, -71420, -72169, -72835, -73415, -73908, -74313, -74630, -74856, -74992,
    75038,
];

struct Tables {
    window: [f64; 512],
    /// `cos((2k+1)(i-16)π/64)` for band `k` and folded sample `i`.
    matrix: Vec<[f64; 64]>,
    scale: [f64; 63],
}

fn tables() -> &'static Tables {
    static TABLES: OnceLock<Tables> = OnceLock::new();
    TABLES.get_or_init(|| {
        let mut window = [0.0; 512];
        for (i, w) in window.iter_mut().enumerate() {
            let value = if i <= 256 {
                WINDOW[i]
            } else if i % 64 == 0 {
                WINDOW[512 - i]
            } else {
                -WINDOW[512 - i]
            };
            *w = f64::from(value) / 65536.0 / 32.0;
        }
        let matrix = (0..BANDS)
            .map(|k| std::array::from_fn(|i| ((2 * k + 1) as f64 * (i as f64 - 16.0) * PI / 64.0).cos()))
            .collect();
        let scale = std::array::from_fn(|i| 2.0 * 2f64.powf(-(i as f64) / 3.0));
        Tables { window, matrix, scale }
    })
}

/// Bits, most significant first.
struct Bits {
    out: Vec<u8>,
    used: usize,
}

impl Bits {
    fn put(&mut self, value: u32, count: usize) {
        for bit in (0..count).rev() {
            if self.used.is_multiple_of(8) {
                self.out.push(0);
            }
            if value >> bit & 1 == 1 {
                *self.out.last_mut().expect("a byte was pushed") |= 0x80 >> (self.used % 8);
            }
            self.used += 1;
        }
    }
}

/// The smallest scale factor that is not below `peak`.
fn scale_for(peak: f64, scale: &[f64; 63]) -> usize {
    scale.iter().rposition(|s| *s >= peak).unwrap_or(0)
}

/// Bits per sample for each band. One bit at a time goes to the band whose noise is loudest.
fn allocate(peaks: &[f64; BANDS]) -> [usize; BANDS] {
    let mut bits = [0usize; BANDS];
    let mut left = BUDGET;
    loop {
        let mut pick = None;
        let mut loudest = 1e-5;
        for (band, peak) in peaks.iter().enumerate() {
            // A band starts at 2 bits, and pays for its scale factor then. 15 is the most.
            let cost = if bits[band] == 0 { 2 * 12 + 6 } else { 12 };
            let noise = peak / 2f64.powi(bits[band] as i32);
            if bits[band] < 15 && cost <= left && noise > loudest {
                loudest = noise;
                pick = Some((band, cost));
            }
        }
        let Some((band, cost)) = pick else { return bits };
        bits[band] += if bits[band] == 0 { 2 } else { 1 };
        left -= cost;
    }
}

fn frame(samples: &[[f64; BANDS]; 12], out: &mut Vec<u8>) {
    let scale = &tables().scale;
    let peaks: [f64; BANDS] = std::array::from_fn(|k| samples.iter().fold(0.0, |m, bands| f64::max(m, bands[k].abs())));
    let bits = allocate(&peaks);
    let factors: [usize; BANDS] = std::array::from_fn(|k| scale_for(peaks[k], scale));
    let mut w = Bits { out: Vec::with_capacity(FRAME_BYTES), used: 0 };
    for byte in HEADER {
        w.put(byte.into(), 8);
    }
    for n in bits {
        w.put(n.saturating_sub(1) as u32, 4);
    }
    for band in 0..BANDS {
        if bits[band] > 0 {
            w.put(factors[band] as u32, 6);
        }
    }
    for bands in samples {
        for band in 0..BANDS {
            if bits[band] > 0 {
                // Heights are odd in number, so silence is exact. The code of all ones is not used.
                let steps = (1u32 << bits[band]) - 1;
                let x = bands[band] / scale[factors[band]];
                let code = ((x + 1.0) * f64::from(steps) / 2.0).floor().clamp(0.0, f64::from(steps - 1));
                w.put(code as u32, bits[band]);
            }
        }
    }
    w.out.resize(FRAME_BYTES, 0);
    out.extend_from_slice(&w.out);
}

/// `pcm` (mono, 24 kHz, -1 to 1) as MPEG audio.
pub fn encode(pcm: &[f32]) -> Vec<u8> {
    let t = tables();
    // The filters hold back 481 samples, so one frame and a half more of silence brings the end out.
    let frames = (pcm.len() + 512).div_ceil(FRAME);
    let mut out = Vec::with_capacity(frames * FRAME_BYTES);
    let mut recent = [0.0f64; 512];
    let mut input = pcm.iter().map(|s| if s.is_finite() { f64::from(s.clamp(-1.0, 1.0)) } else { 0.0 });
    for _ in 0..frames {
        let mut samples = [[0.0; BANDS]; 12];
        for bands in &mut samples {
            recent.copy_within(0..BANDS * 15, BANDS);
            for slot in recent[..BANDS].iter_mut().rev() {
                *slot = input.next().unwrap_or(0.0);
            }
            let folded: [f64; 64] = std::array::from_fn(|i| (0..8).map(|j| recent[i + 64 * j] * t.window[i + 64 * j]).sum());
            for (band, row) in t.matrix.iter().enumerate() {
                bands[band] = row.iter().zip(&folded).map(|(c, y)| c * y).sum();
            }
        }
        frame(&samples, &mut out);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The standard's decoder (figure A.2 of ISO/IEC 11172-3), written from its text, so the check
    /// needs no ffmpeg.
    fn decode(bytes: &[u8]) -> Vec<f32> {
        let t = tables();
        let mut v = [0.0f64; 1024];
        let mut out = vec![];
        for frame in bytes.chunks(FRAME_BYTES) {
            assert_eq!(frame[..4], HEADER);
            let mut at = 32;
            let mut take = |count: usize| {
                let mut value = 0u32;
                for _ in 0..count {
                    value = value << 1 | u32::from(frame[at / 8] >> (7 - at % 8) & 1);
                    at += 1;
                }
                value
            };
            let bits: [usize; BANDS] = std::array::from_fn(|_| match take(4) {
                0 => 0,
                15 => panic!("a forbidden allocation"),
                n => n as usize + 1,
            });
            let factors: [f64; BANDS] = std::array::from_fn(|k| if bits[k] > 0 { t.scale[take(6) as usize] } else { 0.0 });
            for _ in 0..12 {
                let s: [f64; BANDS] = std::array::from_fn(|k| {
                    if bits[k] == 0 {
                        return 0.0;
                    }
                    let steps = f64::from((1u32 << bits[k]) - 1);
                    let code = take(bits[k]);
                    assert!(f64::from(code) < steps, "the code of all ones looks like a frame's start");
                    (2.0 * f64::from(code) + 1.0 - steps) / steps * factors[k]
                });
                v.copy_within(0..960, 64);
                for (i, slot) in v[..64].iter_mut().enumerate() {
                    *slot = (0..BANDS).map(|k| ((16 + i) as f64 * (2 * k + 1) as f64 * PI / 64.0).cos() * s[k]).sum();
                }
                for j in 0..32 {
                    let mut sum = 0.0;
                    for i in 0..8 {
                        sum += v[i * 128 + j] * t.window[i * 64 + j] * 32.0;
                        sum += v[i * 128 + 96 + j] * t.window[i * 64 + 32 + j] * 32.0;
                    }
                    out.push(sum as f32);
                }
            }
        }
        out
    }

    pub(crate) fn speechlike(samples: usize) -> Vec<f32> {
        (0..samples)
            .map(|i| {
                let t = i as f32 / SAMPLE_RATE as f32;
                let voice: f32 = (1..12).map(|h| (t * 140.0 * h as f32 * std::f32::consts::TAU).sin() / h as f32).sum();
                0.25 * voice * (0.5 + 0.5 * (t * 4.0 * std::f32::consts::TAU).sin())
            })
            .collect()
    }

    fn quality_db(original: &[f32], decoded: &[f32]) -> f64 {
        // Encoder and decoder together hold the sound back by 481 samples.
        let (mut signal, mut noise) = (0.0, 0.0);
        for (i, x) in original.iter().enumerate() {
            signal += f64::from(*x).powi(2);
            noise += f64::from(x - decoded[i + 481]).powi(2);
        }
        10.0 * (signal / noise.max(1e-12)).log10()
    }

    #[test]
    fn speech_comes_back_out_as_it_went_in() {
        let pcm = speechlike(SAMPLE_RATE);
        let bytes = encode(&pcm);
        assert_eq!(bytes.len() % FRAME_BYTES, 0);
        let db = quality_db(&pcm, &decode(&bytes));
        assert!(db > 40.0, "{db:.1} dB");
    }

    #[test]
    fn silence_loud_noise_and_bad_samples_are_all_safe() {
        assert!(decode(&encode(&[0.0; 5000])).iter().all(|s| s.abs() < 1e-6));
        let mut seed = 1u32;
        let loud: Vec<f32> = (0..9000)
            .map(|_| {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                if seed >> 31 == 1 { 1.0 } else { -1.0 }
            })
            .collect();
        assert!(quality_db(&loud, &decode(&encode(&loud))) > 15.0);
        decode(&encode(&[f32::NAN, f32::INFINITY, 9.0]));
        assert!(!encode(&[]).is_empty());
    }

    /// The meeting server runs `ffmpeg -f mp3` on what it is sent. Skipped where there is no ffmpeg.
    #[test]
    fn ffmpeg_reads_it_as_mp3() {
        let dir = tempfile::tempdir().unwrap();
        let pcm = speechlike(SAMPLE_RATE * 2);
        let path = dir.path().join("speech.mp3");
        std::fs::write(&path, encode(&pcm)).unwrap();
        let Ok(out) = std::process::Command::new("ffmpeg").args(["-v", "error", "-f", "mp3", "-i"]).arg(&path).args(["-f", "f32le", "-ac", "1", "-ar", "24000", "-"]).output() else { return };
        assert!(out.status.success() && out.stderr.is_empty(), "{}", String::from_utf8_lossy(&out.stderr));
        let decoded: Vec<f32> = out.stdout.as_chunks().0.iter().map(|b| f32::from_le_bytes(*b)).collect();
        let db = quality_db(&pcm, &decoded);
        assert!(db > 40.0, "{db:.1} dB, {} samples", decoded.len());
    }
}
