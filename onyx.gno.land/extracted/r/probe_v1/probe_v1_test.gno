package probe_v1

import "testing"

func TestAdd(cur realm, t *testing.T) {
	tally = 0
	val := Add(cross(cur), 5)
	if val != 5 {
		t.Fatalf("result from Add(): %d != 5", val)
	}
	if tally != val {
		t.Fatalf("tally (%d) != val (%d)", tally, val)
	}
}

func TestRender(t *testing.T) {
	tally = 7
	tallyName = "probe-v1-tally"
	res := Render("")
	want := "# probe-v1-tally\n\ntally: 7\n\nBuilt on gno.land\n"
	if res != want {
		t.Fatalf("render result %q != %q", res, want)
	}
}
