package voting

import (
	"chain"
	"strconv"
)

func emitPollCreated(pollId uint64, authority address, end int64) {
	chain.Emit("PollCreated",
		"poll_id", strconv.FormatUint(pollId, 10),
		"authority", authority.String(),
		"end", strconv.FormatInt(end, 10),
	)
}

func emitCandidateAdded(pollId uint64, name string) {
	chain.Emit("CandidateAdded",
		"poll_id", strconv.FormatUint(pollId, 10),
		"name", name,
	)
}

func emitVoteCast(pollId uint64, candidate string, voter address) {
	chain.Emit("VoteCast",
		"poll_id", strconv.FormatUint(pollId, 10),
		"candidate", candidate,
		"voter", voter.String(),
	)
}
