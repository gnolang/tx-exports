// Package rules is the shared, readable evaluator for Stiles rulebooks.
//
// A RuleSet is declarative data (points per action, cooldowns, unique
// nonces, a per-actor cap). Engines should score through Score so they
// cannot drift from the published rules; Replay recomputes a ledger from
// the rules to prove that they didn't.
package rules

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxActions   = 16
	MaxPoints    = 10_000
	MaxKindLen   = 16
	MaxCooldown  = 1_000_000_000
	MaxUserCap   = 1_000_000_000
	reservedKind = "cap"
)

var (
	ErrUnknownKind    = errors.New("unknown action kind")
	ErrCooldown       = errors.New("cooldown not elapsed")
	ErrDuplicateNonce = errors.New("duplicate nonce")
)

// ActionRule scores one kind of action.
type ActionRule struct {
	Kind        string // [a-z]{1,16}
	Points      int64  // 0..10_000
	Cooldown    int64  // blocks between same-kind actions per actor; 0 = none
	UniqueNonce bool   // each (actor, kind, nonce) scores at most once
}

// RuleSet is one version of a realm's rulebook.
type RuleSet struct {
	Version int          // assigned by r/stiles, never by the caller; Parse leaves it 0
	Actions []ActionRule // sorted by Kind, at most MaxActions
	UserCap int64        // max lifetime points per actor; 0 = none
}

// ActionRecord is one accepted action as an engine logged it.
type ActionRecord struct {
	Seq         int64
	Actor       address
	Kind        string
	Nonce       string
	Height      int64
	RuleVersion int
	Points      int64 // what the engine awarded
}

// ActorScore is an actor's total points.
type ActorScore struct {
	Actor  address
	Points int64
}

// Mismatch is a record whose points can't be reproduced from the rules.
type Mismatch struct {
	Seq    int64
	Actor  address
	Want   int64
	Got    int64
	Reason string
}

// String renders a mismatch on one line, for traces.
func (m Mismatch) String() string {
	return "seq " + strconv.FormatInt(m.Seq, 10) + " " + m.Actor.String() +
		": want " + strconv.FormatInt(m.Want, 10) + ", got " + strconv.FormatInt(m.Got, 10) +
		" (" + m.Reason + ")"
}

// Parse reads the rules text format:
//
//	checkin=10/cd100; quest=50/unique; cap=1000
//
// Entries are separated by ';'. An action is kind=points with optional
// /cdN (cooldown in blocks) and /unique flags; cap=N sets the per-actor cap.
func Parse(text string) (RuleSet, error) {
	var rs RuleSet
	seenCap := false
	for i, raw := range strings.Split(text, ";") {
		entry := strings.TrimSpace(raw)
		if entry == "" {
			return RuleSet{}, entryErr(i, "empty entry")
		}
		eq := strings.Index(entry, "=")
		if eq <= 0 {
			return RuleSet{}, entryErr(i, "expected name=value")
		}
		name := strings.TrimSpace(entry[:eq])
		value := strings.TrimSpace(entry[eq+1:])
		if name == reservedKind {
			if seenCap {
				return RuleSet{}, entryErr(i, "cap set twice")
			}
			n, err := parseInt(value, 1, MaxUserCap)
			if err != nil {
				return RuleSet{}, entryErr(i, "cap: "+err.Error())
			}
			rs.UserCap = n
			seenCap = true
			continue
		}
		if !validKind(name) {
			return RuleSet{}, entryErr(i, "kind must be 1-16 lowercase letters")
		}
		if findIndex(rs.Actions, name) >= 0 {
			return RuleSet{}, entryErr(i, "kind "+name+" set twice")
		}
		r, err := parseAction(name, value)
		if err != nil {
			return RuleSet{}, entryErr(i, name+": "+err.Error())
		}
		rs.Actions = insertSorted(rs.Actions, r)
		if len(rs.Actions) > MaxActions {
			return RuleSet{}, entryErr(i, "more than 16 actions")
		}
	}
	if len(rs.Actions) == 0 {
		return RuleSet{}, errors.New("rules: at least one action is required")
	}
	return rs, nil
}

