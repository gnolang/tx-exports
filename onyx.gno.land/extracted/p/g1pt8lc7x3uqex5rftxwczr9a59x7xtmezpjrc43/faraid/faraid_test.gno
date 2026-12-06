package faraid

import "testing"

func share(r Result, rel string) string {
	for _, s := range r.Shares {
		if s.Relation == rel {
			return s.Total.String()
		}
	}
	return "-"
}

type tc struct {
	name string
	f    Family
	want map[string]string
	awl  bool
	radd bool
}

func TestCases(t *testing.T) {
	cases := []tc{
		{"wife, son, daughter", Family{Wives: 1, Sons: 1, Daughters: 1}, map[string]string{"wife": "1/8", "son": "7/12", "daughter": "7/24"}, false, false},
		{"husband, father, mother (Umariyyah)", Family{Husband: true, Father: true, Mother: true}, map[string]string{"husband": "1/2", "mother": "1/6", "father": "1/3"}, false, false},
		{"wife, father, mother (Umariyyah)", Family{Wives: 1, Father: true, Mother: true}, map[string]string{"wife": "1/4", "mother": "1/4", "father": "1/2"}, false, false},
		{"one daughter, father", Family{Daughters: 1, Father: true}, map[string]string{"daughter": "1/2", "father": "1/2"}, false, false},
		{"husband, 2 sisters ('awl 7/6)", Family{Husband: true, Sisters: 2}, map[string]string{"husband": "3/7", "sister": "4/7"}, true, false},
		{"husband, 2 daughters, father, mother ('awl 15/12)", Family{Husband: true, Daughters: 2, Father: true, Mother: true}, map[string]string{"husband": "1/5", "daughter": "8/15", "father": "2/15", "mother": "2/15"}, true, false},
		{"mother, daughter (radd)", Family{Mother: true, Daughters: 1}, map[string]string{"mother": "1/4", "daughter": "3/4"}, false, true},
		{"wife, daughter (radd, wife excluded)", Family{Wives: 1, Daughters: 1}, map[string]string{"wife": "1/8", "daughter": "7/8"}, false, true},
		{"son blocks brothers", Family{Sons: 2, Brothers: 3}, map[string]string{"son": "1", "brother": "-"}, false, false},
		{"daughter + sister (ma'al ghair)", Family{Daughters: 1, Sisters: 1}, map[string]string{"daughter": "1/2", "sister": "1/2"}, false, false},
		{"brothers and sisters", Family{Brothers: 1, Sisters: 2}, map[string]string{"brother": "1/2", "sister": "1/2"}, false, false},
		{"only husband (radd to spouse)", Family{Husband: true}, map[string]string{"husband": "1"}, false, true},
		{"4 wives, mother, 2 brothers", Family{Wives: 4, Mother: true, Brothers: 2}, map[string]string{"wife": "1/4", "mother": "1/6", "brother": "7/12"}, false, false},
	}
	for _, c := range cases {
		r := Compute(c.f)
		if r.Sum().String() != "1" {
			t.Errorf("%s: shares sum to %s", c.name, r.Sum().String())
		}
		for rel, want := range c.want {
			if got := share(r, rel); got != want {
				t.Errorf("%s: %s got %s want %s", c.name, rel, got, want)
			}
		}
		if r.Awl != c.awl || r.Radd != c.radd {
			t.Errorf("%s: awl=%v radd=%v", c.name, r.Awl, r.Radd)
		}
	}
}

func TestFracOf(t *testing.T) {
	if F(7, 24).Of(24_000_000) != 7_000_000 {
		t.Error("Of")
	}
	if F(1, 3).Of(10) != 3 {
		t.Error("Of rounding")
	}
}
