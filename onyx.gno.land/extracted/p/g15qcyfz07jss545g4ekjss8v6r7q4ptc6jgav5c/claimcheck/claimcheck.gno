// Package claimcheck checks claims about long deterministic computations
// optimistically, instead of running them on chain. A poster claims that a
// Machine (any deterministic step function over states encoded as bytes),
// run Steps steps from a start state, ends in a final state, and commits to
// the state at every Every-th step (the checkpoints) by a Merkle root, with a
// bond. For Window blocks anyone may challenge one interval between two
// neighbouring checkpoints: the chain re-runs only that interval (at most
// Every steps) from the challenger's state, which must be the claim's own
// checkpoint (its Merkle path proves it), and compares the result with the
// claim's next checkpoint (also proved by its path). If they differ the claim
// is struck, the challenger is owed the bond, and every claim built on it
// (its descendants, by Parent) is void. If they agree the check is recorded.
// A claim nobody strikes within the window is final, and its poster may take
// the bond back.
//
// One wrong step anywhere makes some interval wrong: the claim's checkpoint 0
// is the start state and its last checkpoint the final state (Post checks
// both), so if the final state is not what the machine computes, there is a
// first checkpoint c+1 that differs from the true run while checkpoint c
// still agrees, and the true state at c re-run for one interval exposes it.
// Finding c takes a challenger one honest run off chain; the chain pays for
// Every steps, never for the whole run.
//
// The package holds no coins: a Book records bonds as numbers and Check and
// Release return who is owed what, for the realm that keeps the Book to pay.
package claimcheck

import (
	"encoding/hex"
	"strconv"
	"strings"
)

// Machine is a deterministic step function. Step returns the state after
// step i (counting from 0), given the state after i steps; it must depend on
// nothing but i and state. It may panic on a state no run can reach.
type Machine interface {
	Step(i int, state []byte) []byte
}

// Runner is an optional faster form of a Machine: Run(i, n, state) must
// return what n calls of Step, from step i on, return.
type Runner interface {
	Run(i, n int, state []byte) []byte
}

// Run runs m for n steps from step i: by Run when m is a Runner, else Step
// by Step.
func Run(m Machine, i, n int, state []byte) []byte {
	if r, ok := m.(Runner); ok {
		return r.Run(i, n, state)
	}
	for k := 0; k < n; k++ {
		state = m.Step(i+k, state)
	}
	return state
}

// Points is the number of checkpoints of a run of steps steps with one
// every every steps: steps 0, every, 2*every, ... and the last step.
func Points(steps, every int) int {
	return (steps+every-1)/every + 1
}

// At is the step of checkpoint c.
func At(c, steps, every int) int {
	if s := c * every; s < steps {
		return s
	}
	return steps
}

// The status of a claim.
const (
	Open   = "open"   // within its window, not struck
	Final  = "final"  // its window has passed and nothing struck it or a claim it is built on
	Struck = "struck" // a challenge showed one of its intervals wrong
	Void   = "void"   // built (by Parent) on a struck claim
)

// Claim is one posted claim.
type Claim struct {
	ID       int
	Topic    string // what the claim is about, in the poster's realm's words
	Note     string // the poster's note (a test claim says so here)
	Poster   address
	Bond     int64 // ugnot
	Posted   int64 // block
	Steps    int
	Every    int
	Points   int    // checkpoints: Points(Steps, Every)
	Start    []byte // sha256 of the start state
	Final    []byte // the final state
	Root     []byte // the Merkle root of the checkpoints
	Parent   int    // the claim this one starts from, -1 for none
	Children []int

	StruckAt   int64 // block; 0 while not struck
	Challenger address
	Interval   int // the interval shown wrong (from checkpoint Interval to Interval+1); -1
	VoidBy     int // the struck claim this one is built on; -1

	Checks    int   // challenges that found the interval right
	LastCheck int64 // block of the last of them
	Late      int   // challenges after the window that found an interval wrong (no strike)
	Released  int64 // block the bond went back to the poster; 0 before
}