// Encode returns the canonical text form. Parse(rs.Encode()) == rs, except Version.
func (rs RuleSet) Encode() string {
	parts := make([]string, 0, len(rs.Actions)+1)
	for _, a := range rs.Actions {
		s := a.Kind + "=" + strconv.FormatInt(a.Points, 10)
		if a.Cooldown > 0 {
			s += "/cd" + strconv.FormatInt(a.Cooldown, 10)
		}
		if a.UniqueNonce {
			s += "/unique"
		}
		parts = append(parts, s)
	}
	if rs.UserCap > 0 {
		parts = append(parts, "cap="+strconv.FormatInt(rs.UserCap, 10))
	}
	return strings.Join(parts, "; ")
}

// Find returns the rule for kind.
func (rs RuleSet) Find(kind string) (ActionRule, bool) {
	i := findIndex(rs.Actions, kind)
	if i < 0 {
		return ActionRule{}, false
	}
	return rs.Actions[i], true
}

// Copy returns a deep copy, so callers never share the Actions slice.
func (rs RuleSet) Copy() RuleSet {
	out := rs
	out.Actions = make([]ActionRule, len(rs.Actions))
	copy(out.Actions, rs.Actions)
	return out
}

// Score returns the points action a earns under rs, given the actions
// accepted before it (prior). A cap clamps the award rather than failing.
//
// Score reads the whole history, so its cost grows with it: it is the
// readable reference definition. Engines and replays use a Tally, which gives
// the same answer in logarithmic time per action.
func Score(rs RuleSet, prior []ActionRecord, a ActionRecord) (int64, error) {
	r, ok := rs.Find(a.Kind)
	if !ok {
		return 0, ErrUnknownKind
	}
	var earned int64
	lastAt, hasLast := int64(0), false // explicit "no earlier action", never height 0
	for _, p := range prior {
		if p.Actor != a.Actor {
			continue
		}
		earned += p.Points
		if p.Kind != a.Kind {
			continue
		}
		if r.UniqueNonce && p.Nonce == a.Nonce {
			return 0, ErrDuplicateNonce
		}
		if !hasLast || p.Height > lastAt {
			lastAt, hasLast = p.Height, true
		}
	}
	if r.Cooldown > 0 && hasLast && a.Height-lastAt < r.Cooldown {
		return 0, ErrCooldown
	}
	pts := r.Points
	if rs.UserCap > 0 {
		left := rs.UserCap - earned
		if left < 0 {
			left = 0
		}
		if pts > left {
			pts = left
		}
	}
	return pts, nil
}

// Tally is what Score needs to know about the records accepted so far, kept
// up to date one record at a time: each actor's points, the last height of
// each (actor, kind), and every (actor, kind, nonce) used. Score and Add cost
// O(log n), so scoring does not slow down as a ledger grows.
//
// A Tally can be forked: the fork reads through to its parent and keeps its
// own changes, so a stored tally can be extended read-only (AuditLive) without
// copying or modifying it.
type Tally struct {
	parent *Tally
	earned avl.Tree // actor -> int64 points
	last   avl.Tree // actor|kind -> int64 height
	nonces avl.Tree // actor|kind|nonce -> true
	n      int64    // records added, including the parent's
}

// NewTally returns an empty tally.
func NewTally() *Tally { return &Tally{} }

// Fork returns a tally that starts equal to t; adding to it leaves t unchanged.
func (t *Tally) Fork() *Tally { return &Tally{parent: t, n: t.n} }

// Len is the number of records added.
func (t *Tally) Len() int64 { return t.n }

// Earned is the actor's points so far.
func (t *Tally) Earned(actor address) int64 {
	for x := t; x != nil; x = x.parent {
		if v := x.earned.Get(actor.String()); v != nil {
			return v.(int64)
		}
	}
	return 0
}

func (t *Tally) lastAt(actor address, kind string) (int64, bool) {
	k := actor.String() + "|" + kind
	for x := t; x != nil; x = x.parent {
		if v := x.last.Get(k); v != nil {
			return v.(int64), true
		}
	}
	return 0, false
}

func (t *Tally) usedNonce(actor address, kind, nonce string) bool {
	k := actor.String() + "|" + kind + "|" + nonce
	for x := t; x != nil; x = x.parent {
		if x.nonces.Has(k) {
			return true
		}
	}
	return false
}

