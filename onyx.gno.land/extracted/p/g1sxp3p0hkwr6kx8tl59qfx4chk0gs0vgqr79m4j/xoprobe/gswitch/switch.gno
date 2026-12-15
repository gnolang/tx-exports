package gswitch

// Timelocked model switch (guard v2). Changing the live model takes effect
// only Delay blocks after it is proposed, so users see the change coming
// and can leave before it applies. Removing the model is a switch too: a
// model can only tighten, so removing it loosens. Delay is fixed at
// creation; who may propose or cancel is the realm's decision.
//
// The switch emits no events: the realm that owns it emits them (Propose,
// Cancel, and Apply when it returns true), so each event carries that
// realm's own pkg_path and no other realm can emit one in its name. The
// package takes no realm value, which Onyx would hold for manual approval.

const (
	MaxSwitchDelay  = int64(10_000_000) // blocks
	MaxSwitchHeight = int64(1) << 62    // so h+Delay cannot overflow
)

// ModelRef names a model by hub ID and sha256, so a reused ID cannot slip
// in another model. The zero ModelRef means "no model".
type ModelRef struct {
	ID  int
	SHA string
}

func (m ModelRef) none() bool { return m.ID == 0 && m.SHA == "" }

func checkRef(m ModelRef) {
	if m.none() {
		return
	}
	if m.ID <= 0 || len(m.SHA) != 64 {
		panic("switch: bad model ref")
	}
	for i := 0; i < 64; i++ {
		c := m.SHA[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("switch: bad model ref")
		}
	}
}

type Switch struct {
	Delay      int64
	Live       ModelRef
	Pending    ModelRef
	HasPending bool
	ProposedAt int64 // block height
	ActivateAt int64 // block height from which Pending is live
}

func NewSwitch(live ModelRef, delay int64) *Switch {
	checkRef(live)
	if delay <= 0 || delay > MaxSwitchDelay {
		panic("switch: bad delay")
	}
	return &Switch{Delay: delay, Live: live}
}

// Propose schedules m to become live at height h+Delay.
func (s *Switch) Propose(m ModelRef, h int64) {
	checkRef(m)
	if h < 0 || h > MaxSwitchHeight-s.Delay {
		panic("switch: bad height")
	}
	s.Apply(h)
	if s.HasPending {
		panic("switch: a switch is already pending")
	}
	if m == s.Live {
		panic("switch: already live")
	}
	s.Pending, s.HasPending, s.ProposedAt, s.ActivateAt = m, true, h, h+s.Delay
}

// Cancel drops a pending switch that has not yet taken effect.
func (s *Switch) Cancel(h int64) {
	s.Apply(h)
	if !s.HasPending {
		panic("switch: nothing pending")
	}
	s.Pending, s.HasPending, s.ProposedAt, s.ActivateAt = ModelRef{}, false, 0, 0
}

// Apply makes a due switch live and reports whether it did. Realms call it
// before each decision; Propose and Cancel call it too.
func (s *Switch) Apply(h int64) bool {
	if !s.HasPending || h < s.ActivateAt {
		return false
	}
	s.Live = s.Pending
	s.Pending, s.HasPending, s.ProposedAt, s.ActivateAt = ModelRef{}, false, 0, 0
	return true
}

// Current is the model live at height h, whether or not Apply has run.
func (s *Switch) Current(h int64) ModelRef {
	if s.HasPending && h >= s.ActivateAt {
		return s.Pending
	}
	return s.Live
}
