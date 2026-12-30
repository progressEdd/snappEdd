package app

// Frame analysis (01-05 Task 1): two pure, headless-testable passes over the
// preview frames from the 01-02 cache —
//   1. perceptual-hash dedupe (dHash + Hamming distance): a 1 s clip is 30
//      near-identical frames; the filmstrip shows the first frame of each run
//      of near-identical frames (SNAP-14).
//   2. horizon-tilt estimation (structure tensor over Sobel edge pixels):
//      the user's workflow is picking frames that "level out" — badge the
//      most-level uniques (SNAP-15).
//
// No I/O, no allocation surprises: both passes are pure functions over
// []Frame, driven headless by the framesmoke CLI (01-05 Task 4).

import "core:math"

// ---------------------------------------------------------------------------
// Perceptual-hash dedupe
// ---------------------------------------------------------------------------

// DEDUPE_MAX_HAMMING — ≤ 6/64 differing dHash bits ⇒ "same frame". Tunable
// constant: if dedupe leaves every corpus clip at 30/30 uniques, raise it
// (framesmoke prints the evidence).
DEDUPE_MAX_HAMMING :: 6

// dHash: 8x8 grayscale gradient hash. Box-downscale the frame to a 9x8
// grayscale grid, then set bit (row*8 + col) when gray[row][col] >
// gray[row][col+1] — 8 gradients per row × 8 rows = 64 bits. Perceptual:
// invariant to monotone brightness/contrast shifts, sensitive to layout.
dhash :: proc(f: Frame) -> u64 {
	GW := 9  // 9 columns feed 8 horizontal gradient comparisons
	GH := 8
	gray := make([]u8, GW*GH)
	defer delete(gray)
	gray_downsample(f, GW, GH, gray)

	h: u64 = 0
	for row := 0; row < GH; row += 1 {
		for col := 0; col < 8; col += 1 {
			if gray[row*GW+col] > gray[row*GW+col+1] {
				h |= u64(1) << u64(row*8 + col)
			}
		}
	}
	return h
}

// Hamming distance of two dHashes — the count of differing bits.
hash_dist :: proc(a, b: u64) -> int {
	x := a
	x ~= b // this Odin dialect spells integer bitwise xor `~=` (compound)
	n := 0
	for x != 0 {
		n += 1
		x &= x - 1 // clear the lowest set bit
	}
	return n
}

// ---------------------------------------------------------------------------
// Novelty dedupe (VFX-01) — dHash's 8×8 gradient grid cannot separate
// consecutive frames of a 1 s handheld clip (P1040791: max Hamming 5 from
// frame 0, one run at threshold 6 — research set A). The novelty floor works
// on actual pixels: mean absolute luma delta over a 96×64 grid.
// ---------------------------------------------------------------------------

NOVELTY_GW :: 96
NOVELTY_GH :: 64

// Mean abs luma delta (0–255) between a run head's grid and a candidate's
// grid that counts as "new motion". Tunable in [0.5, 5.0] — raise to merge
// more, lower to split more. 2.0 keeps P1040791's real handheld motion
// (mean |ΔR| ≈ 13/255 at full res, research set A finding 3) while still
// collapsing byte-identical frames to a single unique.
NOVELTY_MIN_MEAN_DELTA :: 2.0

// luma_grid — box-downsample f to NOVELTY_GW×NOVELTY_GH luminance
// (Rec. 601 weights, same downsample shape as gray_downsample at :86).
luma_grid :: proc(f: Frame, dst: []f32) {
	// dst has NOVELTY_GW*NOVELTY_GH entries; one pass, box averages.
	assert(len(dst) == NOVELTY_GW * NOVELTY_GH)
	if f.width <= 0 || f.height <= 0 { return }
	sw, sh := int(f.width), int(f.height)
	for y := 0; y < NOVELTY_GH; y += 1 {
		y0 := y * sh / NOVELTY_GH
		y1 := (y + 1) * sh / NOVELTY_GH
		if y1 <= y0 { y1 = y0 + 1 }
		for x := 0; x < NOVELTY_GW; x += 1 {
			x0 := x * sw / NOVELTY_GW
			x1 := (x + 1) * sw / NOVELTY_GW
			if x1 <= x0 { x1 = x0 + 1 }
			acc: f64
			count: f64
			for sy := y0; sy < y1 && sy < sh; sy += 1 {
				row_base := sy * sw * 3
				for sx := x0; sx < x1 && sx < sw; sx += 1 {
					base := row_base + sx*3
					acc += f64(f.rgb[base])*0.299 + f64(f.rgb[base+1])*0.587 + f64(f.rgb[base+2])*0.114
					count += 1
				}
			}
			if count == 0 { count = 1 }
			dst[y*NOVELTY_GW+x] = f32(acc / count)
		}
	}
}