// Score is Score(rs, prior, a) where prior is every record added so far.
func (t *Tally) Score(rs RuleSet, a ActionRecord) (int64, error) {
	r, ok := rs.Find(a.Kind)
	if !ok {
		return 0, ErrUnknownKind
	}
	if r.UniqueNonce && t.usedNonce(a.Actor, a.Kind, a.Nonce) {
		return 0, ErrDuplicateNonce
	}
	if last, ok := t.lastAt(a.Actor, a.Kind); ok && r.Cooldown > 0 && a.Height-last < r.Cooldown {
		return 0, ErrCooldown
	}
	pts := r.Points
	if rs.UserCap > 0 {
		left := rs.UserCap - t.Earned(a.Actor)
		if left < 0 {
			left = 0
		}
		if pts > left {
			pts = left
		}
	}
	return pts, nil
}

// Totals is every actor's points so far, sorted by address string: the same
// list as Totals(log) for the records added.
func (t *Tally) Totals() []ActorScore {
	var levels []*Tally
	for x := t; x != nil; x = x.parent {
		levels = append(levels, x)
	}
	var merged avl.Tree
	for i := len(levels) - 1; i >= 0; i-- { // a child's value overrides its parent's
		levels[i].earned.Iterate("", "", func(k string, v any) bool {
			merged.Set(k, v)
			return false
		})
	}
	out := make([]ActorScore, 0, merged.Size())
	merged.Iterate("", "", func(k string, v any) bool {
		out = append(out, ActorScore{Actor: address(k), Points: v.(int64)})
		return false
	})
	return out
}

// Add records rec as accepted, with the points it was logged with.
func (t *Tally) Add(rec ActionRecord) {
	t.earned.Set(rec.Actor.String(), t.Earned(rec.Actor)+rec.Points)
	k := rec.Actor.String() + "|" + rec.Kind
	if last, ok := t.lastAt(rec.Actor, rec.Kind); !ok || rec.Height > last {
		t.last.Set(k, rec.Height)
	}
	t.nonces.Set(k+"|"+rec.Nonce, true)
	t.n++
}

// Check scores rec against the tally, under the rule version it claims, then
// adds it as logged. It returns the mismatch, if its points differ.
func (t *Tally) Check(rec ActionRecord, lookup func(version int) (RuleSet, bool)) (Mismatch, bool) {
	defer t.Add(rec) // later records are judged against the log as written
	rs, ok := lookup(rec.RuleVersion)
	if !ok {
		return Mismatch{Seq: rec.Seq, Actor: rec.Actor, Got: rec.Points,
			Reason: "unknown rule version " + strconv.Itoa(rec.RuleVersion)}, true
	}
	want, err := t.Score(rs, rec)
	reason := "points differ"
	if err != nil {
		want, reason = 0, err.Error()
	}
	if want != rec.Points {
		return Mismatch{Seq: rec.Seq, Actor: rec.Actor, Want: want, Got: rec.Points, Reason: reason}, true
	}
	return Mismatch{}, false
}

// Replay recomputes each record under the rule version it claims, against
// the records before it as logged, and reports every record whose points
// differ. A record the rules would reject has Want 0. O(n log n).
func Replay(log []ActionRecord, lookup func(version int) (RuleSet, bool)) []Mismatch {
	var out []Mismatch
	t := NewTally()
	for _, rec := range log {
		if m, bad := t.Check(rec, lookup); bad {
			out = append(out, m)
		}
	}
	return out
}

// Totals sums points per actor, sorted by address string.
func Totals(log []ActionRecord) []ActorScore {
	var sums avl.Tree
	for _, rec := range log {
		k := rec.Actor.String()
		var sum int64
		if v := sums.Get(k); v != nil {
			sum = v.(int64)
		}
		sums.Set(k, sum+rec.Points)
	}
	out := make([]ActorScore, 0, sums.Size())
	sums.Iterate("", "", func(k string, v any) bool {
		out = append(out, ActorScore{Actor: address(k), Points: v.(int64)})
		return false
	})
	return out
}

