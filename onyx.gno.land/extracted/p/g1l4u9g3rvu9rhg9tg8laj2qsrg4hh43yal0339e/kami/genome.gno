// Package kami provides deterministic origami SVG geometry, generative synth
// genomes, and parent-child folding mechanics for Gno.land realms.
package kami

import (
	"errors"
	"strconv"
	"strings"
)

const (
	MinBPM = 64
	MaxBPM = 152

	MinCreaseDepth = 2
	MaxCreaseDepth = 5

	MinTwist = -45
	MaxTwist = 45

	PaletteCount = 6
	ScaleCount   = 6
	WaveCount    = 4
)

// Patch encodes both the visual origami geometry and the polyphonic WebAudio
// synth parameters of a Kami artifact in deterministic integer fields.
type Patch struct {
	Symmetry    uint8  // 4, 6, or 8 radial folds
	Palette     uint8  // 0..5 color theme
	Scale       uint8  // 0..5 musical scale
	Wave        uint8  // 0..3 synth timbre
	BPM         uint16 // 64..152 beats per minute
	CreaseDepth uint8  // 2..5 layered origami rings
	FoldTwist   int16  // -45..45 degree offset per layer
	LeadMask    uint16 // 16-bit step sequencer mask (lead voice)
	BassMask    uint16 // 16-bit step sequencer mask (bass pulse)
	Seed        uint64 // deterministic PRNG seed for facets and melody
}

// Validate checks that every Patch field is within canonical bounds.
func (p Patch) Validate() error {
	if p.Symmetry != 4 && p.Symmetry != 6 && p.Symmetry != 8 {
		return errors.New("kami: symmetry must be 4, 6, or 8")
	}
	if p.Palette >= PaletteCount {
		return errors.New("kami: palette out of range")
	}
	if p.Scale >= ScaleCount {
		return errors.New("kami: scale out of range")
	}
	if p.Wave >= WaveCount {
		return errors.New("kami: wave out of range")
	}
	if p.BPM < MinBPM || p.BPM > MaxBPM {
		return errors.New("kami: bpm out of range")
	}
	if p.CreaseDepth < MinCreaseDepth || p.CreaseDepth > MaxCreaseDepth {
		return errors.New("kami: crease depth out of range")
	}
	if p.FoldTwist < MinTwist || p.FoldTwist > MaxTwist {
		return errors.New("kami: fold twist out of range")
	}
	if p.LeadMask == 0 && p.BassMask == 0 {
		return errors.New("kami: at least one sequencer step must be active")
	}
	return nil
}

// FromSeed deterministically derives a musical and visual Patch from a 64-bit seed.
func FromSeed(seed uint64) Patch {
	s := splitMix64(seed)
	syms := [3]uint8{4, 6, 8}
	sym := syms[s%3]
	s = splitMix64(s)
	pal := uint8(s % PaletteCount)
	s = splitMix64(s)
	scale := uint8(s % ScaleCount)
	s = splitMix64(s)
	wave := uint8(s % WaveCount)
	s = splitMix64(s)
	bpm := uint16(MinBPM + (s % uint64(MaxBPM-MinBPM+1)))
	s = splitMix64(s)
	depth := uint8(MinCreaseDepth + (s % uint64(MaxCreaseDepth-MinCreaseDepth+1)))
	s = splitMix64(s)
	twist := int16(int64(s%91) - 45)
	s = splitMix64(s)
	lead := uint16(s&0xFFFF) | 0x0101 // guarantee downbeats for rhythmic coherence
	s = splitMix64(s)
	bass := uint16(s&0xFFFF) | 0x0001

	return Patch{
		Symmetry:    sym,
		Palette:     pal,
		Scale:       scale,
		Wave:        wave,
		BPM:         bpm,
		CreaseDepth: depth,
		FoldTwist:   twist,
		LeadMask:    lead,
		BassMask:    bass,
		Seed:        seed,
	}
}

