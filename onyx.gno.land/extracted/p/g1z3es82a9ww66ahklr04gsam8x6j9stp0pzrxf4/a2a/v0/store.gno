package a2a

import (
	"errors"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Store keeps tasks by id and, separately, in insertion order so that
// explicit ids do not affect List ordering.
type Store struct {
	byID  *avl.Tree // id -> *Task
	order *avl.Tree // seqid -> id
	seq   seqid.ID
	gen   seqid.ID
}

func NewStore() *Store {
	return &Store{byID: avl.NewTree(), order: avl.NewTree()}
}

// Submit stores a new task in TASK_STATE_SUBMITTED. Empty id generates t-<n>,
// skipping ids already taken; an explicit duplicate id is an error.
func (s *Store) Submit(id, client, provider, skill, contextID, inputHash, inputURI string, deadline, now int64) (*Task, error) {
	if id == "" {
		for {
			id = "t-" + strconv.FormatUint(uint64(s.gen.Next()), 10)
			if !s.byID.Has(id) {
				break
			}
		}
	} else if s.byID.Has(id) {
		return nil, errors.New("duplicate task id " + id)
	}
	t := &Task{
		ID: id, ContextID: contextID, Client: client, Provider: provider, Skill: skill,
		State: StateSubmitted, InputHash: inputHash, InputURI: inputURI, Deadline: deadline,
		History: []Event{{State: StateSubmitted, At: now}},
	}
	s.byID.Set(id, t)
	s.order.Set(s.seq.Next().String(), id)
	return t.clone(), nil
}

// Get returns a copy; mutating it never affects the store.
func (s *Store) Get(id string) (*Task, bool) {
	t, ok := s.get(id)
	if !ok {
		return nil, false
	}
	return t.clone(), true
}

func (s *Store) get(id string) (*Task, bool) {
	t, ok := s.byID.Get(id).(*Task)
	return t, ok
}

func (t *Task) clone() *Task {
	c := *t
	c.History = append([]Event(nil), t.History...)
	return &c
}

// Move applies a legal transition, records the note as status message and
// history entry. On error the task is unchanged.
func (s *Store) Move(id string, to State, note string, now int64) error {
	t, ok := s.get(id)
	if !ok {
		return errors.New("task not found: " + id)
	}
	if err := Transition(t.State, to); err != nil {
		return err
	}
	t.State = to
	t.Message = note
	t.History = append(t.History, Event{State: to, At: now, Note: note})
	return nil
}

// SetArtifact fails once the task is terminal.
func (s *Store) SetArtifact(id, hash, uri string) error {
	t, ok := s.get(id)
	if !ok {
		return errors.New("task not found: " + id)
	}
	if t.State.Terminal() {
		return errors.New("task is terminal: " + id)
	}
	t.ArtifactHash = hash
	t.ArtifactURI = uri
	return nil
}

func (s *Store) SetPayment(id, paymentID string) error {
	t, ok := s.get(id)
	if !ok {
		return errors.New("task not found: " + id)
	}
	t.PaymentID = paymentID
	return nil
}

// List returns copies up to limit tasks in insertion order starting at offset.
func (s *Store) List(offset, limit int) []*Task {
	out := []*Task{}
	if offset < 0 || limit <= 0 {
		return out
	}
	s.order.IterateByOffset(offset, limit, func(_ string, v any) bool {
		if t, ok := s.get(v.(string)); ok {
			out = append(out, t.clone())
		}
		return false
	})
	return out
}
