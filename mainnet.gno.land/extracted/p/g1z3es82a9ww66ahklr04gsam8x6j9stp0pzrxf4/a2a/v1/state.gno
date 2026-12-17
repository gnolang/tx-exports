// Package a2a models A2A task states and their legal transitions.
package a2a

import "errors"

// State values are the exact a2a.proto TaskState names.
type State string

const (
	StateSubmitted     State = "TASK_STATE_SUBMITTED"
	StateWorking       State = "TASK_STATE_WORKING"
	StateCompleted     State = "TASK_STATE_COMPLETED"
	StateFailed        State = "TASK_STATE_FAILED"
	StateCanceled      State = "TASK_STATE_CANCELED"
	StateInputRequired State = "TASK_STATE_INPUT_REQUIRED"
	StateRejected      State = "TASK_STATE_REJECTED"
	StateAuthRequired  State = "TASK_STATE_AUTH_REQUIRED"
)

// transitions lists every legal move; absent keys (terminal or unknown states) have none.
var transitions = map[State][]State{
	StateSubmitted:     {StateWorking, StateInputRequired, StateAuthRequired, StateRejected, StateCanceled, StateFailed, StateCompleted},
	StateWorking:       {StateInputRequired, StateAuthRequired, StateCompleted, StateFailed, StateCanceled},
	StateInputRequired: {StateWorking, StateCompleted, StateFailed, StateCanceled, StateRejected},
	StateAuthRequired:  {StateWorking, StateFailed, StateCanceled, StateRejected},
}

// Terminal reports whether no further transition is possible.
func (s State) Terminal() bool {
	switch s {
	case StateCompleted, StateFailed, StateCanceled, StateRejected:
		return true
	}
	return false
}

// CanTransition reports whether from -> to is legal. Same-state moves are illegal.
func CanTransition(from, to State) bool {
	for _, t := range transitions[from] {
		if t == to {
			return true
		}
	}
	return false
}

// Transition returns an error naming both states when from -> to is illegal.
func Transition(from, to State) error {
	if !CanTransition(from, to) {
		return errors.New("invalid transition " + string(from) + " -> " + string(to))
	}
	return nil
}