// mean_abs_delta — mean |a[i] − b[i]| over two equal-length luma grids.
mean_abs_delta :: proc(a, b: []f32) -> f32 {
	sum := f64(0)
	for i in 0..<len(a) { sum += f64(math.abs(a[i] - b[i])) }
	return f32(sum / f64(len(a)))
}

// unique_frame_indices returns the indices of the first frame of each run of
// novelty: a frame starts a new run when its precomputed luma grid differs
// from the run head's grid by ≥ NOVELTY_MIN_MEAN_DELTA. Grids are computed
// once per frame (precompute), never inside the run walk.
unique_frame_indices :: proc(frames: []Frame) -> []int {
	grids := make([][]f32, len(frames))
	for i := 0; i < len(frames); i += 1 {
		grids[i] = make([]f32, NOVELTY_GW * NOVELTY_GH)
		luma_grid(frames[i], grids[i])
	}
	defer { for g in grids { delete(g) }; delete(grids) }
	uniq := make([dynamic]int, 0, len(frames))
	if len(frames) == 0 { return uniq[:] }
	append(&uniq, 0)
	head := 0
	for i := 1; i < len(frames); i += 1 {
		if mean_abs_delta(grids[head], grids[i]) >= NOVELTY_MIN_MEAN_DELTA {
			append(&uniq, i)
			head = i
		}
	}
	return uniq[:]
}

// Box-average downsample RGB24 → `dst_w`×`dst_h` grayscale (BT.601 luma:
// 0.299R + 0.587G + 0.114B, integer-scaled). Every destination pixel boxes
// its exact source footprint, so the result is stable across preview widths.
gray_downsample :: proc(f: Frame, dst_w, dst_h: int, gray: []u8) {
	assert(len(gray) == dst_w*dst_h)
	if f.width <= 0 || f.height <= 0 { return }
	sw, sh := int(f.width), int(f.height)
	for y := 0; y < dst_h; y += 1 {
		y0 := y * sh / dst_h
		y1 := (y + 1) * sh / dst_h
		if y1 <= y0 { y1 = y0 + 1 }
		for x := 0; x < dst_w; x += 1 {
			x0 := x * sw / dst_w
			x1 := (x + 1) * sw / dst_w
			if x1 <= x0 { x1 = x0 + 1 }
			acc: i64
			count: i64
			for sy := y0; sy < y1 && sy < sh; sy += 1 {
				row_base := sy * sw * 3
				for sx := x0; sx < x1 && sx < sw; sx += 1 {
					base := row_base + sx*3
					acc += i64(f.rgb[base])*299 + i64(f.rgb[base+1])*587 + i64(f.rgb[base+2])*114
					count += 1
				}
			}
			if count == 0 { count = 1 }
			gray[y*dst_w+x] = u8(acc / (count * 1000))
		}
	}
}

// ---------------------------------------------------------------------------
// Horizon tilt — structure tensor over Sobel edge pixels
// ---------------------------------------------------------------------------

// LEVEL_BADGE_TILT_DEG — |tilt| ≤ this ⇒ the frame counts as level.
LEVEL_BADGE_TILT_DEG :: 5.0
// LEVEL_BADGE_MAX — at most this many frames per clip get badged.
LEVEL_BADGE_MAX :: 3

// NO_HORIZON_TILT — sentinel returned by horizon_tilt when the frame has no
// dominant horizon (|tilt| > 15°) or too few edge pixels to tell.
NO_HORIZON_TILT :: 99.0

// HORIZON_MAX_TILT_DEG — beyond this the frame is judged "no horizon" (plan:
// |tilt| > 15 ⇒ return 99).
HORIZON_MAX_TILT_DEG :: 15.0

