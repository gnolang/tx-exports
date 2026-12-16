// Package council implements an owner-allowlisted SealedBallot voting realm
// for council governance on Gno.land, adding a MsgCall-compatible
// CreatePollDelimited entrypoint alongside CreatePoll.
package council

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nym-sealedvote001/sealedballot"
)

const (
	// MaxPageSize caps bounded read pagination across members and polls.
	MaxPageSize = 50
	// MaxDelimitedOptionsLen bounds raw CreatePollDelimited input before splitting.
	MaxDelimitedOptionsLen = 8192

	EventMemberAdded   = "MemberAdded"
	EventMemberRemoved = "MemberRemoved"
	EventPollCreated   = "PollCreated"
	EventVoteCommitted = "VoteCommitted"
	EventVoteRevealed  = "VoteRevealed"
	EventPollFinalized = "PollFinalized"
)

var (
	ErrUninitialized    = errors.New("council: owner is not initialized")
	ErrNotLiveRealm     = errors.New("council: invalid non-live realm")
	ErrNonUserDeployer  = errors.New("council: must be deployed by a user")
	ErrInvalidAddress   = errors.New("council: invalid address")
	ErrAlreadyMember    = errors.New("council: address is already a member")
	ErrMemberNotFound   = errors.New("council: member not found")
	ErrNotMember        = errors.New("council: caller is not an allowlisted member")
	ErrInvalidDelimiter = errors.New("council: invalid options delimiter")
)

var (
	owner   *ownable.Ownable
	members avl.Tree
	engine  *sealedballot.Engine
)

func init(cur realm) {
	if !cur.IsCurrent() {
		panic(ErrNotLiveRealm)
	}
	engine = sealedballot.NewEngine(cur.PkgPath())

	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNonUserDeployer)
	}
	deployer := prev.Address()
	if deployer != "" {
		if !deployer.IsValid() {
			panic(ErrInvalidAddress)
		}
		owner = ownable.NewWithAddress(deployer)
	}
	// When OriginCaller is empty during gno test (*_test.gno) package init,
	// owner remains nil and all owner-only operations fail closed with ErrUninitialized.
}

func assertCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic(ErrNotLiveRealm)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	return caller
}

