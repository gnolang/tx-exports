// Package glossary holds the names of the game's formats and races, in the
// words of the glossary, for the realms that show
// them: r/players and game/v1 name the formats, game/v1 and campaign/v1 the
// races. The game server and the app keep their own copy, in TypeScript.
package glossary

import "strconv"

// NumFormats is the number of formats: 0 is 1v1, 1 is 2v2.
const NumFormats = 2

// NumRaces is the number of races, in the order of the game server's Race.
const NumRaces = 4

var (
	formatNames = [NumFormats]string{"1v1", "2v2"}
	raceNames   = [NumRaces]string{"Crystal Growers", "Gem Slimes", "Rock Golems", "Spark Wisps"}
)

// FormatName is the name of format: "1v1", "2v2", or "format 7" for a
// format a later game realm adds, which r/players may rate.
func FormatName(format int) string {
	if format >= 0 && format < NumFormats {
		return formatNames[format]
	}
	return "format " + strconv.Itoa(format)
}

// RaceName is the name of race, "unknown race" outside the races.
func RaceName(race int) string {
	if race >= 0 && race < NumRaces {
		return raceNames[race]
	}
	return "unknown race"
}
