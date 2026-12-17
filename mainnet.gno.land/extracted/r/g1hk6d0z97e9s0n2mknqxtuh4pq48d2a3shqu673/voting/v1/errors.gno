package voting

import "gno.land/p/g1hk6d0z97e9s0n2mknqxtuh4pq48d2a3shqu673/togokit/v0"

var (
	// From the IDL.
	ErrPollNotActive = togokit.NewError(6000, "PollNotActive", "Poll is not active")

	// Added during the port.
	ErrAlreadyVoted = togokit.NewError(6001, "AlreadyVoted", "This address already voted in this poll")
)
