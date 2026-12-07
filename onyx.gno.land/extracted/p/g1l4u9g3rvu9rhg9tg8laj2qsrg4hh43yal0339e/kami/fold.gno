package kami

// Fold deterministically combines two parent Patches into a child Patch.
// Geometry, scale, tempo, and sequencer masks blend traits from both parents
// with a bounded mutation derived from salt.
func Fold(a, b Patch, salt uint64) Patch {
	mix := splitMix64(a.Seed ^ (b.Seed << 1) ^ salt)

	sym := a.Symmetry
	if mix&1 == 1 {
		sym = b.Symmetry
	} else if (mix>>2)&7 == 0 {
		// Rare symmetry fold shift (4 <-> 6 <-> 8).
		syms := [3]uint8{4, 6, 8}
		sym = syms[(mix>>5)%3]
	}

	palette := a.Palette
	if (mix>>8)&1 == 1 {
		palette = b.Palette
	}
	if (mix>>9)&15 == 0 {
		palette = uint8((mix >> 13) % PaletteCount)
	}

	scale := a.Scale
	if (mix>>16)&1 == 1 {
		scale = b.Scale
	}

	wave := a.Wave
	if (mix>>17)&1 == 1 {
		wave = b.Wave
	}

	// Blend BPM toward parent average with subtle +/- 4 BPM drift.
	avgBPM := int(a.BPM+b.BPM) / 2
	drift := int((mix>>18)%9) - 4
	bpm := clampInt(avgBPM+drift, MinBPM, MaxBPM)

	// Increase depth gently when folding, bounded by MaxCreaseDepth.
	depth := (a.CreaseDepth + b.CreaseDepth + 1) / 2
	if (mix>>22)&3 == 0 && depth < MaxCreaseDepth {
		depth++
	}
	if depth < MinCreaseDepth {
		depth = MinCreaseDepth
	}
	if depth > MaxCreaseDepth {
		depth = MaxCreaseDepth
	}

	// Blend twist angle with small deterministic offset.
	avgTwist := (int(a.FoldTwist) + int(b.FoldTwist)) / 2
	twistDrift := int((mix>>24)%15) - 7
	twist := clampInt(avgTwist+twistDrift, MinTwist, MaxTwist)

	// Step-by-step genetic crossover for 16-step rhythm masks.
	var leadMask uint16
	var bassMask uint16
	stepChoice := splitMix64(mix ^ 0x517cc1b727220a95)
	for i := uint(0); i < 16; i++ {
		bit := uint16(1) << i
		if (stepChoice>>i)&1 == 0 {
			leadMask |= a.LeadMask & bit
		} else {
			leadMask |= b.LeadMask & bit
		}
		if (stepChoice>>(i+16))&1 == 0 {
			bassMask |= a.BassMask & bit
		} else {
			bassMask |= b.BassMask & bit
		}
	}
	// Light single-bit mutation on lead voice to keep folded patterns fresh.
	mutBit := uint16(1) << ((mix >> 32) % 16)
	leadMask ^= mutBit
	if leadMask == 0 && bassMask == 0 {
		leadMask = 0x1111
	}

	childSeed := splitMix64(a.Seed ^ b.Seed ^ mix)

	return Patch{
		Symmetry:    sym,
		Palette:     palette,
		Scale:       scale,
		Wave:        wave,
		BPM:         uint16(bpm),
		CreaseDepth: depth,
		FoldTwist:   int16(twist),
		LeadMask:    leadMask,
		BassMask:    bassMask,
		Seed:        childSeed,
	}
}

func clampInt(v, lo, hi int) int {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}