// Book is a list of claims with the rules for posting them.
type Book struct {
	MinBond  int64 // ugnot
	Window   int64 // blocks a claim stays open
	MaxEvery int   // the most steps one challenge re-runs
	MaxPoint int   // the most checkpoints a claim may have
	claims   []*Claim
	topics   map[string]int // topic -> its latest claim
}

// NewBook returns an empty Book.
func NewBook(minBond, window int64, maxEvery, maxPoints int) *Book {
	if minBond < 0 || window < 1 || maxEvery < 1 || maxPoints < 2 {
		panic("claimcheck: bad book rules")
	}
	return &Book{MinBond: minBond, Window: window, MaxEvery: maxEvery, MaxPoint: maxPoints, topics: map[string]int{}}
}

// Post is what a poster claims.
type Post struct {
	Topic  string
	Note   string
	Poster address
	Bond   int64
	Height int64
	Start  []byte // the start state (the realm computes it; the poster cannot choose it)
	Final  []byte
	Steps  int
	Every  int
	Leaves [][]byte // Leaf(c, state at checkpoint c) for every checkpoint
	Parent int      // -1 for none
}

// Post records p and returns its id. It panics unless the bond is at least
// MinBond, the steps and interval are within the rules, there is one leaf per
// checkpoint, the first leaf is the start state's and the last the final
// state's, the parent (if any) exists and is neither struck nor void, and
// the topic's latest claim (if any) is struck or void.
func (b *Book) Post(p Post) int {
	if p.Bond < b.MinBond {
		panic("claimcheck: the bond is below " + strconv.FormatInt(b.MinBond, 10) + "ugnot")
	}
	if !word(p.Topic, 100) {
		panic("claimcheck: a topic is 1 to 100 of A-Z a-z 0-9 / . _ : -")
	}
	if !text(p.Note, 200) {
		panic("claimcheck: a note is at most 200 printable ASCII characters, without quotes or backslashes")
	}
	if p.Steps < 1 || p.Every < 1 || p.Every > b.MaxEvery {
		panic("claimcheck: steps must be at least 1 and the interval 1 to " + strconv.Itoa(b.MaxEvery))
	}
	n := Points(p.Steps, p.Every)
	if n > b.MaxPoint {
		panic("claimcheck: more than " + strconv.Itoa(b.MaxPoint) + " checkpoints")
	}
	if len(p.Leaves) != n {
		panic("claimcheck: " + strconv.Itoa(n) + " leaves expected, got " + strconv.Itoa(len(p.Leaves)))
	}
	for _, l := range p.Leaves {
		if len(l) != 32 {
			panic("claimcheck: a leaf is 32 bytes")
		}
	}
	if !equal(p.Leaves[0], Leaf(0, p.Start)) {
		panic("claimcheck: leaf 0 is not the start state")
	}
	if !equal(p.Leaves[n-1], Leaf(n-1, p.Final)) {
		panic("claimcheck: the last leaf is not the final state")
	}
	if p.Parent >= 0 {
		if p.Parent >= len(b.claims) {
			panic("claimcheck: no such parent")
		}
		if q := b.claims[p.Parent]; q.StruckAt != 0 || q.VoidBy >= 0 {
			panic("claimcheck: the parent is struck or void")
		}
	} else if p.Parent != -1 {
		panic("claimcheck: no such parent")
	}
	if last, ok := b.topics[p.Topic]; ok {
		if q := b.claims[last]; q.StruckAt == 0 && q.VoidBy < 0 {
			panic("claimcheck: topic " + p.Topic + " already has claim " + strconv.Itoa(last))
		}
	}
	start := hash(p.Start)
	c := &Claim{
		ID: len(b.claims), Topic: p.Topic, Note: p.Note, Poster: p.Poster, Bond: p.Bond, Posted: p.Height,
		Steps: p.Steps, Every: p.Every, Points: n, Start: start, Final: clone(p.Final), Root: Root(p.Leaves),
		Parent: p.Parent, Interval: -1, VoidBy: -1,
	}
	b.claims = append(b.claims, c)
	b.topics[p.Topic] = c.ID
	if p.Parent >= 0 {
		q := b.claims[p.Parent]
		q.Children = append(q.Children, c.ID)
	}
	return c.ID
}

