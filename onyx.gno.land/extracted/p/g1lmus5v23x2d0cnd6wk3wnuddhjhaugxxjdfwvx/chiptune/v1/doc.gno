// Package chiptune parses, validates and renders short NES-style tunes.
//
// A Song has four monophonic channels, modelled on the NES sound chip:
//
//	lead     pulse wave 1   C3..C7
//	harmony  pulse wave 2   C3..C7
//	bass     triangle wave  E1..C5
//	drums    noise          k s h o c (kick, snare, closed hat, open hat, crash)
//
// Time is counted in steps; one step is a sixteenth note, and a bar has 16
// steps. Each channel is written as a line of whitespace-separated tokens:
//
//	C4      a note, two steps long (an eighth note, the default)
//	C#4:4   a note with an explicit length in steps (1..32)
//	Eb5:1   flats are accepted and stored as sharps (D#5:1)
//	.       a rest, two steps long
//	.:8     a rest with an explicit length
//	|       a bar line; ignored by the parser, written back by Format
//
// Drum tokens are k, s, h, o, c with the same length suffix.
//
// Parse turns a channel line into Notes, Format writes Notes back in a
// canonical form, and Song.SVG draws the whole tune as a piano roll that
// gnoweb can display as a data: image, with an optional animated play head.
// The package has no state and no dependencies beyond the standard library,
// so any realm can import it to store, check or show tunes.
package chiptune
