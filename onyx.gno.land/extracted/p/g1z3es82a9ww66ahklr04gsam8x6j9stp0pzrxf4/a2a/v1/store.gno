package a2a

import (
	"errors"
	"strconv"

	"gno.land/p/nt/seqid/v0"
)

const (
	// nBuckets spreads tasks over that many maps: a map is stored as one
	// object, so a write re-encodes its whole bucket and its gas grows
	// linearly with the tasks in it. Submit is open to anyone: ~15-25k tasks
	// push a provider's later writes to a task (MarkPaid, Complete) past 30M
	// gas. Each empty bucket adds ~370 bytes to the deploy deposit of every
	// realm holding a Store.
	nBuckets = 16
	// RecentCap is how many of the newest tasks Recent and List can return.
	RecentCap = 16
)

// Store keeps each task as one packed string in a map bucket, not as a struct
// or avl entry: storage deposit is charged per encoded byte, and every object
// or avl node adds hundreds. recent keeps the newest ids in insertion order, so
// explicit ids do not affect ordering.
type Store struct {
	buckets [nBuckets]map[string]string // id -> packed task
	recent  [RecentCap]string           // slot n%RecentCap is next
	n       int
	gen     seqid.ID
	// provider and skill of the first task; records equal to them omit them.
	provider, skill string
}

// NewStore creates every bucket, so whoever deploys the realm pays for them
// rather than its first tasks.
func NewStore() *Store {
	s := &Store{}
	for i := range s.buckets {
		s.buckets[i] = map[string]string{}
	}
	return s
}

func bucket(id string) int {
	h := uint32(2166136261)
	for i := 0; i < len(id); i++ {
		h = (h ^ uint32(id[i])) * 16777619
	}
	return int(h % nBuckets)
}

func (s *Store) has(id string) bool {
	_, ok := s.buckets[bucket(id)][id]
	return ok
}

// Submit stores a new task in TASK_STATE_SUBMITTED. Empty id generates t-<n>,
// skipping ids already taken; an explicit duplicate id is an error.
func (s *Store) Submit(id, client, provider, skill, contextID, inputHash, inputURI string, deadline, now int64) (*Task, error) {
	if id == "" {
		for {
			id = "t-" + strconv.FormatUint(uint64(s.gen.Next()), 10)
			if !s.has(id) {
				break
			}
		}
	} else if s.has(id) {
		return nil, errors.New("duplicate task id " + id)
	}
	if s.n == 0 {
		s.provider, s.skill = provider, skill
	}
	t := &Task{
		ID: id, ContextID: contextID, Client: client, Provider: provider, Skill: skill,
		State: StateSubmitted, InputHash: inputHash, InputURI: inputURI, Deadline: deadline,
		History: []Event{{State: StateSubmitted, At: now}},
	}
	s.put(t)
	s.recent[s.n%RecentCap] = id
	s.n++
	return t, nil
}

// Get returns a decoded copy; mutating it never affects the store.
func (s *Store) Get(id string) (*Task, bool) {
	rec, ok := s.buckets[bucket(id)][id]
	if !ok {
		return nil, false
	}
	return s.decode(id, rec), true
}

func (s *Store) put(t *Task) {
	s.buckets[bucket(t.ID)][t.ID] = s.encode(t)
}

// Move applies a legal transition, records the note as status message and
// history entry. On error the task is unchanged.
func (s *Store) Move(id string, to State, note string, now int64) error {
	t, ok := s.Get(id)
	if !ok {
		return errors.New("task not found: " + id)
	}
	if err := t.Move(to, note, now); err != nil {
		return err
	}
	s.put(t)
	return nil
}

// Save writes back a task returned by Get and changed with its methods or
// fields; it cannot create a task.
func (s *Store) Save(t *Task) error {
	if !s.has(t.ID) {
		return errors.New("task not found: " + t.ID)
	}
	s.put(t)
	return nil
}

// SetArtifact fails once the task is terminal.
func (s *Store) SetArtifact(id, hash, uri string) error {
	t, ok := s.Get(id)
	if !ok {
		return errors.New("task not found: " + id)
	}
	if t.State.Terminal() {
		return errors.New("task is terminal: " + id)
	}
	t.ArtifactHash = hash
	t.ArtifactURI = uri
	s.put(t)
	return nil
}

// SetPayment records the payment id and the Behalf hold key paying for the task.
func (s *Store) SetPayment(id, paymentID, hold string) error {
	t, ok := s.Get(id)
	if !ok {
		return errors.New("task not found: " + id)
	}
	t.PaymentID = paymentID
	t.Hold = hold
	s.put(t)
	return nil
}

