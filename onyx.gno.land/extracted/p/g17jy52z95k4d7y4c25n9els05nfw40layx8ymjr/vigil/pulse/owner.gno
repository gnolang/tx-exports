package pulse

import (
	"errors"
	"strconv"
)

// HeartbeatOwner is a drop-in, succession-aware ownership primitive for
// immutable Gno realms.
//
// Unlike bare single-admin ownership (which permanently bricks a realm if the
// admin loses their key), HeartbeatOwner lets a designated successor take over
// admin authority after HeartbeatSec of owner silence + GraceSec of public
// challenge window. A single CheckIn by the active owner aborts any handover.
type HeartbeatOwner struct {
	owner           address
	successor       address
	guardian        address
	heartbeatSec    int64
	graceSec        int64
	lastCheckIn     int64
	graceStartedAt  int64
	guardianUsed    bool
	handoverCount   uint64
}

// NewHeartbeatOwner creates a succession-aware owner guard.
func NewHeartbeatOwner(owner, successor, guardian address, heartbeatSec, graceSec, now int64) (*HeartbeatOwner, error) {
	if err := ValidateCanonicalAddress(owner); err != nil {
		return nil, errors.New("owner: " + err.Error())
	}
	if err := ValidateCanonicalAddress(successor); err != nil {
		return nil, errors.New("successor: " + err.Error())
	}
	if owner == successor {
		return nil, errors.New("successor must differ from current owner")
	}
	if guardian != "" {
		if err := ValidateCanonicalAddress(guardian); err != nil {
			return nil, errors.New("guardian: " + err.Error())
		}
		if guardian == owner || guardian == successor {
			return nil, errors.New("guardian must differ from owner and successor")
		}
	}
	if heartbeatSec < MinHeartbeatSec || heartbeatSec > MaxHeartbeatSec {
		return nil, errors.New("heartbeat interval out of bounds")
	}
	if graceSec < MinGraceSec || graceSec > MaxGraceSec {
		return nil, errors.New("grace period out of bounds")
	}
	if now <= 0 {
		return nil, errors.New("timestamp must be positive")
	}

	return &HeartbeatOwner{
		owner:        owner,
		successor:    successor,
		guardian:     guardian,
		heartbeatSec: heartbeatSec,
		graceSec:     graceSec,
		lastCheckIn:  now,
	}, nil
}

func (h *HeartbeatOwner) Owner() address        { return h.owner }
func (h *HeartbeatOwner) Successor() address    { return h.successor }
func (h *HeartbeatOwner) Guardian() address     { return h.guardian }
func (h *HeartbeatOwner) LastCheckIn() int64    { return h.lastCheckIn }
func (h *HeartbeatOwner) HeartbeatSec() int64   { return h.heartbeatSec }
func (h *HeartbeatOwner) GraceSec() int64       { return h.graceSec }
func (h *HeartbeatOwner) HandoverCount() uint64 { return h.handoverCount }

func (h *HeartbeatOwner) EffectiveGraceSec() int64 {
	if h.guardianUsed {
		return h.graceSec * 2
	}
	return h.graceSec
}

func (h *HeartbeatOwner) HeartbeatDeadline() int64 {
	return h.lastCheckIn + h.heartbeatSec
}

func (h *HeartbeatOwner) GraceDeadline() int64 {
	if h.graceStartedAt == 0 {
		return 0
	}
	return h.graceStartedAt + h.EffectiveGraceSec()
}

// StatusAt returns ACTIVE, SILENT, GRACE, or EXECUTABLE.
func (h *HeartbeatOwner) StatusAt(now int64) Status {
	if h.graceStartedAt > 0 {
		if now >= h.GraceDeadline() {
			return StatusExecutable
		}
		return StatusGrace
	}
	if now >= h.HeartbeatDeadline() {
		return StatusSilent
	}
	return StatusActive
}

// AssertOwner panics if caller is not the active owner.
// Calling an owner-only function automatically counts as a live proof-of-life
// unless a grace window is active (requiring an explicit CheckIn to veto).
func (h *HeartbeatOwner) AssertOwner(caller address, now int64) {
	if caller != h.owner {
		panic("unauthorized: caller is not the active realm owner")
	}
	if h.graceStartedAt == 0 {
		h.lastCheckIn = now
	}
}

// CheckIn resets the heartbeat timer and immediately vetoes any active handover grace window.
func (h *HeartbeatOwner) CheckIn(caller address, now int64) (bool, error) {
	if caller != h.owner {
		return false, errors.New("only the active owner can check in")
	}
	aborted := h.graceStartedAt > 0
	h.lastCheckIn = now
	h.graceStartedAt = 0
	h.guardianUsed = false
	return aborted, nil
}

// SetSuccessor lets the active owner appoint a new backup successor.
func (h *HeartbeatOwner) SetSuccessor(caller, next address, now int64) error {
	if caller != h.owner {
		return errors.New("only the active owner can rotate successor")
	}
	if err := ValidateCanonicalAddress(next); err != nil {
		return err
	}
	if next == h.owner {
		return errors.New("successor must differ from active owner")
	}
	if h.guardian != "" && next == h.guardian {
		return errors.New("successor must differ from guardian")
	}
	h.successor = next
	h.lastCheckIn = now
	h.graceStartedAt = 0
	h.guardianUsed = false
	return nil
}

// StartHandover opens the grace challenge period once the active owner is silent.
func (h *HeartbeatOwner) StartHandover(caller address, now int64) error {
	if err := ValidateCanonicalAddress(caller); err != nil {
		return err
	}
	st := h.StatusAt(now)
	if st != StatusSilent {
		return errors.New("cannot start handover while owner status is " + st.String())
	}
	h.graceStartedAt = now
	h.guardianUsed = false
	return nil
}

// GuardianDelay lets the guardian double the handover grace period once.
func (h *HeartbeatOwner) GuardianDelay(caller address, now int64) error {
	if h.guardian == "" {
		return errors.New("no guardian configured")
	}
	if caller != h.guardian {
		return errors.New("only the guardian can delay handover")
	}
	if h.StatusAt(now) != StatusGrace {
		return errors.New("guardian delay only valid during GRACE status")
	}
	if h.guardianUsed {
		return errors.New("guardian delay already used for this grace window")
	}
	h.guardianUsed = true
	return nil
}

// FinalizeHandover transfers realm ownership to the designated successor once Grace expires.
// The previous owner becomes the new fallback successor until the new owner rotates it.
func (h *HeartbeatOwner) FinalizeHandover(now int64) (address, address, error) {
	st := h.StatusAt(now)
	if st != StatusExecutable {
		return "", "", errors.New("handover not executable (status: " + st.String() + ")")
	}
	oldOwner := h.owner
	newOwner := h.successor
	h.owner = newOwner
	h.successor = oldOwner
	h.lastCheckIn = now
	h.graceStartedAt = 0
	h.guardianUsed = false
	h.handoverCount++
	return oldOwner, newOwner, nil
}

// SummaryLine renders a concise Markdown status line for gnoweb realm pages.
func (h *HeartbeatOwner) SummaryLine(now int64) string {
	st := h.StatusAt(now)
	return "**Admin:** `" + h.owner.String() + "` | **Successor:** `" + h.successor.String() +
		"` | **Status:** `" + st.String() + "` | **Handovers:** " + strconv.FormatUint(h.handoverCount, 10)
}