// SortScores sorts scores by address string, in place.
func SortScores(s []ActorScore) {
	for i := 1; i < len(s); i++ {
		for j := i; j > 0 && s[j].Actor.String() < s[j-1].Actor.String(); j-- {
			s[j], s[j-1] = s[j-1], s[j]
		}
	}
}

// EqualScores reports whether two sorted score lists are identical.
func EqualScores(a, b []ActorScore) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// Diff lists every changed field from a to b, e.g. "quest.points 50 -> 40".
func Diff(a, b RuleSet) []string {
	var out []string
	kinds := unionKinds(a.Actions, b.Actions)
	for _, k := range kinds {
		ra, inA := a.Find(k)
		rb, inB := b.Find(k)
		switch {
		case !inA:
			out = append(out, k+" added")
		case !inB:
			out = append(out, k+" removed")
		default:
			if ra.Points != rb.Points {
				out = append(out, k+".points "+itoa(ra.Points)+" -> "+itoa(rb.Points))
			}
			if ra.Cooldown != rb.Cooldown {
				out = append(out, k+".cooldown "+itoa(ra.Cooldown)+" -> "+itoa(rb.Cooldown))
			}
			if ra.UniqueNonce != rb.UniqueNonce {
				out = append(out, k+".unique "+strconv.FormatBool(ra.UniqueNonce)+" -> "+strconv.FormatBool(rb.UniqueNonce))
			}
		}
	}
	if a.UserCap != b.UserCap {
		out = append(out, "cap "+itoa(a.UserCap)+" -> "+itoa(b.UserCap))
	}
	return out
}

func parseAction(kind, value string) (ActionRule, error) {
	fields := strings.Split(value, "/")
	pts, err := parseInt(strings.TrimSpace(fields[0]), 0, MaxPoints)
	if err != nil {
		return ActionRule{}, errors.New("points: " + err.Error())
	}
	r := ActionRule{Kind: kind, Points: pts}
	for _, f := range fields[1:] {
		f = strings.TrimSpace(f)
		switch {
		case f == "unique":
			if r.UniqueNonce {
				return ActionRule{}, errors.New("unique set twice")
			}
			r.UniqueNonce = true
		case strings.HasPrefix(f, "cd"):
			if r.Cooldown > 0 {
				return ActionRule{}, errors.New("cooldown set twice")
			}
			cd, err := parseInt(f[2:], 1, MaxCooldown)
			if err != nil {
				return ActionRule{}, errors.New("cooldown: " + err.Error())
			}
			r.Cooldown = cd
		default:
			return ActionRule{}, errors.New("unknown flag " + f)
		}
	}
	return r, nil
}

func parseInt(s string, min, max int64) (int64, error) {
	if s == "" {
		return 0, errors.New("missing number")
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return 0, errors.New("not a number: " + s)
		}
	}
	if len(s) > 1 && s[0] == '0' {
		return 0, errors.New("leading zero: " + s)
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < min || n > max {
		return 0, errors.New("out of range " + itoa(min) + ".." + itoa(max) + ": " + s)
	}
	return n, nil
}

func validKind(s string) bool {
	if len(s) == 0 || len(s) > MaxKindLen {
		return false
	}
	for _, c := range s {
		if c < 'a' || c > 'z' {
			return false
		}
	}
	return true
}

func findIndex(actions []ActionRule, kind string) int {
	for i, a := range actions {
		if a.Kind == kind {
			return i
		}
	}
	return -1
}

func insertSorted(actions []ActionRule, r ActionRule) []ActionRule {
	actions = append(actions, r)
	for j := len(actions) - 1; j > 0 && actions[j].Kind < actions[j-1].Kind; j-- {
		actions[j], actions[j-1] = actions[j-1], actions[j]
	}
	return actions
}

func unionKinds(a, b []ActionRule) []string {
	var out []string
	add := func(k string) {
		for _, x := range out {
			if x == k {
				return
			}
		}
		out = append(out, k)
		for j := len(out) - 1; j > 0 && out[j] < out[j-1]; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	for _, r := range a {
		add(r.Kind)
	}
	for _, r := range b {
		add(r.Kind)
	}
	return out
}

func entryErr(i int, msg string) error {
	return errors.New("rules: entry " + strconv.Itoa(i+1) + ": " + msg)
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }
