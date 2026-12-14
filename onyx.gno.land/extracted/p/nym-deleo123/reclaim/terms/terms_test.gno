package terms

import (
	"strings"
	"testing"
	"time"
)

func TestFairIsValidAndFair(t *testing.T) {
	f := Fair()
	if err := f.Validate(); err != nil {
		t.Fatalf("Fair() invalid: %v", err)
	}
	if !f.IsFair() {
		t.Fatal("Fair() must be fair")
	}
}

func TestValidate(t *testing.T) {
	cases := []struct {
		name string
		mut  func(*Terms)
		want error
	}{
		{"version", func(x *Terms) { x.Version = 0 }, ErrVersion},
		{"moderation", func(x *Terms) { x.ModerationMode = "delete" }, ErrModeration},
		{"expiry", func(x *Terms) { x.Expiry = "sometimes" }, ErrExpiry},
		{"ttl", func(x *Terms) { x.Expiry = ExpiryFixed }, ErrTTL},
		{"window", func(x *Terms) { x.ModerationMode = ModerationEvict }, ErrWindow},
		{"sweep", func(x *Terms) { x.SweepAllowed = true }, ErrSweep},
		{"negative", func(x *Terms) { x.GracePeriod = -time.Second }, ErrNegative},
		{"notes", func(x *Terms) { x.Notes = strings.Repeat("a", MaxNotesLen+1) }, ErrNotes},
	}
	for _, c := range cases {
		x := Fair()
		c.mut(&x)
		if got := x.Validate(); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestUnfair(t *testing.T) {
	x := Fair()
	x.AdminCanDelete = true
	if x.IsFair() {
		t.Fatal("AdminCanDelete must not be fair")
	}
	x = Fair()
	x.OwnerCanRelease = false
	if x.IsFair() {
		t.Fatal("!OwnerCanRelease must not be fair")
	}
}

func TestCardAndEncode(t *testing.T) {
	x := Fair()
	x.Expiry = ExpiryFixed
	x.DefaultTTL = 24 * time.Hour
	x.GracePeriod = 24 * time.Hour
	x.SweepAllowed = true
	card := x.Card()
	for _, want := range []string{"Deposit Terms v1", "24 hours", "anyone may clean up"} {
		if !strings.Contains(card, want) {
			t.Errorf("card missing %q:\n%s", want, card)
		}
	}
	enc := x.Encode()
	if !strings.Contains(enc, `"default_ttl_s":86400`) || !strings.Contains(enc, `"sweep_allowed":true`) {
		t.Errorf("bad encoding: %s", enc)
	}
}

func TestHuman(t *testing.T) {
	if Human(72*time.Hour) != "3 days" || Human(48*time.Hour) != "48 hours" || Human(time.Hour) != "1 hour" || Human(90*time.Second) != "90 seconds" {
		t.Fatal("Human formatting broken")
	}
}
