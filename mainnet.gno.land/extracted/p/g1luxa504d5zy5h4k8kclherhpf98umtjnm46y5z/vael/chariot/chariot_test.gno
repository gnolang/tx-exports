package chariot

import "testing"

// Every fixture race, run by the browser's sim, must come out the same here.
func TestFixtures(t *testing.T) {
	for _, f := range fixtures {
		got := Run(f.seed, f.laps, f.whips)
		if got.Order != f.order || got.FinishMs != f.finishMs || got.Lanes != f.lanes || got.Ticks != f.ticks {
			t.Fatalf("%s: got order %v finish %v lanes %v ticks %d; want %v %v %v %d",
				f.name, got.Order, got.FinishMs, got.Lanes, got.Ticks, f.order, f.finishMs, f.lanes, f.ticks)
		}
	}
}

// One race each, for the gas numbers (see the GAS line of each).
func TestGas1Lap(t *testing.T)  { Run(fixtures[0].seed, 1, nil) }
func TestGas3Laps(t *testing.T) { f := fixtures[len(fixtures)-1]; Run(f.seed, f.laps, f.whips) }