func assertOwner(cur realm) address {
	if !cur.IsCurrent() {
		panic(ErrNotLiveRealm)
	}
	if owner == nil {
		panic(ErrUninitialized)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	owner.AssertOwnedBy(caller)
	return caller
}

func isAllowedDelimiter(delimiter string) bool {
	switch delimiter {
	case "|", ";", ",", "\n":
		return true
	default:
		return false
	}
}

func parseDelimitedOptions(optionsDelimited, delimiter string) []string {
	if !isAllowedDelimiter(delimiter) {
		panic(ErrInvalidDelimiter)
	}
	if len(optionsDelimited) > MaxDelimitedOptionsLen || strings.TrimSpace(optionsDelimited) == "" {
		panic(sealedballot.ErrInvalidPollConfig)
	}

	rawParts := strings.SplitN(optionsDelimited, delimiter, sealedballot.MaxOptions+2)
	if len(rawParts) < 2 || len(rawParts) > sealedballot.MaxOptions {
		panic(sealedballot.ErrInvalidPollConfig)
	}

	opts := make([]string, len(rawParts))
	seen := make(map[string]struct{}, len(rawParts))
	for i, part := range rawParts {
		opt := strings.TrimSpace(part)
		if opt == "" || len(opt) > sealedballot.MaxOptionLen {
			panic(sealedballot.ErrInvalidPollConfig)
		}
		if _, exists := seen[opt]; exists {
			panic(sealedballot.ErrInvalidPollConfig)
		}
		seen[opt] = struct{}{}
		opts[i] = opt
	}
	return opts
}

func createPollWithOptions(
	creator address,
	title string,
	description string,
	options []string,
	startHeight int64,
	commitEndHeight int64,
	revealEndHeight int64,
	quorum uint64,
) string {
	cfg := sealedballot.PollConfig{
		Title:           title,
		Description:     description,
		Options:         options,
		StartHeight:     startHeight,
		CommitEndHeight: commitEndHeight,
		RevealEndHeight: revealEndHeight,
		Quorum:          quorum,
	}
	pollID, err := engine.CreatePoll(creator, runtime.ChainHeight(), cfg)
	if err != nil {
		panic(err)
	}
	chain.Emit(
		EventPollCreated,
		"poll_id", pollID,
		"creator", creator.String(),
	)
	return pollID
}

// AddMember adds an address to the council voter allowlist (owner only).
func AddMember(cur realm, member address) {
	assertOwner(cur)
	if !member.IsValid() {
		panic(ErrInvalidAddress)
	}
	key := member.String()
	if members.Has(key) {
		panic(ErrAlreadyMember)
	}
	members.Set(key, struct{}{})
	chain.Emit(EventMemberAdded, "member", member.String())
}

// RemoveMember removes an address from the council voter allowlist (owner only).
// Voters who already committed on an open poll retain their right to reveal.
func RemoveMember(cur realm, member address) {
	assertOwner(cur)
	if !member.IsValid() {
		panic(ErrInvalidAddress)
	}
	if _, removed := members.Remove(member.String()); !removed {
		panic(ErrMemberNotFound)
	}
	chain.Emit(EventMemberRemoved, "member", member.String())
}

// TransferOwnership transfers council ownership to newOwner (owner only).
func TransferOwnership(cur realm, newOwner address) {
	assertOwner(cur)
	if err := owner.TransferOwnership(0, cur, newOwner); err != nil {
		panic(err)
	}
}

// CreatePoll creates a new sealed-ballot poll (owner only).
// Block height is derived internally from runtime.ChainHeight().
func CreatePoll(
	cur realm,
	title string,
	description string,
	options []string,
	startHeight int64,
	commitEndHeight int64,
	revealEndHeight int64,
	quorum uint64,
) string {
	creator := assertOwner(cur)
	return createPollWithOptions(creator, title, description, options, startHeight, commitEndHeight, revealEndHeight, quorum)
}

// CreatePollDelimited creates a new sealed-ballot poll (owner only) using a
// MsgCall-compatible delimited options string and explicit delimiter ("|", ";", ",", or "\n").
func CreatePollDelimited(
	cur realm,
	title string,
	description string,
	optionsDelimited string,
	delimiter string,
	startHeight int64,
	commitEndHeight int64,
	revealEndHeight int64,
	quorum uint64,
) string {
	creator := assertOwner(cur)
	options := parseDelimitedOptions(optionsDelimited, delimiter)
	return createPollWithOptions(creator, title, description, options, startHeight, commitEndHeight, revealEndHeight, quorum)
}

// CommitVote submits a sealed commitment for an allowlisted voter.
func CommitVote(cur realm, pollID, commitHash string) {
	voter := assertCaller(cur)
	if !members.Has(voter.String()) {
		panic(ErrNotMember)
	}
	if err := engine.Commit(pollID, voter, runtime.ChainHeight(), commitHash); err != nil {
		panic(err)
	}
	chain.Emit(
		EventVoteCommitted,
		"poll_id", pollID,
		"voter", voter.String(),
	)
}

// RevealVote reveals a previously committed vote. Voters who committed while
// allowlisted retain reveal rights even if later removed from the allowlist.
func RevealVote(cur realm, pollID string, choice int, salt string) {
	voter := assertCaller(cur)
	if err := engine.Reveal(pollID, voter, runtime.ChainHeight(), choice, salt); err != nil {
		panic(err)
	}
	chain.Emit(
		EventVoteRevealed,
		"poll_id", pollID,
		"voter", voter.String(),
		"choice", strconv.Itoa(choice),
	)
}

// FinalizePoll locks and returns a poll's tally after RevealEndHeight.
func FinalizePoll(cur realm, pollID string) sealedballot.PollSummary {
	_ = assertCaller(cur)
	summary, err := engine.Finalize(pollID, runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	chain.Emit(
		EventPollFinalized,
		"poll_id", pollID,
		"quorum_met", strconv.FormatBool(summary.QuorumMet),
	)
	return summary
}

// Owner returns the current council owner address, or "" when uninitialized.
func Owner() address {
	return owner.Owner()
}

// Domain returns the realm domain bound to the underlying voting engine.
func Domain() string {
	return engine.Domain()
}

// IsMember reports whether addr is currently on the council allowlist.
func IsMember(addr address) bool {
	if !addr.IsValid() {
		return false
	}
	return members.Has(addr.String())
}

// MemberCount returns the number of currently allowlisted council members.
func MemberCount() int {
	return members.Size()
}

// ListMembers returns a bounded page of allowlisted member addresses.
func ListMembers(offset, count int) []address {
	if offset < 0 || count <= 0 {
		return nil
	}
	if count > MaxPageSize {
		count = MaxPageSize
	}
	out := make([]address, 0, count)
	members.IterateByOffset(offset, count, func(key string, _ any) bool {
		out = append(out, address(key))
		return false
	})
	return out
}

// PollCount returns the total number of created polls.
func PollCount() int {
	return engine.PollCount()
}

// ListPolls returns a bounded page of poll summaries in creation order.
func ListPolls(offset, count int) []sealedballot.PollSummary {
	if offset < 0 || count <= 0 {
		return nil
	}
	if count > MaxPageSize {
		count = MaxPageSize
	}
	out := make([]sealedballot.PollSummary, 0, count)
	engine.IteratePolls(offset, count, func(s sealedballot.PollSummary) bool {
		out = append(out, s)
		return false
	})
	return out
}

// GetPoll returns a defensive snapshot of pollID if it exists.
func GetPoll(pollID string) (sealedballot.PollSummary, bool) {
	return engine.GetPoll(pollID)
}

// PollPhase returns the lifecycle phase of pollID at runtime.ChainHeight().
func PollPhase(pollID string) (sealedballot.Phase, error) {
	return engine.Phase(pollID, runtime.ChainHeight())
}

// HasCommitted reports whether voter has committed on pollID.
func HasCommitted(pollID string, voter address) bool {
	return engine.HasCommitted(pollID, voter)
}

// HasRevealed reports whether voter has revealed on pollID.
func HasRevealed(pollID string, voter address) bool {
	return engine.HasRevealed(pollID, voter)
}
