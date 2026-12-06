package roundtab

import (
	"errors"
)

var (
	errNoParticipants      = errors.New("add at least one participant")
	errBadParticipant      = errors.New("invalid participant address")
	errUnknownParticipant  = errors.New("participant is not a member of this tab")
	errDuplicateParticipant = errors.New("participant listed twice")
	errBadAmount           = errors.New("amount must look like 12 or 12.34")
	errAmountTooLarge      = errors.New("amount is too large")
)
