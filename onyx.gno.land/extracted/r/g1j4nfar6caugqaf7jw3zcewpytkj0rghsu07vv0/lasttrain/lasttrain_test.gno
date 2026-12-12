package lasttrain

import (
	"strings"
	"testing"
)

var testAddr = address("g1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")

var otherAddr = address("g1pppppppppppppppppppppppppppppppppppppp")

func mustPanic(t *testing.T, fn func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("expected panic")
		}
	}()
	fn()
}

func resetState() {
	scenarios = nil
	nextScenID = 1
	runs = nil
	nextRunID = 1
}

var morningTrains = "IC 101|30|1|0:1,1:2|0:2,1:3|0:3,1:4;RE 204|18|3|1:3,0:4|1:4,0:5;IC 305|26|3|0:3,1:4|0:5,1:6|0:6,1:7;RB 412|12|5|1:5,0:6|1:6,0:7;IC 507|24|5|0:5,1:6|0:7,1:8;RE 618|15|7|1:7,0:8|1:8,0:9"

func TestMorningJunction(t *testing.T) {
	resetState()
	id := createScenarioInternal(testAddr, "Morning Junction", "Main", "Loop", morningTrains)
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	rID := runBaselineInternal(testAddr, id)
	r := getRun(rID)
	if r.ServedWeight != 125 {
		t.Fatalf("baseline weight: got %d want 125", r.ServedWeight)
	}
	if r.TotalDelay != 0 {
		t.Fatalf("baseline delay: got %d want 0", r.TotalDelay)
	}
	if r.Evaluated != 401 {
		t.Fatalf("baseline evaluated: got %d want 401", r.Evaluated)
	}
	cID := applyClosureInternal(testAddr, id, 0, 3, 4)
	c := getRun(cID)
	if c.ServedWeight != 107 {
		t.Fatalf("closure weight: got %d want 107", c.ServedWeight)
	}
	if c.TotalDelay != 4 {
		t.Fatalf("closure delay: got %d want 4", c.TotalDelay)
	}
	if c.Evaluated != 162 {
		t.Fatalf("closure evaluated: got %d want 162", c.Evaluated)
	}
	if c.Choices[1] != -1 {
		t.Fatalf("RE 204 should be cancelled, got choice %d", c.Choices[1])
	}
	if c.Choices[0] != 0 {
		t.Fatalf("IC 101 choice: got %d want 0", c.Choices[0])
	}
}

func TestSingleTrack(t *testing.T) {
	resetState()
	trains := "Local A|10|1|0:1,1:2;Express B|30|1|0:1,1:2|0:2,1:3;Local C|12|2|0:2,1:3"
	id := createScenarioInternal(testAddr, "Single Track", "Main", "Loop", trains)
	rID := runBaselineInternal(testAddr, id)
	r := getRun(rID)
	if r.ServedWeight != 42 {
		t.Fatalf("weight: got %d want 42", r.ServedWeight)
	}
	if r.Choices[0] != -1 {
		t.Fatalf("Local A should be cancelled, got %d", r.Choices[0])
	}
}

func TestAllCancelValid(t *testing.T) {
	resetState()
	trains := "Solo|50|0|0:5"
	id := createScenarioInternal(testAddr, "Solo", "A", "B", trains)
	cID := applyClosureInternal(testAddr, id, 0, 5, 5)
	c := getRun(cID)
	if c.ServedWeight != 0 {
		t.Fatalf("weight: got %d want 0", c.ServedWeight)
	}
	if c.Choices[0] != -1 {
		t.Fatalf("choice: got %d want -1", c.Choices[0])
	}
}

func TestInvalidInputs(t *testing.T) {
	resetState()
	seven := "T|1|0|0:0;T|1|0|0:0;T|1|0|0:0;T|1|0|0:0;T|1|0|0:0;T|1|0|0:0;T|1|0|0:0"
	mustPanic(t, func() { createScenarioInternal(testAddr, "X", "A", "B", seven) })
	mustPanic(t, func() { createScenarioInternal(testAddr, "X", "A", "B", "T|0|0|0:0") })
	mustPanic(t, func() { createScenarioInternal(testAddr, "X", "A", "B", "T|1|0|0:12") })
	mustPanic(t, func() { createScenarioInternal(testAddr, "X", "A", "B", "T|1|0|0:1,0:1") })
	mustPanic(t, func() { createScenarioInternal(testAddr, "X", "A", "B", "T|1|0|0:2,0:1") })
	mustPanic(t, func() { createScenarioInternal(testAddr, "X", "A", "B", "T@|1|0|0:0") })
}

