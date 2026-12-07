// Package clockwork is a small, data-driven workflow engine.
//
// A Workflow is declared once as data: a list of states, a list of named
// transitions between them, and the role a caller needs to fire each
// transition. Instances of a workflow then move from state to state through
// Apply, which is a pure function: it takes an Instance value and returns a
// new Instance value, never touching the old one.
//
// Every transition is a compare-and-set on the instance version. A caller
// passes the version it last saw; if the instance has moved on since, the
// transition is refused with ErrVersionConflict and the instance is flagged
// "needs review". While flagged, only the instance owner can move it again,
// by choosing a branch with Resolve.
//
// The package holds no state and never reads the caller itself: the realm
// that imports it decides who the caller is and where instances are stored.
package clockwork

import (
	"errors"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Roles a transition can require.
const (
	// RoleOwner admits only the instance owner.
	RoleOwner = "owner"
	// RoleParticipant admits the instance owner and every listed participant.
	RoleParticipant = "participant"
	// RoleAny admits every caller.
	RoleAny = "any"
)

// Event kinds recorded in an instance log.
const (
	// KindStart is the first event of every instance.
	KindStart = "start"
	// KindTransition records a successful transition.
	KindTransition = "transition"
	// KindConflict records a refused transition that flagged the instance.
	KindConflict = "conflict"
	// KindResolve records the owner clearing a conflict.
	KindResolve = "resolve"
)

// Size limits, kept small so that one instance always fits in one page.
const (
	MaxStates       = 16
	MaxTransitions  = 32
	MaxParticipants = 8
	MaxIDLen        = 32
	MaxLabelLen     = 48
	MaxLogEvents    = 64
)

// Errors returned by the engine. Realms usually turn them into panics.
var (
	ErrInvalidWorkflow   = errors.New("clockwork: invalid workflow")
	ErrUnknownTransition = errors.New("clockwork: unknown transition")
	ErrWrongState        = errors.New("clockwork: transition not allowed from current state")
	ErrRoleRejected      = errors.New("clockwork: caller lacks the required role")
	ErrVersionConflict   = errors.New("clockwork: version conflict")
	ErrNeedsReview       = errors.New("clockwork: instance needs review by its owner")
	ErrNotInReview       = errors.New("clockwork: instance is not in review")
	ErrNotOwner          = errors.New("clockwork: only the instance owner can resolve")
	ErrGuardRejected     = errors.New("clockwork: guard rejected the transition")
	ErrLogFull           = errors.New("clockwork: instance log is full")
	ErrInvalidInstance   = errors.New("clockwork: invalid instance")
)

// State is one node of a workflow.
type State struct {
	ID       string // short identifier, [a-z0-9_-]
	Label    string // human label shown in Render
	Terminal bool   // no transition may leave a terminal state
}

// GuardInput is what a guard sees. It is a plain value: a guard cannot
// reach or change the instance through it.
type GuardInput struct {
	Workflow   string
	Instance   string
	Transition string
	From       string
	To         string
	Caller     address
	Version    uint
	Height     int64
}

// Guard is an optional check run before a transition fires. Returning an
// error, or panicking, refuses the transition and leaves the instance as it was.
// Guards can only be set by Go code that builds a Workflow; they never come
// from transaction arguments.
type Guard func(in GuardInput) error

// Transition is one named edge of a workflow.
type Transition struct {
	Name  string
	From  string
	To    string
	Role  string // RoleOwner, RoleParticipant or RoleAny
	Guard Guard  // optional, nil means no guard
}

// Workflow is a validated workflow definition. Build it with NewWorkflow or Parse.
type Workflow struct {
	ID          string
	Name        string
	Initial     string
	States      []State
	Transitions []Transition
}

// Event is one line of an instance log.
type Event struct {
	Kind       string // KindStart, KindTransition, KindConflict or KindResolve
	Transition string // transition name, or "" for start and stay-resolves
	From       string
	To         string
	Caller     address
	Version    uint // instance version after the event
	Height     int64
}

// Instance is one run of a workflow.
type Instance struct {
	ID           string
	Workflow     string
	State        string
	Version      uint
	Owner        address
	Participants []address
	NeedsReview  bool
	Log          []Event
}

// NewWorkflow copies its inputs into a Workflow and validates it.
func NewWorkflow(id, name, initial string, states []State, transitions []Transition) (Workflow, error) {
	w := Workflow{
		ID:          id,
		Name:        name,
		Initial:     initial,
		States:      append([]State{}, states...),
		Transitions: append([]Transition{}, transitions...),
	}
	if err := w.Validate(); err != nil {
		return Workflow{}, err
	}
	return w, nil
}

// Validate reports the first problem in a definition: bad or duplicate state
// ids, a missing initial state, unknown states in a transition, duplicate
// transition names, unknown roles, or an edge leaving a terminal state.
func (w Workflow) Validate() error {
	if err := checkLabel("workflow name", w.Name); err != nil {
		return err
	}
	if len(w.States) == 0 || len(w.States) > MaxStates {
		return invalid("need 1 to %d states, got %d", MaxStates, len(w.States))
	}
	if len(w.Transitions) > MaxTransitions {
		return invalid("at most %d transitions, got %d", MaxTransitions, len(w.Transitions))
	}
	seen := map[string]bool{}
	for _, s := range w.States {
		if err := checkID("state", s.ID); err != nil {
			return err
		}
		if seen[s.ID] {
			return invalid("duplicate state %q", s.ID)
		}
		seen[s.ID] = true
		if err := checkLabel("state label", s.Label); err != nil {
			return err
		}
	}
	if w.Initial == "" {
		return invalid("no initial state")
	}
	if !seen[w.Initial] {
		return invalid("initial state %q is not a state", w.Initial)
	}
	names := map[string]bool{}
	for _, t := range w.Transitions {
		if err := checkID("transition", t.Name); err != nil {
			return err
		}
		if names[t.Name] {
			return invalid("duplicate transition %q", t.Name)
		}
		names[t.Name] = true
		if !seen[t.From] {
			return invalid("transition %q: unknown state %q", t.Name, t.From)
		}
		if !seen[t.To] {
			return invalid("transition %q: unknown state %q", t.Name, t.To)
		}
		if w.mustState(t.From).Terminal {
			return invalid("transition %q leaves terminal state %q", t.Name, t.From)
		}
		if t.Role != RoleOwner && t.Role != RoleParticipant && t.Role != RoleAny {
			return invalid("transition %q: unknown role %q", t.Name, t.Role)
		}
	}
	return nil
}

// StateByID returns the state with the given id.
func (w Workflow) StateByID(id string) (State, bool) {
	for _, s := range w.States {
		if s.ID == id {
			return s, true
		}
	}
	return State{}, false
}

// TransitionByName returns the transition with the given name.
func (w Workflow) TransitionByName(name string) (Transition, bool) {
	for _, t := range w.Transitions {
		if t.Name == name {
			return t, true
		}
	}
	return Transition{}, false
}

// Next lists the transitions that leave the instance's current state,
// in definition order, whoever the caller is.
func (w Workflow) Next(in Instance) []Transition {
	var out []Transition
	for _, t := range w.Transitions {
		if t.From == in.State {
			out = append(out, t)
		}
	}
	return out
}

// IsTerminal reports whether the instance sits in a terminal state.
func (w Workflow) IsTerminal(in Instance) bool {
	s, ok := w.StateByID(in.State)
	return ok && s.Terminal
}

// Start returns a new instance of w in its initial state, at version 0.
// Participants must be valid, distinct addresses and must not repeat the owner.
func Start(w Workflow, id string, owner address, participants []address, height int64) (Instance, error) {
	if id == "" {
		return Instance{}, wrap(ErrInvalidInstance, "empty id")
	}
	if !owner.IsValid() {
		return Instance{}, wrap(ErrInvalidInstance, "bad owner address")
	}
	if len(participants) > MaxParticipants {
		return Instance{}, wrapf(ErrInvalidInstance, "at most %d participants", MaxParticipants)
	}
	seen := map[address]bool{owner: true}
	for _, p := range participants {
		if !p.IsValid() {
			return Instance{}, wrap(ErrInvalidInstance, "bad participant address")
		}
		if seen[p] {
			return Instance{}, wrap(ErrInvalidInstance, "participant listed twice")
		}
		seen[p] = true
	}
	return Instance{
		ID:           id,
		Workflow:     w.ID,
		State:        w.Initial,
		Version:      0,
		Owner:        owner,
		Participants: append([]address{}, participants...),
		Log: []Event{{
			Kind:   KindStart,
			To:     w.Initial,
			Caller: owner,
			Height: height,
		}},
	}, nil
}

// HasRole reports whether caller holds role on the instance.
func HasRole(in Instance, role string, caller address) bool {
	switch role {
	case RoleAny:
		return true
	case RoleOwner:
		return caller == in.Owner
	case RoleParticipant:
		return caller == in.Owner || isParticipant(in, caller)
	}
	return false
}

// IsMember reports whether caller is the owner or a participant.
func IsMember(in Instance, caller address) bool {
	return HasRole(in, RoleParticipant, caller)
}

// Apply fires the named transition and returns the next instance.
//
// expected is the version the caller last saw. The checks run in this order:
//  1. a flagged instance refuses everything (ErrNeedsReview);
//  2. the transition must exist (ErrUnknownTransition);
//  3. the caller must hold its role (ErrRoleRejected);
//  4. expected must equal the current version (ErrVersionConflict);
//  5. the transition must leave the current state (ErrWrongState);
//  6. the guard, if any, must pass (ErrGuardRejected).
//
// On ErrVersionConflict raised by a member (owner or participant), the
// returned instance is the input flagged NeedsReview with a conflict event
// appended; the caller should store it. On every other error the input is
// returned unchanged.
func Apply(w Workflow, in Instance, name string, caller address, expected uint, height int64) (Instance, error) {
	if in.NeedsReview {
		return in, ErrNeedsReview
	}
	t, ok := w.TransitionByName(name)
	if !ok {
		return in, ErrUnknownTransition
	}
	if !HasRole(in, t.Role, caller) {
		return in, ErrRoleRejected
	}
	if expected != in.Version {
		err := wrapf(ErrVersionConflict, "have v%d, expected v%d", in.Version, expected)
		if !IsMember(in, caller) {
			// Strangers on "any" transitions cannot flag instances they do not belong to.
			return in, err
		}
		flagged := withEvent(in, Event{
			Kind:       KindConflict,
			Transition: name,
			From:       in.State,
			To:         in.State,
			Caller:     caller,
			Version:    in.Version,
			Height:     height,
		})
		flagged.NeedsReview = true
		return flagged, err
	}
	if t.From != in.State {
		return in, ErrWrongState
	}
	if len(in.Log) >= MaxLogEvents {
		return in, ErrLogFull
	}
	if err := runGuard(w, in, t, caller, height); err != nil {
		return in, err
	}
	out := withEvent(in, Event{
		Kind:       KindTransition,
		Transition: t.Name,
		From:       in.State,
		To:         t.To,
		Caller:     caller,
		Version:    in.Version + 1,
		Height:     height,
	})
	out.State = t.To
	out.Version = in.Version + 1
	return out, nil
}

// Resolve clears a flagged instance. Only the owner may call it, with the
// current version. branch is the name of a transition leaving the current
// state, or "" to stay where the instance is. The branch ignores roles (the
// owner is deciding) but still runs its guard. The version goes up by one.
func Resolve(w Workflow, in Instance, branch string, caller address, expected uint, height int64) (Instance, error) {
	if caller != in.Owner {
		return in, ErrNotOwner
	}
	if !in.NeedsReview {
		return in, ErrNotInReview
	}
	if expected != in.Version {
		return in, wrapf(ErrVersionConflict, "have v%d, expected v%d", in.Version, expected)
	}
	if len(in.Log) >= MaxLogEvents {
		return in, ErrLogFull
	}
	to := in.State
	if branch != "" {
		t, ok := w.TransitionByName(branch)
		if !ok {
			return in, ErrUnknownTransition
		}
		if t.From != in.State {
			return in, ErrWrongState
		}
		if err := runGuard(w, in, t, caller, height); err != nil {
			return in, err
		}
		to = t.To
	}
	out := withEvent(in, Event{
		Kind:       KindResolve,
		Transition: branch,
		From:       in.State,
		To:         to,
		Caller:     caller,
		Version:    in.Version + 1,
		Height:     height,
	})
	out.State = to
	out.Version = in.Version + 1
	out.NeedsReview = false
	return out, nil
}

// runGuard calls t.Guard and turns both an error and a panic into ErrGuardRejected.
func runGuard(w Workflow, in Instance, t Transition, caller address, height int64) (err error) {
	if t.Guard == nil {
		return nil
	}
	defer func() {
		if r := recover(); r != nil {
			err = wrap(ErrGuardRejected, "guard panicked")
		}
	}()
	gerr := t.Guard(GuardInput{
		Workflow:   w.ID,
		Instance:   in.ID,
		Transition: t.Name,
		From:       t.From,
		To:         t.To,
		Caller:     caller,
		Version:    in.Version,
		Height:     height,
	})
	if gerr != nil {
		return wrapf(ErrGuardRejected, "%s", gerr.Error())
	}
	return nil
}

// withEvent returns a copy of in with ev appended. The log is copied first,
// so the old and new values never share a backing array.
func withEvent(in Instance, ev Event) Instance {
	out := in
	out.Log = make([]Event, 0, len(in.Log)+1)
	out.Log = append(out.Log, in.Log...)
	out.Log = append(out.Log, ev)
	out.Participants = append([]address{}, in.Participants...)
	return out
}

func isParticipant(in Instance, caller address) bool {
	for _, p := range in.Participants {
		if p == caller {
			return true
		}
	}
	return false
}

func (w Workflow) mustState(id string) State {
	s, _ := w.StateByID(id)
	return s
}

// checkID accepts 1..MaxIDLen characters from [a-z0-9_-].
func checkID(what, s string) error {
	if s == "" || len(s) > MaxIDLen {
		return invalid("%s id must be 1 to %d characters", what, MaxIDLen)
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok {
			return invalid("%s id %q: use a-z, 0-9, _ and - only", what, s)
		}
	}
	return nil
}

// checkLabel accepts 1..MaxLabelLen printable characters on one line.
func checkLabel(what, s string) error {
	if strings.TrimSpace(s) == "" || len(s) > MaxLabelLen {
		return invalid("%s must be 1 to %d characters", what, MaxLabelLen)
	}
	for _, c := range s {
		if c < 0x20 || c == 0x7f {
			return invalid("%s has a control character", what)
		}
	}
	return nil
}

func invalid(format string, args ...any) error {
	return wrapf(ErrInvalidWorkflow, format, args...)
}

// detailError adds a detail to one of the package errors and keeps it
// reachable through errors.Is.
type detailError struct {
	base   error
	detail string
}

func (e detailError) Error() string { return e.base.Error() + ": " + e.detail }

// Unwrap returns the package error this error is based on.
func (e detailError) Unwrap() error { return e.base }

func wrap(base error, detail string) error {
	return detailError{base: base, detail: detail}
}

func wrapf(base error, format string, args ...any) error {
	return detailError{base: base, detail: ufmt.Sprintf(format, args...)}
}
