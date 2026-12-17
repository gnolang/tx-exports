// Package voting runs on-chain polls: anyone opens a poll, its creator adds
// candidates, and each address votes once while the poll is open.
//
// Ported with TOGO from the Anchor program in examples/voting-anchor.
package voting

import (
	"chain/runtime"
	"time"

	"gno.land/p/g1hk6d0z97e9s0n2mknqxtuh4pq48d2a3shqu673/togokit/v0"
)

// togoUnfinished is true in freshly generated realms and makes Render show a
// warning. Set it to false once every instruction has its logic.
const togoUnfinished = false

// Limits added during the port. They bound the storage one call can use.
const (
	maxDescription = 280
	maxName        = 64
	maxTime        = 253402300799 // 9999-12-31T23:59:59Z, so dates always print
)

// Poll is the Anchor account "Poll", stored under ["poll", poll_id].
type Poll struct {
	Id             uint64
	Description    string
	Start          int64 // unix seconds
	End            int64 // unix seconds
	CandidateCount uint64
	Authority      address
}

// Candidate is the Anchor account "Candidate", stored under [poll_id, name].
type Candidate struct {
	PollId uint64
	Name   string
	Votes  uint64
}

// VoteReceipt records that an address voted, under ["vote", poll_id, voter].
// Added during the port: one vote per address.
type VoteReceipt struct {
	PollId    uint64
	Voter     address
	Candidate string
	Height    int64
}

// One store per account type. They stay unexported: a *togokit.Store gives
// write access to whoever holds it.
var (
	polls      = togokit.NewStore()
	candidates = togokit.NewStore()
	receipts   = togokit.NewStore()
)

// InitializePoll opens a poll that accepts votes from start to end, both
// included, in unix seconds. The caller becomes the poll's authority.
func InitializePoll(cur realm, pollId uint64, description string, start int64, end int64) {
	// togo: instruction "initialize_poll"
	authority := togokit.Caller(0, cur)
	if description == "" {
		panic(togokit.ErrInvalidArg.With("description: must not be empty"))
	}
	togokit.RequireMaxLen(description, maxDescription, "description")
	if end <= start {
		panic(togokit.ErrInvalidArg.With("end: must be after start"))
	}
	if start < 0 || end > maxTime {
		panic(togokit.ErrInvalidArg.With("start, end: must be unix seconds before year 10000"))
	}

	pollKey := togokit.Seeds("poll", pollId)
	polls.MustNotExist(pollKey) // init

	polls.Set(pollKey, &Poll{
		Id:          pollId,
		Description: description,
		Start:       start,
		End:         end,
		Authority:   authority,
	})
	emitPollCreated(pollId, authority, end)
}

// AddCandidate adds a candidate to a poll. Only the poll's authority may call
// it, and only until the poll ends.
func AddCandidate(cur realm, pollId uint64, name string) {
	// togo: instruction "add_candidate"
	authority := togokit.Caller(0, cur)
	if name == "" {
		panic(togokit.ErrInvalidArg.With("name: must not be empty"))
	}
	togokit.RequireMaxLen(name, maxName, "name")

	pollKey := togokit.Seeds("poll", pollId)
	candidateKey := togokit.Seeds(pollId, name)
	poll := polls.MustGet(pollKey).(*Poll)
	togokit.RequireEq(string(poll.Authority), string(authority), "has_one: authority")
	candidates.MustNotExist(candidateKey) // init
	if time.Now().Unix() > poll.End {
		panic(ErrPollNotActive)
	}

	poll.CandidateCount = togokit.AddU64(poll.CandidateCount, 1)
	polls.Set(pollKey, poll)
	candidates.Set(candidateKey, &Candidate{PollId: pollId, Name: name})
	emitCandidateAdded(pollId, name)
}

// Vote casts the caller's single vote in an open poll.
func Vote(cur realm, pollId uint64, candidate string) {
	// togo: instruction "vote"
	voter := togokit.Caller(0, cur)

	pollKey := togokit.Seeds("poll", pollId)
	candidateKey := togokit.Seeds(pollId, candidate)
	receiptKey := togokit.Seeds("vote", pollId, voter)
	poll := polls.MustGet(pollKey).(*Poll)
	candidateAccount := candidates.MustGet(candidateKey).(*Candidate)
	if !poll.isOpen() {
		panic(ErrPollNotActive)
	}
	if receipts.Has(receiptKey) {
		panic(ErrAlreadyVoted)
	}

	candidateAccount.Votes = togokit.AddU64(candidateAccount.Votes, 1)
	candidates.Set(candidateKey, candidateAccount)
	receipts.Set(receiptKey, &VoteReceipt{
		PollId:    pollId,
		Voter:     voter,
		Candidate: candidate,
		Height:    runtime.ChainHeight(),
	})
	emitVoteCast(pollId, candidate, voter)
}

func (p *Poll) isOpen() bool {
	now := time.Now().Unix()
	return now >= p.Start && now <= p.End
}