// Verdict is the outcome of a Check.
type Verdict struct {
	Agreed bool    // the re-run reached the claim's next checkpoint
	Struck bool    // the claim was struck by this check
	Late   bool    // the interval was wrong but the claim was no longer open (no strike)
	Payout int64   // ugnot owed to To
	To     address // the challenger, on a strike
	Voided []int   // claims made void by the strike
}

// Check re-runs interval c of claim id (from checkpoint c to c+1) with m,
// from state, which must be the claim's checkpoint c (proof is its Merkle
// path), and compares the result with next, the claim's leaf c+1 (nextProof
// its path). It panics if either path is wrong. If the result differs and the
// claim is open (in its window and not struck; a void claim in its window can
// still be struck), the claim is struck: the bond is owed to who and every
// descendant is void. Otherwise the check is counted.
func (b *Book) Check(id, c int, state []byte, proof [][]byte, next []byte, nextProof [][]byte, m Machine, height int64, who address) Verdict {
	cl := b.get(id)
	if c < 0 || c+1 >= cl.Points {
		panic("claimcheck: interval " + strconv.Itoa(c) + " is not between two checkpoints of claim " + strconv.Itoa(id))
	}
	if !Verify(cl.Root, Leaf(c, state), c, cl.Points, proof) {
		panic("claimcheck: the state is not the claim's checkpoint " + strconv.Itoa(c))
	}
	if !Verify(cl.Root, next, c+1, cl.Points, nextProof) {
		panic("claimcheck: next is not the claim's checkpoint " + strconv.Itoa(c+1))
	}
	from, to := At(c, cl.Steps, cl.Every), At(c+1, cl.Steps, cl.Every)
	got := Run(m, from, to-from, clone(state))
	if equal(Leaf(c+1, got), next) {
		cl.Checks++
		cl.LastCheck = height
		return Verdict{Agreed: true}
	}
	if cl.StruckAt != 0 || height >= cl.Posted+b.Window {
		cl.Late++
		return Verdict{Late: true}
	}
	cl.StruckAt, cl.Challenger, cl.Interval = height, who, c
	v := Verdict{Struck: true, Payout: cl.Bond, To: who}
	v.Voided = b.void(cl, cl.ID, nil)
	return v
}

// void marks every descendant of cl void (by the struck claim s).
func (b *Book) void(cl *Claim, s int, out []int) []int {
	for _, k := range cl.Children {
		d := b.claims[k]
		if d.VoidBy < 0 && d.StruckAt == 0 {
			d.VoidBy = s
			out = append(out, k)
		}
		out = b.void(d, s, out)
	}
	return out
}

// Release marks claim id's bond as returned and returns its poster and
// bond. It panics while the claim is open, if it was struck, or if the bond
// went back already. A void claim's bond goes back too: nothing showed that
// claim itself wrong.
func (b *Book) Release(id int, height int64) (address, int64) {
	cl := b.get(id)
	if cl.StruckAt != 0 {
		panic("claimcheck: claim " + strconv.Itoa(id) + " was struck; its bond went to the challenger")
	}
	if height < cl.Posted+b.Window {
		panic("claimcheck: claim " + strconv.Itoa(id) + " is open until block " + strconv.FormatInt(cl.Posted+b.Window, 10))
	}
	if cl.Released != 0 {
		panic("claimcheck: claim " + strconv.Itoa(id) + "'s bond went back already")
	}
	cl.Released = height
	return cl.Poster, cl.Bond
}

// Status returns the claim's status at height.
func (b *Book) Status(id int, height int64) string {
	cl := b.get(id)
	switch {
	case cl.StruckAt != 0:
		return Struck
	case cl.VoidBy >= 0:
		return Void
	case height < cl.Posted+b.Window:
		return Open
	}
	return Final
}