// horizon_tilt returns the horizon tilt in degrees, structure-tensor over
// Sobel edge pixels:
//   gray-downscale → Sobel gx/gy → edge mask (mag > 30)
//   Sxx=Σgx², Syy=Σgy², Sxy=Σgx·gy over edge pixels
//   dominant gradient angle φ = 0.5·atan2(2·Sxy, Sxx−Syy)
//   tilt = wrap(φ − 90°) into (−90°, 90°]; |tilt| > 15 ⇒ no horizon → 99.
//
// A level horizontal edge gives gx≈0, gy dominant → φ = 90° → tilt ≈ 0°; a
// vertical edge gives φ = 0° → tilt ±90° → the 99 sentinel.
horizon_tilt :: proc(f: Frame) -> f32 {
	GW := 128
	GH := max(2, 128*int(f.height)/max(1, int(f.width)))
	gray := make([]u8, GW*GH)
	defer delete(gray)
	gray_downsample(f, GW, GH, gray)

	// Sobel accumulators over edge pixels (mag > 30). Kernel scale is a
	// constant factor on all three sums — it cancels in atan2's ratio.
	sxx: f64 = 0
	syy: f64 = 0
	sxy: f64 = 0
	for y := 1; y < GH-1; y += 1 {
		for x := 1; x < GW-1; x += 1 {
			// Standard 3x3 Sobel kernels. NOTE: the differences are taken in
			// `int` — u8 arithmetic wraps at 255 in this dialect, which would
			// turn every negative gradient into a large positive (scratch
			// tiltunit caught exactly that).
			gxi := int(gray[(y-1)*GW+x+1]) + 2*int(gray[y*GW+x+1]) + int(gray[(y+1)*GW+x+1]) -
			       int(gray[(y-1)*GW+x-1]) - 2*int(gray[y*GW+x-1]) - int(gray[(y+1)*GW+x-1])
			gyi := int(gray[(y+1)*GW+x-1]) + 2*int(gray[(y+1)*GW+x]) + int(gray[(y+1)*GW+x+1]) -
			       int(gray[(y-1)*GW+x-1]) - 2*int(gray[(y-1)*GW+x]) - int(gray[(y-1)*GW+x+1])
			gxf := f64(gxi)
			gyf := f64(gyi)
			// Edge mask: mag > 30 ⇔ gx² + gy² > 900 (no sqrt needed).
			if gxf*gxf + gyf*gyf > 900 {
				sxx += gxf*gxf
				syy += gyf*gyf
				sxy += gxf*gyf
			}
		}
	}
	// Too few edge pixels → no measurable orientation (the atan2(0,0)=0 path
	// below would report a spurious vertical edge; sentinel it instead).
	if sxx + syy + math.abs(sxy) < 1e-9 { return NO_HORIZON_TILT }

	// Dominant gradient angle φ = 0.5·atan2(2·Sxy, Sxx−Syy), then tilt =
	// wrap(φ − 90°) into (−90°, 90°].
	phi_deg := 0.5 * math.to_degrees(math.atan2(2*sxy, sxx - syy))
	tilt := phi_deg - 90.0
	for tilt > 90.0  { tilt -= 180.0 }
	for tilt <= -90.0 { tilt += 180.0 }

	if math.abs(tilt) > HORIZON_MAX_TILT_DEG { return NO_HORIZON_TILT }
	return f32(tilt)
}

// frame_tilts — horizon tilt in degrees for every KEPT frame (clip frame
// index → tilt; 99 = NO_HORIZON_TILT). Extends the badge to all uniques.
frame_tilts :: proc(frames: []Frame, uniq: []int) -> map[int]f32 {
	tilts := make(map[int]f32)
	for fi in uniq { tilts[fi] = horizon_tilt(frames[fi]) }
	return tilts
}

// level_badges maps badged clip-frame indices → true. Among the unique
// frames, those with |tilt| ≤ LEVEL_BADGE_TILT_DEG are candidates; the
// smallest-|tilt| LEVEL_BADGE_MAX of them win. Frames with no horizon (99)
// never badge.
level_badges :: proc(frames: []Frame, uniq: []int) -> map[int]bool {
	badges := make(map[int]bool)
	if len(uniq) == 0 { return badges }

	Cand :: struct { idx: int, tilt: f32 }
	cands := make([dynamic]Cand, 0, len(uniq))
	for i in uniq {
		t := horizon_tilt(frames[i])
		if t == NO_HORIZON_TILT { continue }
		if math.abs(t) <= LEVEL_BADGE_TILT_DEG {
			append(&cands, Cand{idx = i, tilt = t})
		}
	}
	cs := cands[:]
	// Selection: pick the smallest-|tilt| candidates up to LEVEL_BADGE_MAX
	// (n ≤ 30, one-shot — plain selection sort, no dependency).
	for k := 0; k < LEVEL_BADGE_MAX && k < len(cs); k += 1 {
		best := k
		for j := k + 1; j < len(cs); j += 1 {
			if math.abs(cs[j].tilt) < math.abs(cs[best].tilt) { best = j }
		}
		cs[k], cs[best] = cs[best], cs[k]
		badges[cs[k].idx] = true
	}
	delete(cands)
	return badges
}