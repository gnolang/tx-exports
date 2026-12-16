package mstub0

import (

	kit "gno.land/p/g1xf9eym8hxl2rqaypj2chysyq0d362ayvxs087v/michikit/v1"
)

// No two cats look alike. One bit per look is enough to check it.
var (
	taken     = make([]byte, kit.Looks/8)
	takenLook int
)

// uniqueLook returns the first free look from a random number on and marks it
// as taken. Once all of them exist, which takes 9,216 cats, looks start to
// repeat and only the number tells two cats apart.
func uniqueLook(random uint64) uint64 { panic("stub") }

// skyOf is the sky a cat is born under, which tells its planet forever: deep
// space for the daily one, the violet nebula for the weekly one, the teal
// nebula for the monthly one and the red dwarf for special events. A dna is
// the look plus the sky, as kit.TraitsOf reads it.
func skyOf(kind int) uint64 { panic("stub") }

// The cat that wins a hackathon becomes a king: same cat, same number, but its
// fur turns to metal, light comes out from behind and it wears a crown. The
// metal tells which kind of hackathon it won, and the jewel keeps the color its
// fur had, so two kings never look the same either.
type metal struct{ name, base, shade, light string }

var metals = []metal{
	{name: "none"},
	{"bronze", "#c07a3e", "#6f3f17", "#ffd3a3"},
	{"silver", "#b4bfcc", "#66748a", "#f4f8fc"},
	{"gold", "#ecb52c", "#9a6a00", "#fff0a8"},
}

// crownOf is bronze for daily hackathons, silver for weekly ones and gold for
// the monthly and the special ones.
func crownOf(kind int) int { panic("stub") }

const (
	moonWhite = 5 // the fur that is recolored into metal
	skyEnd    = `fill="url(#s)"/>`
	furStop   = `offset=".45" stop-color="`
)

func drawCat(c *cat) string { panic("stub") }

// drawing is the cat as this contract draws it. It needs nothing outside the
// chain, so it is there for as long as the chain is.
func (c *cat) drawing() string { panic("stub") }

// The same cat has a photo portrait, put together from the same traits. Photos
// don't fit on a chain, so the house says where they are kept, and may move
// them. Without an address, the drawing stands in.
var art string

// picture is the portrait if there is one, or the drawing. Kings have their
// own, by metal: "<art>/<crown>/<look>.webp".
func (c *cat) picture() string { panic("stub") }

// SetArt tells where the portraits are kept: an https address without a slash
// at the end, or nothing to go back to the drawings. It changes pictures only.
func SetArt(cur realm, base string) { panic("stub") }

// Art returns the address set with SetArt.
func Art() string { return art }

// isArt accepts only what can't break out of a link or a page: https, then
// letters, digits and a few marks.
func isArt(s string) bool { panic("stub") }