func TestOwnershipAndMissing(t *testing.T) {
	resetState()
	id := createScenarioInternal(testAddr, "Own", "A", "B", "T|1|0|0:0")
	mustPanic(t, func() { runBaselineInternal(otherAddr, id) })
	mustPanic(t, func() { runBaselineInternal(testAddr, 9999) })
	mustPanic(t, func() { applyClosureInternal(otherAddr, id, 0, 0, 0) })
}

func TestTieBreak(t *testing.T) {
	resetState()
	trains := "T 21|20|2|0:2,1:3|0:4,1:5;T 22|20|2|0:2,1:3|0:3,1:4;T 23|20|5|0:5,1:6|0:6,1:7"
	id := createScenarioInternal(testAddr, "Late Service", "A", "B", trains)
	rID := runBaselineInternal(testAddr, id)
	r := getRun(rID)
	if r.TotalDelay != 1 {
		t.Fatalf("delay: got %d want 1", r.TotalDelay)
	}
	want := []int{0, 1, 0}
	for i, w := range want {
		if r.Choices[i] != w {
			t.Fatalf("choice[%d]: got %d want %d (all: %v)", i, r.Choices[i], w, r.Choices)
		}
	}
}

func TestBoardAndRender(t *testing.T) {
	resetState()
	id := createScenarioInternal(testAddr, "Junction Test", "Main", "Loop", morningTrains)
	runBaselineInternal(testAddr, id)
	applyClosureInternal(testAddr, id, 0, 3, 4)
	bd := BoardData()
	if !strings.Contains(bd, "S|1|") {
		t.Fatalf("missing S line")
	}
	if !strings.Contains(bd, "R|") {
		t.Fatalf("missing R line")
	}
	out := Render("")
	if !strings.Contains(out, "# Last Train") {
		t.Fatalf("missing title")
	}
	if !strings.Contains(out, "Best among the published itineraries") {
		t.Fatalf("missing honest line")
	}
	if strings.Contains(out, "<") || strings.Contains(out, ">") || strings.Contains(out, "`") {
		t.Fatalf("sanitization failed")
	}
}

func TestSingleTrackClosure(t *testing.T) {
	resetState()
	trains := "Local A|10|1|0:1,1:2;Express B|30|1|0:1,1:2|0:2,1:3;Local C|12|2|0:2,1:3"
	id := createScenarioInternal(testAddr, "Single Track", "East", "Throat", trains)
	c := getRun(applyClosureInternal(testAddr, id, 0, 1, 1))
	if c.ServedWeight != 30 || c.TotalDelay != 1 {
		t.Fatalf("closure: got weight %d delay %d, want 30/1", c.ServedWeight, c.TotalDelay)
	}
	if c.Choices[0] != -1 || c.Choices[1] != 1 || c.Choices[2] != -1 {
		t.Fatalf("closure choices: got %v, want [-1 1 -1]", c.Choices)
	}
}

func TestLateServiceClosure(t *testing.T) {
	resetState()
	trains := "T 21|20|2|0:2,1:3|0:4,1:5;T 22|20|2|0:2,1:3|0:3,1:4;T 23|20|5|0:5,1:6|0:6,1:7"
	id := createScenarioInternal(testAddr, "Late Service", "Viaduct", "Lead", trains)
	c := getRun(applyClosureInternal(testAddr, id, 0, 2, 2))
	if c.ServedWeight != 60 || c.TotalDelay != 3 {
		t.Fatalf("closure: got weight %d delay %d, want 60/3", c.ServedWeight, c.TotalDelay)
	}
	if c.Choices[0] != 1 || c.Choices[1] != 1 || c.Choices[2] != 0 {
		t.Fatalf("closure choices: got %v, want [1 1 0]", c.Choices)
	}
}

func TestNameCharset(t *testing.T) {
	resetState()
	mustPanic(t, func() {
		createScenarioInternal(testAddr, "Bad|Name", "Main", "Loop", "T 1|10|1|0:1")
	})
	mustPanic(t, func() {
		createScenarioInternal(testAddr, "Good Name", "Seg|0", "Loop", "T 1|10|1|0:1")
	})
}
