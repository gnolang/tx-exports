package atlas

import "testing"

func TestParseDir(t *testing.T) {
	cases := map[string]Dir{"n": North, "North": North, "E": East, "south": South, "w": West, "LEFT": West}
	for in, want := range cases {
		got, ok := ParseDir(in)
		if !ok || got != want {
			t.Errorf("ParseDir(%q) = %v,%v want %v", in, got, ok, want)
		}
	}
	if _, ok := ParseDir("x"); ok {
		t.Error("ParseDir(x) should fail")
	}
}

func TestOppositeAndStep(t *testing.T) {
	p := Pos{2, -1}
	for _, d := range Dirs {
		if p.Step(d).Step(d.Opposite()) != p {
			t.Errorf("step %v then back did not return", d)
		}
	}
	if (Pos{0, 0}).Step(North) != (Pos{0, -1}) {
		t.Error("north must decrease Y")
	}
}

func TestAdjacent(t *testing.T) {
	d, ok := Origin.Adjacent(Pos{1, 0})
	if !ok || d != East {
		t.Errorf("want east, got %v %v", d, ok)
	}
	if _, ok := Origin.Adjacent(Pos{1, 1}); ok {
		t.Error("diagonal is not adjacent")
	}
	if _, ok := Origin.Adjacent(Origin); ok {
		t.Error("a cell is not adjacent to itself")
	}
}

func TestKeyRoundTrip(t *testing.T) {
	for _, p := range []Pos{{0, 0}, {-Radius, Radius}, {Radius, -Radius}, {3, -7}} {
		k := p.Key()
		q, ok := ParseKey(k)
		if !ok || q != p {
			t.Errorf("round trip %v -> %q -> %v %v", p, k, q, ok)
		}
	}
	if (Pos{0, -3}).Key() != "12:09" {
		t.Errorf("unexpected key %q", (Pos{0, -3}).Key())
	}
	for _, bad := range []string{"", "1:2", "aa:bb", "99:99"} {
		if _, ok := ParseKey(bad); ok {
			t.Errorf("ParseKey(%q) should fail", bad)
		}
	}
}

func TestIn(t *testing.T) {
	if !(Pos{Radius, -Radius}).In() || (Pos{Radius + 1, 0}).In() {
		t.Error("bounds are wrong")
	}
}

func TestParsePath(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"nnee", "nnee"},
		{"n n e", "nne"},
		{"3n2e", "nnnee"},
		{"north,east", "ne"},
		{"2north", "nn"},
		{"S W", "sw"},
	}
	for _, c := range cases {
		got, err := ParsePath(c.in, 12)
		if err != "" {
			t.Errorf("ParsePath(%q) error %q", c.in, err)
			continue
		}
		s := ""
		for _, d := range got {
			s += d.Letter()
		}
		if s != c.want {
			t.Errorf("ParsePath(%q) = %q want %q", c.in, s, c.want)
		}
	}
	for _, bad := range []string{"", "x", "3", "13n", "nnnnnnnnnnnnn", "n?"} {
		if _, err := ParsePath(bad, 12); err == "" {
			t.Errorf("ParsePath(%q) should fail", bad)
		}
	}
}
