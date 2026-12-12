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
	Deadline                                      int64
	History                                       []Event
}
