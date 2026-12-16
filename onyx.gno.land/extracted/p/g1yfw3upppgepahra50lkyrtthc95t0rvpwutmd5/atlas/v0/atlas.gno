// Package atlas is the deterministic island-generation engine for Realm
// Atlas: every realm path hashes to a fixed place in a 2D world, with its
// own coastline, biome and colours. Pure functions, no state, no coins —
// any realm can import it to render its own island or a map of others.
package atlas

import (
	"strconv"
	"strings"
)

// World is a 10000x6000 plane split into a 10x6 grid of regions.
const (
	WorldW   = 10000
	WorldH   = 6000
	RegionW  = 1000
	RegionH  = 1000
	RegionsX = WorldW / RegionW
	RegionsY = WorldH / RegionH
)

// Hash is FNV-1a 64-bit over the path, folded to a positive int64.
func Hash(path string) int64 {
	var h uint64 = 1469598103934665603
	for i := 0; i < len(path); i++ {
		h ^= uint64(path[i])
		h *= 1099511628211
	}
	return int64(h & 0x7fffffffffffffff)
}

// stream derives the n-th pseudo-random value from a seed (splitmix64).
func stream(seed int64, n int64) int64 {
	z := uint64(seed) + uint64(n)*0x9e3779b97f4a7c15
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	z = z ^ (z >> 31)
	return int64(z & 0x7fffffffffffffff)
}

// Pos returns the island centre in world coordinates.
func Pos(path string) (int64, int64) {
	h := Hash(path)
	return stream(h, 1) % WorldW, stream(h, 2) % WorldH
}

// Region returns the region cell (0..9, 0..5) containing the island.
func Region(path string) (int64, int64) {
	x, y := Pos(path)
	return x / RegionW, y / RegionH
}

// Biome names, chosen by hash.
var biomes = []string{
	"Emerald Isle", "Sandbar", "Pinewood", "Ember Rock",
	"Frostcap", "Lagoon", "Mesa", "Mirewood",
}

// Biome returns the island's biome name.
func Biome(path string) string {
	return biomes[stream(Hash(path), 3)%int64(len(biomes))]
}

// palette: sand, land, deep land, accent per biome.
var palettes = [][4]string{
	{"#e8d8a0", "#3fae6a", "#23784a", "#14532d"},
	{"#f2e3b3", "#d9b96a", "#b8933f", "#7c5c1e"},
	{"#d8c9a3", "#2e7d5b", "#1b4d38", "#0d2f22"},
	{"#c9a189", "#8a5a44", "#5e3826", "#e25822"},
	{"#eef4f8", "#bcd6e8", "#7fa8c9", "#ffffff"},
	{"#f7e8b0", "#4fc3a1", "#2a8f74", "#0f5f4c"},
	{"#e6c79c", "#c98d54", "#9c6535", "#6e421c"},
	{"#cfc39a", "#5f7d4f", "#3d5531", "#24361c"},
}

// Palette returns the island's four colours.
func Palette(path string) [4]string {
	return palettes[stream(Hash(path), 3)%int64(len(palettes))]
}

// Radius grows with activity: a quiet realm is a speck, a living one a
// landmark. activity is heartbeats + flags + tips combined by the caller.
func Radius(activity int64) int64 {
	r := int64(14)
	a := activity
	for a > 0 && r < 90 {
		r += 4
		a /= 2
	}
	if activity > 0 {
		r += activity % 5
	}
	return r
}

// Coastline returns SVG polygon points for the island, centred at (cx, cy)
// in a viewBox where the region is 1000x1000. Ten vertices, each pushed in
// or out by the hash, so no two islands share a shape.
func Coastline(path string, cx, cy, activity int64) string {
	h := Hash(path)
	r := Radius(activity)
	// unit circle x100, 10 steps
	ux := []int64{100, 81, 31, -31, -81, -100, -81, -31, 31, 81}
	uy := []int64{0, 59, 95, 95, 59, 0, -59, -95, -95, -59}
	var b strings.Builder
	for i := int64(0); i < 10; i++ {
		wobble := 62 + stream(h, 10+i)%55 // 62..116 percent of radius
		px := cx + ux[i]*r*wobble/10000
		py := cy + uy[i]*r*wobble/10000*3/4 // slight squash, top-down tilt
		if i > 0 {
			b.WriteString(" ")
		}
		b.WriteString(strconv.FormatInt(px, 10))
		b.WriteString(",")
		b.WriteString(strconv.FormatInt(py, 10))
	}
	return b.String()
}

// Peaks returns 1-4 mountain/forest markers inside the island as
// "x,y,r;x,y,r" for the renderer to draw as triangles or circles.
func Peaks(path string, cx, cy, activity int64) string {
	h := Hash(path)
	r := Radius(activity)
	n := 1 + stream(h, 30)%4
	var b strings.Builder
	for i := int64(0); i < n; i++ {
		dx := (stream(h, 31+i*2)%100 - 50) * r / 110
		dy := (stream(h, 32+i*2)%100 - 50) * r / 140
		pr := 4 + stream(h, 40+i)%8 + activity%6
		if i > 0 {
			b.WriteString(";")
		}
		b.WriteString(strconv.FormatInt(cx+dx, 10) + "," + strconv.FormatInt(cy+dy, 10) + "," + strconv.FormatInt(pr, 10))
	}
	return b.String()
}

// Name derives a display name from a realm path: the last segment,
// title-cased, dashes and underscores as spaces.
func Name(path string) string {
	p := strings.TrimSuffix(path, "/")
	if i := strings.LastIndex(p, "/"); i >= 0 {
		p = p[i+1:]
	}
	p = strings.ReplaceAll(p, "-", " ")
	p = strings.ReplaceAll(p, "_", " ")
	if p == "" {
		return "Uncharted"
	}
	return strings.ToUpper(p[:1]) + p[1:]
}

// Owner returns the g1 namespace of a path, or "" for named namespaces.
func Owner(path string) string {
	parts := strings.Split(path, "/")
	// gno.land/r/<ns>/... or gno.land/p/<ns>/...
	if len(parts) >= 4 && len(parts[2]) == 40 && strings.HasPrefix(parts[2], "g1") {
		return parts[2]
	}
	return ""
}
