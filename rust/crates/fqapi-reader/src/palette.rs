use std::collections::HashSet;

const MAX_PALETTE_SWATCHES: usize = 16;

#[derive(Debug, Clone, Copy)]
struct Hsl {
    hue: f64,
    saturation: f64,
    lightness: f64,
}

impl Hsl {
    /// Converts 0xAARRGGBB to HSL matching Flutter's `HSLColor.fromColor`.
    fn from_argb(argb: u32) -> Self {
        let r = ((argb >> 16) & 0xFF) as f64 / 255.0;
        let g = ((argb >> 8) & 0xFF) as f64 / 255.0;
        let b = (argb & 0xFF) as f64 / 255.0;

        let max = r.max(g).max(b);
        let min = r.min(g).min(b);
        let delta = max - min;
        let lightness = ((max + min) / 2.0).clamp(0.0, 1.0);

        if delta == 0.0 {
            return Self {
                hue: 0.0,
                saturation: 0.0,
                lightness,
            };
        }

        let saturation = if lightness <= 0.5 {
            delta / (max + min)
        } else {
            delta / (2.0 - max - min)
        }
        .clamp(0.0, 1.0);

        let mut hue = if (r - max).abs() == 0.0 {
            ((g - b) / delta) + if g < b { 6.0 } else { 0.0 }
        } else if (g - max).abs() == 0.0 {
            ((b - r) / delta) + 2.0
        } else {
            ((r - g) / delta) + 4.0
        };
        hue *= 60.0;
        if hue < 0.0 {
            hue += 360.0;
        }
        if hue >= 360.0 {
            hue = 0.0;
        }

        Self {
            hue,
            saturation,
            lightness,
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct PaletteSwatch {
    argb: u32,
    population: i32,
    hsl: Hsl,
}

impl PaletteSwatch {
    fn from_argb(argb: u32, population: i32) -> Self {
        Self {
            argb,
            population,
            hsl: Hsl::from_argb(argb),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum PaletteTargetKind {
    LightVibrant,
    Vibrant,
    DarkVibrant,
    LightMuted,
    Muted,
    DarkMuted,
}

#[derive(Debug, Clone, Copy)]
struct PaletteTarget {
    kind: PaletteTargetKind,
    min_saturation: f64,
    max_saturation: f64,
    saturation_target: f64,
    min_lightness: f64,
    max_lightness: f64,
    lightness_target: f64,
}

impl PaletteTarget {
    const GENERATION_ORDER: [PaletteTarget; 6] = [
        PaletteTarget {
            kind: PaletteTargetKind::LightVibrant,
            min_saturation: 0.35,
            max_saturation: 1.0,
            saturation_target: 1.0,
            min_lightness: 0.55,
            max_lightness: 1.0,
            lightness_target: 0.74,
        },
        PaletteTarget {
            kind: PaletteTargetKind::Vibrant,
            min_saturation: 0.35,
            max_saturation: 1.0,
            saturation_target: 1.0,
            min_lightness: 0.3,
            max_lightness: 0.7,
            lightness_target: 0.5,
        },
        PaletteTarget {
            kind: PaletteTargetKind::DarkVibrant,
            min_saturation: 0.35,
            max_saturation: 1.0,
            saturation_target: 1.0,
            min_lightness: 0.0,
            max_lightness: 0.45,
            lightness_target: 0.26,
        },
        PaletteTarget {
            kind: PaletteTargetKind::LightMuted,
            min_saturation: 0.0,
            max_saturation: 0.4,
            saturation_target: 0.3,
            min_lightness: 0.55,
            max_lightness: 1.0,
            lightness_target: 0.74,
        },
        PaletteTarget {
            kind: PaletteTargetKind::Muted,
            min_saturation: 0.0,
            max_saturation: 0.4,
            saturation_target: 0.3,
            min_lightness: 0.3,
            max_lightness: 0.7,
            lightness_target: 0.5,
        },
        PaletteTarget {
            kind: PaletteTargetKind::DarkMuted,
            min_saturation: 0.0,
            max_saturation: 0.4,
            saturation_target: 0.3,
            min_lightness: 0.0,
            max_lightness: 0.45,
            lightness_target: 0.26,
        },
    ];

    fn accepts(&self, swatch: &PaletteSwatch) -> bool {
        swatch.hsl.saturation >= self.min_saturation
            && swatch.hsl.saturation <= self.max_saturation
            && swatch.hsl.lightness >= self.min_lightness
            && swatch.hsl.lightness <= self.max_lightness
    }

    fn score(&self, swatch: &PaletteSwatch, dominant_population: i32) -> f64 {
        let pop_score = if dominant_population <= 0 {
            0.0
        } else {
            0.24 * (swatch.population as f64) / (dominant_population as f64)
        };
        0.24 * (1.0 - (swatch.hsl.saturation - self.saturation_target).abs())
            + 0.52 * (1.0 - (swatch.hsl.lightness - self.lightness_target).abs())
            + pop_score
    }
}

/// Cover hue for the audio capsule matching `coverPaletteHueFromRgba` in Dart:
/// 5-bit/channel quantization, AndroidX Palette default filter, median-cut
/// quantization to 16 swatches, and mutually-exclusive 6-target scoring
/// returning priority `muted -> light_muted -> dark_muted -> vibrant -> dark_vibrant -> dominant`.
pub fn cover_palette_hue_from_rgba(rgba: &[u8], stride: usize) -> Option<f64> {
    let swatches = palette_swatches(rgba, stride);
    if swatches.is_empty() {
        return None;
    }

    let mut dominant = swatches[0];
    for &swatch in &swatches[1..] {
        if swatch.population > dominant.population {
            dominant = swatch;
        }
    }

    let mut used = HashSet::new();
    let mut selected: [Option<PaletteSwatch>; 6] = [None; 6];
    for target in PaletteTarget::GENERATION_ORDER {
        let mut best: Option<PaletteSwatch> = None;
        let mut best_score = 0.0f64;
        for &swatch in &swatches {
            if used.contains(&swatch.argb) || !target.accepts(&swatch) {
                continue;
            }
            let score = target.score(&swatch, dominant.population);
            if best.is_none() || score > best_score {
                best = Some(swatch);
                best_score = score;
            }
        }
        if let Some(chosen) = best {
            used.insert(chosen.argb);
            selected[target.kind as usize] = Some(chosen);
        }
    }

    let chosen = selected[PaletteTargetKind::Muted as usize]
        .or(selected[PaletteTargetKind::LightMuted as usize])
        .or(selected[PaletteTargetKind::DarkMuted as usize])
        .or(selected[PaletteTargetKind::Vibrant as usize])
        .or(selected[PaletteTargetKind::DarkVibrant as usize])
        .unwrap_or(dominant);
    Some(chosen.hsl.hue)
}

fn palette_swatches(rgba: &[u8], stride: usize) -> Vec<PaletteSwatch> {
    let mut counts = vec![0i32; 1 << 15];
    let mut occupied = Vec::new();
    let step = stride.max(1);
    let pixels = rgba.len() / 4;

    for i in (0..pixels).step_by(step) {
        let o = i * 4;
        if rgba[o + 3] < 128 {
            continue;
        }
        let key = (((rgba[o] as usize) >> 3) << 10)
            | (((rgba[o + 1] as usize) >> 3) << 5)
            | ((rgba[o + 2] as usize) >> 3);
        if counts[key] == 0 {
            occupied.push(key);
        }
        counts[key] += 1;
    }

    let mut swatches = Vec::new();
    let mut keys = Vec::new();
    for key in occupied {
        let swatch = PaletteSwatch::from_argb(dequantize(key), counts[key]);
        if !palette_allows(swatch.hsl) {
            continue;
        }
        keys.push(key);
        if swatches.len() < MAX_PALETTE_SWATCHES {
            swatches.push(swatch);
        }
    }
    if keys.len() <= MAX_PALETTE_SWATCHES {
        return swatches;
    }

    median_cut(keys, &counts)
        .into_iter()
        .map(|box_keys| average_swatch(&box_keys, &counts))
        .filter(|swatch| palette_allows(swatch.hsl))
        .collect()
}

#[inline]
fn palette_allows(hsl: Hsl) -> bool {
    if hsl.lightness <= 0.05 || hsl.lightness >= 0.95 {
        return false;
    }
    !(hsl.hue >= 10.0 && hsl.hue <= 37.0 && hsl.saturation <= 0.82)
}

#[inline]
fn dequantize(key: usize) -> u32 {
    let k = key as u32;
    0xFF00_0000 | (((k >> 10) & 31) << 19) | (((k >> 5) & 31) << 11) | ((k & 31) << 3)
}

#[inline]
fn channel(key: usize, shift: u32) -> i32 {
    ((key >> shift) & 31) as i32
}

fn channel_bounds(box_keys: &[usize]) -> (i32, i32, i32, i32, i32, i32) {
    let (mut min_r, mut max_r) = (31, 0);
    let (mut min_g, mut max_g) = (31, 0);
    let (mut min_b, mut max_b) = (31, 0);
    for &key in box_keys {
        let r = channel(key, 10);
        let g = channel(key, 5);
        let b = channel(key, 0);
        min_r = min_r.min(r);
        max_r = max_r.max(r);
        min_g = min_g.min(g);
        max_g = max_g.max(g);
        min_b = min_b.min(b);
        max_b = max_b.max(b);
    }
    (min_r, max_r, min_g, max_g, min_b, max_b)
}

#[inline]
fn box_volume(box_keys: &[usize]) -> i32 {
    let (min_r, max_r, min_g, max_g, min_b, max_b) = channel_bounds(box_keys);
    (max_r - min_r + 1) * (max_g - min_g + 1) * (max_b - min_b + 1)
}

#[inline]
fn widest_channel(box_keys: &[usize]) -> u32 {
    let (min_r, max_r, min_g, max_g, min_b, max_b) = channel_bounds(box_keys);
    let r = max_r - min_r;
    let g = max_g - min_g;
    let b = max_b - min_b;
    if r >= g && r >= b {
        10
    } else if g >= r && g >= b {
        5
    } else {
        0
    }
}

fn median_cut(keys: Vec<usize>, counts: &[i32]) -> Vec<Vec<usize>> {
    let mut boxes = vec![keys];
    while boxes.len() < MAX_PALETTE_SWATCHES {
        let mut pick: Option<usize> = None;
        let mut largest = -1;
        for (i, b) in boxes.iter().enumerate() {
            if b.len() < 2 {
                continue;
            }
            let vol = box_volume(b);
            if vol > largest {
                largest = vol;
                pick = Some(i);
            }
        }
        let Some(pick_idx) = pick else {
            break;
        };

        let box_keys = &mut boxes[pick_idx];
        let shift = widest_channel(box_keys);
        box_keys.sort_by_key(|&k| channel(k, shift));

        let total: i32 = box_keys.iter().map(|&k| counts[k]).sum();
        let half = total / 2;
        let mut running = 0i32;
        let mut cut = box_keys.len() - 2;
        for (i, &k) in box_keys.iter().enumerate() {
            running += counts[k];
            if running >= half {
                cut = i.min(box_keys.len() - 2);
                break;
            }
        }
        let right = box_keys.split_off(cut + 1);
        boxes.push(right);
    }
    boxes
}

fn average_swatch(box_keys: &[usize], counts: &[i32]) -> PaletteSwatch {
    let mut population = 0i64;
    let mut r = 0i64;
    let mut g = 0i64;
    let mut b = 0i64;
    for &key in box_keys {
        let n = counts[key] as i64;
        population += n;
        r += (channel(key, 10) as i64) * 8 * n;
        g += (channel(key, 5) as i64) * 8 * n;
        b += (channel(key, 0) as i64) * 8 * n;
    }
    let avg = |sum: i64| -> u32 { ((sum as f64) / (population as f64)).round() as u32 };
    let argb = 0xFF00_0000 | (avg(r) << 16) | (avg(g) << 8) | avg(b);
    PaletteSwatch::from_argb(argb, population as i32)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn solid_rgba(r: u8, g: u8, b: u8, a: u8, count: usize) -> Vec<u8> {
        let mut buf = Vec::with_capacity(count * 4);
        for _ in 0..count {
            buf.extend_from_slice(&[r, g, b, a]);
        }
        buf
    }

    #[test]
    fn solid_color_returns_expected_hue_and_respects_alpha() {
        // Pure muted/medium blue: (64, 128, 192) -> quantized (8<<3=64, 16<<3=128, 24<<3=192), hue = 210°
        let blue = solid_rgba(64, 128, 192, 255, 16);
        let hue = cover_palette_hue_from_rgba(&blue, 1).unwrap();
        assert!((hue - 210.0).abs() < 1e-6, "got {hue}");

        // Transparent pixels (< 128) are ignored
        let transparent = solid_rgba(64, 128, 192, 127, 16);
        assert_eq!(cover_palette_hue_from_rgba(&transparent, 1), None);

        // Near-white / near-black pixels are filtered out
        let white = solid_rgba(255, 255, 255, 255, 16);
        assert_eq!(cover_palette_hue_from_rgba(&white, 1), None);
        let black = solid_rgba(0, 0, 0, 255, 16);
        assert_eq!(cover_palette_hue_from_rgba(&black, 1), None);
    }

    #[test]
    fn excludes_red_orange_skin_tone_band() {
        // Hue ~20°, saturation <= 0.82 -> rejected by AndroidX Palette filter
        // RGB (200, 128, 88) -> dequantized (200, 128, 88): max=200, min=88, delta=112
        // L = (200+88)/510 = 0.5647, S = 112/(510-288) = 0.5045, H = 60*(40/112) = 21.4°
        let mut rgba = solid_rgba(200, 128, 88, 255, 20);
        assert_eq!(cover_palette_hue_from_rgba(&rgba, 1), None);

        // Add a valid green swatch; only the green swatch survives filtering
        rgba.extend_from_slice(&solid_rgba(64, 192, 64, 255, 4));
        let hue = cover_palette_hue_from_rgba(&rgba, 1).unwrap();
        assert!((hue - 120.0).abs() < 1e-6, "got {hue}");
    }

    #[test]
    fn multi_color_median_cut_prefers_muted_over_vibrant() {
        // Build >16 distinct quantized color bins to trigger median-cut quantization:
        // Many muted blue-ish bins + a dominant vibrant red bin.
        let mut rgba = Vec::new();
        // Dominant vibrant red (hue 0°, high saturation): 40 pixels
        rgba.extend_from_slice(&solid_rgba(216, 40, 40, 255, 40));
        // 20 distinct muted green/cyan-ish bins (saturation <= 0.4, lightness ~0.5)
        for i in 0..20u8 {
            let r = 96 + (i % 4) * 8;
            let g = 144 + (i / 4) * 8;
            let b = 128;
            rgba.extend_from_slice(&solid_rgba(r, g, b, 255, 2));
        }
        let hue = cover_palette_hue_from_rgba(&rgba, 1).unwrap();
        // Muted priority beats vibrant dominant red, so hue should be in the green/cyan range (~120-180)
        assert!(
            hue > 90.0 && hue < 200.0,
            "expected muted green/cyan hue, got {hue}"
        );
    }
}