// Encode serializes a Patch into a compact colon-delimited string for queries and URLs.
func (p Patch) Encode() string {
	parts := []string{
		strconv.Itoa(int(p.Symmetry)),
		strconv.Itoa(int(p.Palette)),
		strconv.Itoa(int(p.Scale)),
		strconv.Itoa(int(p.Wave)),
		strconv.Itoa(int(p.BPM)),
		strconv.Itoa(int(p.CreaseDepth)),
		strconv.Itoa(int(p.FoldTwist)),
		strconv.FormatUint(uint64(p.LeadMask), 16),
		strconv.FormatUint(uint64(p.BassMask), 16),
		strconv.FormatUint(p.Seed, 16),
	}
	return strings.Join(parts, ":")
}

// Decode parses a serialized Patch string produced by Encode.
func Decode(raw string) (Patch, error) {
	parts := strings.Split(raw, ":")
	if len(parts) != 10 {
		return Patch{}, errors.New("kami: expected 10 encoded patch fields")
	}
	sym, err := strconv.Atoi(parts[0])
	if err != nil {
		return Patch{}, err
	}
	pal, err := strconv.Atoi(parts[1])
	if err != nil {
		return Patch{}, err
	}
	scale, err := strconv.Atoi(parts[2])
	if err != nil {
		return Patch{}, err
	}
	wave, err := strconv.Atoi(parts[3])
	if err != nil {
		return Patch{}, err
	}
	bpm, err := strconv.Atoi(parts[4])
	if err != nil {
		return Patch{}, err
	}
	depth, err := strconv.Atoi(parts[5])
	if err != nil {
		return Patch{}, err
	}
	twist, err := strconv.Atoi(parts[6])
	if err != nil {
		return Patch{}, err
	}
	lead, err := strconv.ParseUint(parts[7], 16, 16)
	if err != nil {
		return Patch{}, err
	}
	bass, err := strconv.ParseUint(parts[8], 16, 16)
	if err != nil {
		return Patch{}, err
	}
	seed, err := strconv.ParseUint(parts[9], 16, 64)
	if err != nil {
		return Patch{}, err
	}
	// Reject oversized decimal fields before narrowing them into integer types.
	if sym < 0 || sym > 255 || pal < 0 || pal > 255 || scale < 0 || scale > 255 || wave < 0 || wave > 255 || bpm < 0 || bpm > 65535 || depth < 0 || depth > 255 || twist < -32768 || twist > 32767 {
		return Patch{}, errors.New("kami: encoded patch field out of range")
	}

	p := Patch{
		Symmetry:    uint8(sym),
		Palette:     uint8(pal),
		Scale:       uint8(scale),
		Wave:        uint8(wave),
		BPM:         uint16(bpm),
		CreaseDepth: uint8(depth),
		FoldTwist:   int16(twist),
		LeadMask:    uint16(lead),
		BassMask:    uint16(bass),
		Seed:        seed,
	}
	if err := p.Validate(); err != nil {
		return Patch{}, err
	}
	return p, nil
}

// PaletteName returns the display name for a palette index.
func PaletteName(id uint8) string {
	names := [PaletteCount]string{"Washi", "Sumi", "Vermilion", "Indigo", "Kintsugi", "Matcha"}
	if int(id) >= len(names) {
		return "Unknown"
	}
	return names[id]
}

// ScaleName returns the display name for a musical scale index.
func ScaleName(id uint8) string {
	names := [ScaleCount]string{"Hirajoshi", "Insen", "Yo", "Iwato", "Pentatonic", "Dorian"}
	if int(id) >= len(names) {
		return "Unknown"
	}
	return names[id]
}

// WaveName returns the display name for a synth timbre index.
func WaveName(id uint8) string {
	names := [WaveCount]string{"Koto Pluck", "Warm Sine", "Paper Tri", "Shrine Bell"}
	if int(id) >= len(names) {
		return "Unknown"
	}
	return names[id]
}

func splitMix64(x uint64) uint64 {
	x += 0x9e3779b97f4a7c15
	x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9
	x = (x ^ (x >> 27)) * 0x94d049bb133111eb
	return x ^ (x >> 31)
}
