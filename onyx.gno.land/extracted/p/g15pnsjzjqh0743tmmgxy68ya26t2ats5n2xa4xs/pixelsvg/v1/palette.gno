package pixelsvg

// Palette is an ordered list of CSS color strings (e.g. "#2b2320"). A pixel
// value is an index into this list.
type Palette []string

// Color counts for the Tavern Wall default palette.
const (
	// WallColors are the 16 colors of the 4-bit wall. All of them are available
	// to every player from the start (indices 0..15; index 0 is Blank).
	WallColors = 16
	// AccentColors are the extra palette colors (indices 16..23) used only for
	// profile and guild cosmetics (name/frame/banner accents) via the "accent
	// colors" perk, never on the 4-bit wall.
	AccentColors = 8
	// TotalColors is the full default palette size.
	TotalColors = WallColors + AccentColors // 24
)

// Blank is the index of the unpainted / background color.
const Blank = 0

// defaultColors is the warm "tavern" palette: parchment, wood, brass, ink and
// a spread of saturated hues. 24 entries.
//
//   0..15  wall colors, all available to everyone (0 = blank parchment)
//   16..23 cosmetic accent colors (profile/guild name, frame, banner)
var defaultColors = Palette{
	// --- 0..15: wall colors (all available to every player) ---
	"#ffffff", // 0  blank (the empty wall is white)
	"#2b2320", // 1  ink
	"#f7f3e8", // 2  chalk white
	"#8a8276", // 3  ash grey
	"#6b4a2b", // 4  oak brown
	"#b23a30", // 5  tavern red
	"#e8b23a", // 6  brass / amber
	"#3a6ea5", // 7  steel blue
	"#a9763f", // 8  tan
	"#d97a2b", // 9  ember orange
	"#f2d55c", // 10 candle yellow
	"#4a8c4a", // 11 moss green
	"#2f8f8f", // 12 teal
	"#2b3a66", // 13 midnight navy
	"#b9b2a0", // 14 stone
	"#7c1f2b", // 15 wine
	// --- 16..23: cosmetic accent colors ---
	"#7a4a9c", // 16 plum
	"#b4418f", // 17 magenta
	"#e58fb0", // 18 rose
	"#9ac84a", // 19 lime
	"#7bb6e8", // 20 sky
	"#d8c48a", // 21 sand
	"#4a2c22", // 22 mahogany
	"#1b1713", // 23 soot
}

// DefaultPalette returns a copy of the 24-color Tavern Wall palette. It is a
// copy so callers can safely tweak their own slice without mutating the shared
// default.
func DefaultPalette() Palette {
	out := make(Palette, len(defaultColors))
	copy(out, defaultColors)
	return out
}

// Len reports the number of colors in the palette.
func (p Palette) Len() int { return len(p) }

// Has reports whether i is a valid index into the palette.
func (p Palette) Has(i int) bool { return i >= 0 && i < len(p) }

// Color returns the CSS color string at index i. It returns "" for an
// out-of-range index so rendering never panics on bad data.
func (p Palette) Color(i int) string {
	if i < 0 || i >= len(p) {
		return ""
	}
	return p[i]
}
