package a2a

// Event is one history entry; At is unix seconds.
type Event struct {
	State State
	At    int64
	Note  string
}

// Task is one A2A task. Times are unix seconds. History[0] is the submit event.
type Task struct {
	ID, ContextID, Client, Provider, Skill        string
	State                                         State
	InputHash, InputURI                           string
	ArtifactHash, ArtifactURI, PaymentID, Message string
	Hold                                          string // Behalf hold key paying for the task; not in JSON
	Deadline                                      int64
	History                                       []Event
}

// Move applies a legal transition to t, recording note as status message and
// history entry; Store.Save persists it. On error t is unchanged.
func (t *Task) Move(to State, note string, now int64) error {
	if err := Transition(t.State, to); err != nil {
		return err
	}
	t.State, t.Message = to, note
	t.History = append(t.History, Event{State: to, At: now, Note: note})
	return nil
}