// Len returns the number of claims.
func (b *Book) Len() int { return len(b.claims) }

// Get returns claim id (the Book's own copy: the caller must not change it).
func (b *Book) Get(id int) *Claim { return b.get(id) }

// Latest returns the id of the topic's latest claim, or -1.
func (b *Book) Latest(topic string) int {
	if k, ok := b.topics[topic]; ok {
		return k
	}
	return -1
}

// Settled returns the id of the topic's latest claim if it is final, else -1.
func (b *Book) Settled(topic string, height int64) int {
	k := b.Latest(topic)
	if k >= 0 && b.Status(k, height) == Final {
		return k
	}
	return -1
}

func (b *Book) get(id int) *Claim {
	if id < 0 || id >= len(b.claims) {
		panic("claimcheck: no claim " + strconv.Itoa(id))
	}
	return b.claims[id]
}

// JSON returns claim id as a JSON object, with its status at height.
func (b *Book) JSON(id int, height int64) string {
	c := b.get(id)
	s := "{\"id\":" + strconv.Itoa(c.ID) + ",\"topic\":\"" + c.Topic + "\",\"note\":\"" + c.Note + "\"" +
		",\"status\":\"" + b.Status(id, height) + "\",\"poster\":\"" + string(c.Poster) + "\",\"bond\":" + strconv.FormatInt(c.Bond, 10) +
		",\"posted\":" + strconv.FormatInt(c.Posted, 10) + ",\"until\":" + strconv.FormatInt(c.Posted+b.Window, 10) +
		",\"steps\":" + strconv.Itoa(c.Steps) + ",\"every\":" + strconv.Itoa(c.Every) + ",\"points\":" + strconv.Itoa(c.Points) +
		",\"start\":\"" + hex.EncodeToString(c.Start) + "\",\"root\":\"" + hex.EncodeToString(c.Root) + "\"" +
		",\"final\":\"" + hex.EncodeToString(c.Final) + "\",\"parent\":" + strconv.Itoa(c.Parent) +
		",\"struckAt\":" + strconv.FormatInt(c.StruckAt, 10) + ",\"challenger\":\"" + string(c.Challenger) + "\"" +
		",\"interval\":" + strconv.Itoa(c.Interval) + ",\"voidBy\":" + strconv.Itoa(c.VoidBy) +
		",\"checks\":" + strconv.Itoa(c.Checks) + ",\"lastCheck\":" + strconv.FormatInt(c.LastCheck, 10) +
		",\"late\":" + strconv.Itoa(c.Late) + ",\"released\":" + strconv.FormatInt(c.Released, 10) + ",\"children\":["
	for i, k := range c.Children {
		if i > 0 {
			s += ","
		}
		s += strconv.Itoa(k)
	}
	return s + "]}"
}

// Hexes parses a comma-separated list of hex strings (an empty string is an
// empty list).
func Hexes(s string) [][]byte {
	if s == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([][]byte, len(parts))
	for i, p := range parts {
		b, err := hex.DecodeString(p)
		if err != nil {
			panic("claimcheck: bad hex: " + err.Error())
		}
		out[i] = b
	}
	return out
}

func clone(b []byte) []byte { return append([]byte{}, b...) }

func word(s string, max int) bool {
	if len(s) == 0 || len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		ch := s[i]
		if !(ch >= 'a' && ch <= 'z' || ch >= 'A' && ch <= 'Z' || ch >= '0' && ch <= '9' || ch == '/' || ch == '.' || ch == '_' || ch == ':' || ch == '-') {
			return false
		}
	}
	return true
}

func text(s string, max int) bool {
	if len(s) > max {
		return false
	}
	for i := 0; i < len(s); i++ {
		if ch := s[i]; ch < 0x20 || ch > 0x7e || ch == '"' || ch == '\\' {
			return false
		}
	}
	return true
}
