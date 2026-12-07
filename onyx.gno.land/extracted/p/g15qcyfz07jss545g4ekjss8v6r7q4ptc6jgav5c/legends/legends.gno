// Package legends holds the 15 programs of Axelrod's first tournament (1980),
// ported from the Python Axelrod library, as plain values. The same code is
// deployed as 15 realms under 15 addresses for the 1980 arena; this package
// lets another realm, such as the open round, play them without their realms.
package legends

import "gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"

// Slugs are short names of the 15 programs in 1980 paper order.
var slugs = [15]string{"tft", "tidemanchieruzzi", "nydegger", "grofman", "shubik", "steinrapoport", "grudger", "davis", "graaskamp", "downing", "feld", "joss", "tullock", "anonymous", "random"}

// Count is the number of programs.
const Count = 15

// Slug returns the short name of the program at 1980 paper place k+1.
func Slug(k int) string { return slugs[k] }

// Get returns the program at 1980 paper place k+1.
func Get(k int) pd.Strategy {
	switch k {
	case 0:
		return tftStrategy{}
	case 1:
		return tidemanchieruzziStrategy{}
	case 2:
		return nydeggerStrategy{}
	case 3:
		return grofmanStrategy{}
	case 4:
		return shubikStrategy{}
	case 5:
		return steinrapoportStrategy{}
	case 6:
		return grudgerStrategy{}
	case 7:
		return davisStrategy{}
	case 8:
		return graaskampStrategy{}
	case 9:
		return downingStrategy{}
	case 10:
		return feldStrategy{}
	case 11:
		return jossStrategy{}
	case 12:
		return tullockStrategy{}
	case 13:
		return anonymousStrategy{}
	case 14:
		return randomStrategy{}
	}
	panic("no such legend")
}
