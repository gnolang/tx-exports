package pixelgrid

import "strconv"

// Color is one palette entry.
type Color struct {
	Name  string // human name, e.g. "Chalk White"
	Hex   string // CSS color used by SVG output, e.g. "#f4f1e8"
	Emoji string // square emoji used by markdown output
}

// Palette is an ordered list of colors. Index 0 is the background color:
// pixels with value 0 are considered "unpainted".
type Palette []Color

// Chalk is the default 9-color chalkboard palette. Every color maps to one of
// the nine square emojis, so a canvas renders identically as SVG and as
// clickable markdown.
var Chalk = Palette{
	{Name: "Slate", Hex: "#1f2a2c", Emoji: "⬛"},
	{Name: "Chalk White", Hex: "#f4f1e8", Emoji: "⬜"},
	{Name: "Brick Red", Hex: "#e0453a", Emoji: "🟥"},
	{Name: "Ember Orange", Hex: "#f28c28", Emoji: "🟧"},
	{Name: "Mead Gold", Hex: "#f6c945", Emoji: "🟨"},
	{Name: "Moss Green", Hex: "#4caf50", Emoji: "🟩"},
	{Name: "Lake Blue", Hex: "#3b7dd8", Emoji: "🟦"},
	{Name: "Plum Purple", Hex: "#9b59b6", Emoji: "🟪"},
	{Name: "Oak Brown", Hex: "#8d5a3b", Emoji: "🟫"},
}

// Len returns the number of colors in the palette.
func (p Palette) Len() int { return len(p) }

// Valid reports whether c is a valid index into the palette.
func (p Palette) Valid(c int) bool { return c >= 0 && c < len(p) }

// At returns the color at index c, or the background color if c is invalid.
func (p Palette) At(c int) Color {
	if !p.Valid(c) {
		return p[0]
	}
	return p[c]
}

// MustValid panics with a descriptive message if c is not a palette index.
func (p Palette) MustValid(c int) {
	if !p.Valid(c) {
		panic("invalid color " + strconv.Itoa(c) + ": palette has colors 0.." + strconv.Itoa(len(p)-1))
	}
}
