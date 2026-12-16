package glossary

import "testing"

func TestFormatName(t *testing.T) {
	cases := map[int]string{0: "1v1", 1: "2v2", 2: "format 2", 7: "format 7", -1: "format -1"}
	for format, want := range cases {
		if got := FormatName(format); got != want {
			t.Errorf("FormatName(%d): want %q, got %q", format, want, got)
		}
	}
}

func TestRaceName(t *testing.T) {
	cases := map[int]string{0: "Crystal Growers", 1: "Gem Slimes", 2: "Rock Golems", 3: "Spark Wisps", 4: "unknown race", -1: "unknown race"}
	for race, want := range cases {
		if got := RaceName(race); got != want {
			t.Errorf("RaceName(%d): want %q, got %q", race, want, got)
		}
	}
}
