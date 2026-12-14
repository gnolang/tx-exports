package policy

import (
	"testing"
	"time"
)

func TestDefaultsValid(t *testing.T) {
	if err := Default().Validate(); err != nil {
		t.Fatalf("default: %v", err)
	}
	if err := Demo().Validate(); err != nil {
		t.Fatalf("demo: %v", err)
	}
}

func TestValidateBounds(t *testing.T) {
	cases := []struct {
		name string
		mod  func(*Policy)
		want error
	}{
		{"negative limit", func(p *Policy) { p.SmallLimit = -1 }, ErrNegativeAmount},
		{"cap below limit", func(p *Policy) { p.DailyCap = p.SmallLimit - 1 }, ErrCapBelowLimit},
		{"zero approvals", func(p *Policy) { p.ApprovalsRequired = 0 }, ErrApprovals},
		{"too many approvals", func(p *Policy) { p.ApprovalsRequired = 21 }, ErrApprovals},
		{"negative cooloff", func(p *Policy) { p.CoolOff = -time.Second }, ErrDurationRange},
		{"huge cooloff", func(p *Policy) { p.AddressChangeCoolOff = MaxCoolOff + 1 }, ErrDurationRange},
		{"gov below cooloff", func(p *Policy) { p.GovCoolOff = p.CoolOff - 1 }, ErrGovBelowCoolOff},
		{"addr below gov", func(p *Policy) { p.AddressChangeCoolOff = p.GovCoolOff - 1 }, ErrAddrBelowGov},
		{"ttl too short", func(p *Policy) { p.CheckTTL = 30 * time.Second }, ErrCheckTTL},
		{"ttl too long", func(p *Policy) { p.CheckTTL = 2 * time.Hour }, ErrCheckTTL},
		{"no freeze", func(p *Policy) { p.FreezeDuration = 0 }, ErrFreezeNonPositive},
	}
	for _, c := range cases {
		p := Default()
		c.mod(&p)
		if got := p.Validate(); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
}

func TestEffectiveApprovals(t *testing.T) {
	p := Default()
	p.ApprovalsRequired = 2
	for members, want := range map[int]int{0: 0, 1: 0, 2: 1, 3: 2, 5: 2} {
		if got := p.EffectiveApprovals(members); got != want {
			t.Errorf("members=%d got %d want %d", members, got, want)
		}
	}
}

func TestFastPath(t *testing.T) {
	p := Default() // limit 5 GNOT, cap 10 GNOT
	if !p.IsFastPath(0, 5_000_000) {
		t.Error("limit should be fast")
	}
	if p.IsFastPath(0, 5_000_001) {
		t.Error("above limit should not be fast")
	}
	if !p.IsFastPath(5_000_000, 5_000_000) {
		t.Error("reaching cap exactly should be fast")
	}
	if p.IsFastPath(6_000_000, 5_000_000) {
		t.Error("exceeding cap should not be fast")
	}
	if p.IsFastPath(0, 0) || p.IsFastPath(0, -1) {
		t.Error("non-positive amounts are never fast")
	}
	if p.IsFastPath(9223372036854775807, 1) {
		t.Error("overflow must not be fast")
	}
}

func TestWindow(t *testing.T) {
	start := time.Date(2026, 12, 13, 0, 0, 0, 0, time.UTC)
	if got := SpentInWindow(start, 7, start.Add(Window-time.Second)); got != 7 {
		t.Errorf("inside window got %d", got)
	}
	if got := SpentInWindow(start, 7, start.Add(Window)); got != 0 {
		t.Errorf("after window got %d", got)
	}
}

func TestLoosens(t *testing.T) {
	old := Default()
	tighter := old
	tighter.SmallLimit = 1
	tighter.CoolOff = 12 * time.Hour
	if Loosens(old, tighter) {
		t.Error("tightening reported as loosening")
	}
	if ChangeCoolOff(old, tighter) != old.GovCoolOff {
		t.Error("tightening should use gov cool-off")
	}
	looser := old
	looser.ApprovalsRequired = 0
	if !Loosens(old, looser) {
		t.Error("fewer approvals should loosen")
	}
	if ChangeCoolOff(old, looser) != old.AddressChangeCoolOff {
		t.Error("loosening should use the longest cool-off")
	}
}

func TestSafeAdd(t *testing.T) {
	if s, ok := SafeAdd(2, 3); !ok || s != 5 {
		t.Error("2+3")
	}
	if _, ok := SafeAdd(9223372036854775807, 1); ok {
		t.Error("overflow")
	}
	if _, ok := SafeAdd(-1, 1); ok {
		t.Error("negative")
	}
}
