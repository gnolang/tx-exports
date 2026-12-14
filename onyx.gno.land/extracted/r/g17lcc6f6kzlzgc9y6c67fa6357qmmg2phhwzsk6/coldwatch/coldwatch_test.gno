package coldwatch

import (
	"strings"
	"testing"
)

const (
	bob   address = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
)

func TestIsAnomaly(t *testing.T) {
	prior := []int64{1000, 1000, 1000}
	if isAnomaly(prior, 1500, 50) {
		t.Fatal("exactly +50% is not above the threshold")
	}
	if !isAnomaly(prior, 1501, 50) {
		t.Fatal("+50.1% must be flagged")
	}
	if isAnomaly([]int64{1000, 1000}, 9999, 50) {
		t.Fatal("fewer than 3 readings never flags")
	}
	if !isAnomaly(prior, 1201, 20) {
		t.Fatal("custom threshold 20% must flag 1201")
	}
}

func TestValidation(t *testing.T) {
	if validateName("") == "" || validateName("a|b") == "" || validateName("a:b") == "" {
		t.Fatal("bad names must be rejected")
	}
	if validateName(strings.Repeat("x", 33)) == "" {
		t.Fatal("33 characters must be rejected")
	}
	if validateName("abidjan-1") != "" {
		t.Fatal("good name rejected")
	}
	if validateThreshold(9) == "" || validateThreshold(501) == "" || validateThreshold(50) != "" {
		t.Fatal("threshold bounds wrong")
	}
}

func TestRegisterReportAndRender(cur realm, t *testing.T) {
	Register(cross(cur), "abidjan-1", 0)
	for i := 0; i < 3; i++ {
		if Report(cross(cur), "abidjan-1", 1000) {
			t.Fatal("unexpected anomaly")
		}
	}
	if !Report(cross(cur), "abidjan-1", 1600) {
		t.Fatal("1600 vs average 1000 must be flagged at the default 50%")
	}
	if Report(cross(cur), "abidjan-1", 1100) {
		t.Fatal("1100 must not be flagged")
	}
	out := Render("abidjan-1")
	if !strings.Contains(out, "ANOMALY") || !strings.Contains(out, string(find("abidjan-1").owner)) {
		t.Fatal("render must show the anomaly and the owner")
	}
	if !strings.Contains(Render(""), "abidjan-1") {
		t.Fatal("index must list the site")
	}
}

func TestOnlyOwnerCanReport(cur realm, t *testing.T) {
	Register(cross(cur), "owned-by-alice", 20)
	s := find("owned-by-alice")
	if s == nil || s.threshold != 20 {
		t.Fatal("site must exist with threshold 20")
	}
	if s.owner != cur.Address() {
		t.Fatal("owner must be the registering caller")
	}
	if ownerCheck(s, s.owner) != "" {
		t.Fatal("owner must pass")
	}
	if ownerCheck(s, bob) == "" || ownerCheck(s, bob) != "only the site owner can report" {
		t.Fatal("another address must be refused")
	}
}