// List returns copies of up to limit tasks in insertion order starting at
// offset, within the newest RecentCap tasks only: older tasks are never
// listed, though Get still finds them.
func (s *Store) List(offset, limit int) []*Task {
	out := []*Task{}
	first := s.n - RecentCap
	if first < 0 {
		first = 0
	}
	for i := first + offset; offset >= 0 && i < s.n && len(out) < limit; i++ {
		if t, ok := s.Get(s.recent[i%RecentCap]); ok {
			out = append(out, t)
		}
	}
	return out
}

// Recent returns copies of up to limit tasks, newest first.
func (s *Store) Recent(limit int) []*Task {
	out := []*Task{}
	for i := s.n - 1; i >= 0 && i >= s.n-RecentCap && len(out) < limit; i-- {
		if t, ok := s.Get(s.recent[i%RecentCap]); ok {
			out = append(out, t)
		}
	}
	return out
}

// Size is the number of tasks stored.
func (s *Store) Size() int { return s.n }

// Record layout: contextID, client, provider, skill, inputHash, inputURI,
// artifactHash, artifactURI, paymentID, hold, deadline, then state code, time
// and note per history entry. State and Message are the last entry's. Fields
// are binary (big-endian lengths and ints): strconv and strings.Split cost
// tens to hundreds of thousands of gas per call.
var stateCodes = []State{
	StateSubmitted, StateWorking, StateCompleted, StateFailed,
	StateCanceled, StateInputRequired, StateRejected, StateAuthRequired,
}

func stateCode(st State) byte {
	for i, c := range stateCodes {
		if c == st {
			return byte(i)
		}
	}
	panic("a2a: unknown state " + string(st))
}

func (s *Store) encode(t *Task) string {
	var w packer
	w.add(t.ContextID)
	w.add(t.Client)
	w.addOr(t.Provider, s.provider)
	w.addOr(t.Skill, s.skill)
	w.add(t.InputHash)
	w.add(t.InputURI)
	w.add(t.ArtifactHash)
	w.add(t.ArtifactURI)
	w.add(t.PaymentID)
	w.add(t.Hold)
	w.addInt(t.Deadline)
	for _, e := range t.History {
		w.s += string([]byte{stateCode(e.State)})
		w.addInt(e.At)
		w.add(e.Note)
	}
	return w.s
}

func (s *Store) decode(id, rec string) *Task {
	r := &reader{s: rec}
	t := &Task{
		ID: id, ContextID: r.str(""), Client: r.str(""), Provider: r.str(s.provider), Skill: r.str(s.skill),
		InputHash: r.str(""), InputURI: r.str(""), ArtifactHash: r.str(""), ArtifactURI: r.str(""),
		PaymentID: r.str(""), Hold: r.str(""), Deadline: r.int(),
	}
	for r.i < len(rec) {
		c := rec[r.i]
		r.i++
		at := r.int()
		t.History = append(t.History, Event{State: stateCodes[c], At: at, Note: r.str("")})
	}
	last := t.History[len(t.History)-1]
	t.State, t.Message = last.State, last.Note
	return t
}

// absent marks a field equal to its default.
const absent = 0xffff

// packer appends fields as a 2-byte length and the bytes, or absent; ints as
// 8 bytes.
type packer struct{ s string }

func (w *packer) add(f string) {
	if len(f) >= absent {
		panic("a2a: field too long")
	}
	w.s += string([]byte{byte(len(f) >> 8), byte(len(f))}) + f
}

func (w *packer) addOr(f, def string) {
	if f == def {
		w.s += "\xff\xff"
		return
	}
	w.add(f)
}

func (w *packer) addInt(n int64) {
	u := uint64(n)
	w.s += string([]byte{byte(u >> 56), byte(u >> 48), byte(u >> 40), byte(u >> 32), byte(u >> 24), byte(u >> 16), byte(u >> 8), byte(u)})
}

type reader struct {
	s string
	i int
}

func (r *reader) str(def string) string {
	n := int(r.s[r.i])<<8 | int(r.s[r.i+1])
	r.i += 2
	if n == absent {
		return def
	}
	f := r.s[r.i : r.i+n]
	r.i += n
	return f
}

func (r *reader) int() int64 {
	b := r.s[r.i : r.i+8]
	r.i += 8
	return int64(uint64(b[0])<<56 | uint64(b[1])<<48 | uint64(b[2])<<40 | uint64(b[3])<<32 |
		uint64(b[4])<<24 | uint64(b[5])<<16 | uint64(b[6])<<8 | uint64(b[7]))
}
