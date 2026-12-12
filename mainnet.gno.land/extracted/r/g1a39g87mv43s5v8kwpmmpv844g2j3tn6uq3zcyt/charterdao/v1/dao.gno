// Package charterdao (v1) is a DAO that owns its charter. Unlike
// r/charterdao, where the charter repo belongs to the deployer's address
// (who can Commit, Patch or SetPolicy on main at will), this realm creates
// the charter repo itself in init, so the repo owner in redline/v0 is the
// realm address. No function of this realm calls redline Commit, Patch,
// SetPolicy, Resolve or Close after init, and there is no admin: main
// changes only by Merge, which this realm calls from Execute after a
// passed Amend proposal.
//
// Rules (the charter text in charter.gno states the same numbers):
//   - members propose (Amend / AddMember / RemoveMember) and vote; voting
//     lasts VotingPeriod blocks; anyone may Execute after that;
//   - quorum: counted votes >= QuorumPercent% of the members snapshotted
//     at proposal time; majority: yes > MajorityPercent% of counted votes;
//   - a vote counts only if the voter is still a member at Execute and,
//     for an Amend, has signed the current head of main (HasSignedHead);
//   - votes may be changed until voting ends (the same vote twice is
//     rejected);
//   - an Amend is merged exactly as voted: Execute refuses if the source
//     branch or main moved since the proposal.
package charterdao

import (
	"chain"
	"chain/runtime"
	"strconv"

	redline "gno.land/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/redline/v0"
)

const (
	PkgPath     = "gno.land/r/g1a39g87mv43s5v8kwpmmpv844g2j3tn6uq3zcyt/charterdao/v1"
	RepoName    = "charter"
	CharterPath = "CHARTER.md"
	MainBranch  = "main"

	// VotingPeriod is how long a proposal is open for votes, in blocks.
	VotingPeriod int64 = 40
	// QuorumPercent: counted votes must be at least this share of the
	// members who could vote on the proposal (snapshot at proposal time).
	QuorumPercent = 50
	// MajorityPercent: yes votes must be strictly more than this share of
	// the counted votes.
	MajorityPercent = 50

	MaxTitleBytes = 120
)

// RepoPolicy is the redline merge policy of the charter repo: only the
// owner (this realm) may merge, and only VotingPeriod blocks after the
// merge request last changed. The DAO opens each amendment's MR in the
// proposal transaction, so the timelock opens exactly when voting ends.
var RepoPolicy = "timelock:" + strconv.FormatInt(VotingPeriod, 10) + ":owner"

// proposal kinds
const (
	KindAmend        = "amend"
	KindAddMember    = "add-member"
	KindRemoveMember = "remove-member"
)

// proposal statuses; every status but StatusOpen is final
const (
	StatusOpen     = "open"     // voting, or waiting for Execute
	StatusExecuted = "executed" // passed and applied
	StatusRejected = "rejected" // quorum or majority not met
	StatusFailed   = "failed"   // passed (or not tallied) but could not be applied
)

// Ballot is one member's vote on a proposal.
type Ballot struct {
	Voter  address
	Yes    bool
	Height int64
}

// Proposal is one governance proposal.
type Proposal struct {
	ID       int
	Kind     string
	Title    string
	Proposer address
	Created  int64 // block height of the proposal
	End      int64 // last block height at which votes are accepted
	Eligible []address
	Ballots  []Ballot
	Status   string
	Reason   string // why it ended as it did
	Executed int64  // height of Execute (0 while open)

	// Amend
	MR       int    // merge request the DAO opened in the charter repo
	Src      string // its source branch
	SrcHead  string // source head when proposed
	MainHead string // main head when proposed
	Merged   string // merge commit id once executed

	// AddMember / RemoveMember
	Target address
}

var (
	charterRepo string
	members     []address
	proposals   []*Proposal
)

// init creates the charter repo with this realm as owner and commits
// version 1 of the charter. It is the only place that writes to main
// directly; afterwards main changes only through Execute -> Merge.
func init(cur realm) {
	if cur.PkgPath() != PkgPath {
		panic("charterdao: deployed at " + cur.PkgPath() + " but PkgPath says " + PkgPath)
	}
	if len(foundingMembers) == 0 {
		panic("charterdao: no founding members")
	}
	for _, m := range foundingMembers {
		if !m.IsValid() {
			panic("charterdao: invalid founding member " + m.String())
		}
		if isIn(members, m) {
			panic("charterdao: duplicate founding member " + m.String())
		}
		members = append(members, m)
	}
	charterRepo = redline.CreateRepo(cross(cur), RepoName, RepoPolicy)
	redline.Commit(cross(cur), charterRepo, MainBranch, CharterPath, CharterText(), "", "Charter v1")
}

// ---------------------------------------------------------------------------
// Write API (crossing). None of these writes to the charter repo except
// ProposeAmend (OpenMR, a merge request the DAO authors) and Execute (Merge).

// ProposeAmend proposes merging branch `src` of the charter repo into
// main. The DAO opens the merge request itself, in this transaction, so
// only the DAO (author and owner) could Resolve or Close it, and it never
// does: the merged content is exactly the diff3 of the two heads recorded
// here. The branch must merge cleanly. Returns the proposal id.
func ProposeAmend(cur realm, src, title string) int {
	who := cur.Previous().Address()
	mustMember(who)
	mustTitle(title)
	if src == MainBranch {
		panic("charterdao: the source branch must not be main")
	}
	mainHead := redline.Head(charterRepo, MainBranch)
	srcHead := redline.Head(charterRepo, src) // panics for an unknown branch
	if srcHead == "" {
		panic("charterdao: branch " + src + " has no commits")
	}
	if redline.MergeBase(charterRepo, MainBranch, src) == srcHead {
		// merging would only add an empty merge commit, yet it would still
		// bump the version and make every signature stale
		panic("charterdao: branch " + src + " has no changes that are not already on main")
	}
	id := len(proposals) + 1
	mr := redline.OpenMR(cross(cur), charterRepo, src, MainBranch, "Proposal #"+strconv.Itoa(id)+": "+title)
	_, conflicts, _, _, _, _ := redline.MRInfo(charterRepo, mr)
	if conflicts > 0 {
		panic("charterdao: branch " + src + " conflicts with main (" + strconv.Itoa(conflicts) +
			" conflicts); start a new branch from main and commit the amended text there")
	}
	p := newProposal(who, KindAmend, title)
	p.MR, p.Src, p.SrcHead, p.MainHead = mr, src, srcHead, mainHead
	chain.Emit("Proposed", "id", strconv.Itoa(p.ID), "kind", p.Kind, "mr", strconv.Itoa(mr), "src", src,
		"srcHead", srcHead)
	return p.ID
}

// ProposeAddMember proposes adding `member`. Returns the proposal id.
func ProposeAddMember(cur realm, member address, title string) int {
	who := cur.Previous().Address()
	mustMember(who)
	mustTitle(title)
	if !member.IsValid() {
		panic("charterdao: invalid address " + strconv.Quote(member.String()))
	}
	if isIn(members, member) {
		panic("charterdao: " + member.String() + " is already a member")
	}
	p := newProposal(who, KindAddMember, title)
	p.Target = member
	chain.Emit("Proposed", "id", strconv.Itoa(p.ID), "kind", p.Kind, "member", member.String())
	return p.ID
}

// ProposeRemoveMember proposes removing `member`. Returns the proposal id.
func ProposeRemoveMember(cur realm, member address, title string) int {
	who := cur.Previous().Address()
	mustMember(who)
	mustTitle(title)
	if !isIn(members, member) {
		panic("charterdao: " + member.String() + " is not a member")
	}
	if len(members) == 1 {
		panic("charterdao: cannot remove the last member")
	}
	p := newProposal(who, KindRemoveMember, title)
	p.Target = member
	chain.Emit("Proposed", "id", strconv.Itoa(p.ID), "kind", p.Kind, "member", member.String())
	return p.ID
}

// Vote casts or changes the caller's vote on proposal id while voting is
// open. Only members who were members when it was proposed (and still
// are) may vote; on an Amend only members who signed the current head of
// main. Voting the same way twice is rejected.
func Vote(cur realm, id int, yes bool) {
	who := cur.Previous().Address()
	p := mustProposal(id)
	if p.Status != StatusOpen || runtime.ChainHeight() > p.End {
		panic("charterdao: voting on proposal #" + strconv.Itoa(id) + " has ended")
	}
	mustMember(who)
	if !isIn(p.Eligible, who) {
		panic("charterdao: " + who.String() + " joined after proposal #" + strconv.Itoa(id) + " and cannot vote on it")
	}
	if p.Kind == KindAmend && !redline.HasSignedHead(charterRepo, MainBranch, who) {
		panic("charterdao: " + who.String() + " has not signed the current charter (head " +
			short(redline.Head(charterRepo, MainBranch)) + "); only signers may vote on amendments - sign it on the redline realm first")
	}
	h := runtime.ChainHeight()
	for i := range p.Ballots {
		if p.Ballots[i].Voter == who {
			if p.Ballots[i].Yes == yes {
				panic("charterdao: " + who.String() + " already voted " + yesNo(yes) + " on proposal #" + strconv.Itoa(id))
			}
			p.Ballots[i].Yes, p.Ballots[i].Height = yes, h
			chain.Emit("VoteChanged", "id", strconv.Itoa(id), "voter", who.String(), "vote", yesNo(yes))
			return
		}
	}
	p.Ballots = append(p.Ballots, Ballot{Voter: who, Yes: yes, Height: h})
	chain.Emit("Voted", "id", strconv.Itoa(id), "voter", who.String(), "vote", yesNo(yes))
}

// Execute closes proposal id after its voting period (anyone may call it)
// and returns its final status. A passed proposal is applied: an Amend is
// merged into main (this realm is the repo owner), a member is added or
// removed. A proposal that did not pass ends "rejected"; one that passed
// but can no longer be applied ends "failed". Each proposal is executed
// at most once.
func Execute(cur realm, id int) string {
	p := mustProposal(id)
	if p.Status != StatusOpen {
		panic("charterdao: proposal #" + strconv.Itoa(id) + " is already closed (" + p.Status + ")")
	}
	now := runtime.ChainHeight()
	if now <= p.End {
		panic("charterdao: voting on proposal #" + strconv.Itoa(id) + " ends at block " + strconv.FormatInt(p.End, 10) +
			"; execute from block " + strconv.FormatInt(p.End+1, 10) + " (" + strconv.FormatInt(p.End+1-now, 10) + " more blocks)")
	}
	p.Executed = now
	if p.Kind == KindAmend {
		if why := amendBlocker(p); why != "" {
			return closeAs(p, StatusFailed, why)
		}
	}
	t := tally(p)
	if !t.Passed {
		return closeAs(p, StatusRejected, t.Why)
	}
	switch p.Kind {
	case KindAmend:
		p.Merged = redline.Merge(cross(cur), charterRepo, p.MR)
		return closeAs(p, StatusExecuted, t.Why+"; merged as "+short(p.Merged))
	case KindAddMember:
		if isIn(members, p.Target) {
			return closeAs(p, StatusFailed, p.Target.String()+" is already a member")
		}
		members = append(members, p.Target)
		return closeAs(p, StatusExecuted, t.Why+"; added "+p.Target.String())
	case KindRemoveMember:
		if !isIn(members, p.Target) {
			return closeAs(p, StatusFailed, p.Target.String()+" is no longer a member")
		}
		if len(members) == 1 {
			return closeAs(p, StatusFailed, "cannot remove the last member")
		}
		members = without(members, p.Target)
		return closeAs(p, StatusExecuted, t.Why+"; removed "+p.Target.String())
	}
	panic("charterdao: unknown proposal kind " + p.Kind)
}

// ---------------------------------------------------------------------------
// Read API (non-crossing, plain values)

// CharterRepo returns the redline repo id of the charter
// ("<this realm's package path>/charter").
func CharterRepo() string { return charterRepo }

// IsMember reports whether a is a member.
func IsMember(a address) bool { return isIn(members, a) }

// MemberCount returns the number of members.
func MemberCount() int { return len(members) }

// Members lists the members, one address per line, in joining order.
func Members() string {
	s := ""
	for _, m := range members {
		s += m.String() + "\n"
	}
	return s
}

// NumProposals returns the number of proposals made so far.
func NumProposals() int { return len(proposals) }

// ProposalInfo returns the kind, status and reason of proposal id, the
// merge request of an Amend (0 otherwise), and its voting window.
func ProposalInfo(id int) (kind, status, reason string, mr int, created, end int64) {
	p := mustProposal(id)
	return p.Kind, p.Status, p.Reason, p.MR, p.Created, p.End
}

// Tally returns the current count of proposal id as Execute would see it
// now: yes and no votes that count, ballots cast, members who could vote,
// and whether it passes with the reason.
func Tally(id int) (yes, no, cast, eligible int, passed bool, why string) {
	p := mustProposal(id)
	t := tally(p)
	return t.Yes, t.No, len(p.Ballots), len(p.Eligible), t.Passed, t.Why
}

// ---------------------------------------------------------------------------
// internals

type tallyResult struct {
	Yes, No int
	Passed  bool
	Why     string
}

// tally counts the ballots that count now: the voter is still a member
// and, for an Amend, has signed the current head of main.
func tally(p *Proposal) tallyResult {
	var t tallyResult
	for _, b := range p.Ballots {
		if !counts(p, b.Voter) {
			continue
		}
		if b.Yes {
			t.Yes++
		} else {
			t.No++
		}
	}
	counted, eligible := t.Yes+t.No, len(p.Eligible)
	need := (eligible*QuorumPercent + 99) / 100 // ceil
	if need < 1 {
		need = 1
	}
	summary := strconv.Itoa(t.Yes) + " yes, " + strconv.Itoa(t.No) + " no of " + strconv.Itoa(eligible) + " members"
	switch {
	case counted < need:
		t.Why = "quorum not met: " + summary + ", " + strconv.Itoa(need) + " counted votes needed"
	case t.Yes*100 <= counted*MajorityPercent:
		t.Why = "majority not met: " + summary + ", more than " + strconv.Itoa(MajorityPercent) + "% yes needed"
	default:
		t.Passed, t.Why = true, "passed: "+summary
	}
	return t
}

// counts reports whether voter's ballot on p counts now.
func counts(p *Proposal, voter address) bool {
	if !isIn(members, voter) {
		return false
	}
	return p.Kind != KindAmend || redline.HasSignedHead(charterRepo, MainBranch, voter)
}

// amendBlocker returns why an Amend can no longer be merged as voted, or "".
func amendBlocker(p *Proposal) string {
	state, conflicts, _, _, _, stale := redline.MRInfo(charterRepo, p.MR)
	switch {
	case state != "open":
		return "merge request !" + strconv.Itoa(p.MR) + " is " + state
	case redline.Head(charterRepo, p.Src) != p.SrcHead:
		return "source branch " + p.Src + " moved after the proposal (was " + short(p.SrcHead) + ", now " +
			short(redline.Head(charterRepo, p.Src)) + "); propose again"
	case redline.Head(charterRepo, MainBranch) != p.MainHead:
		return "main moved after the proposal (was " + short(p.MainHead) + ", now " +
			short(redline.Head(charterRepo, MainBranch)) + "); propose again"
	case stale:
		return "merge request !" + strconv.Itoa(p.MR) + " is stale"
	case conflicts > 0:
		return "merge request !" + strconv.Itoa(p.MR) + " has conflicts"
	}
	return ""
}

func closeAs(p *Proposal, status, why string) string {
	p.Status, p.Reason = status, why
	chain.Emit("ProposalClosed", "id", strconv.Itoa(p.ID), "status", status, "reason", why)
	return status
}

func newProposal(who address, kind, title string) *Proposal {
	h := runtime.ChainHeight()
	p := &Proposal{ID: len(proposals) + 1, Kind: kind, Title: title, Proposer: who, Created: h,
		End: h + VotingPeriod, Status: StatusOpen}
	p.Eligible = make([]address, len(members))
	copy(p.Eligible, members)
	proposals = append(proposals, p)
	return p
}

func mustProposal(id int) *Proposal {
	if id < 1 || id > len(proposals) {
		panic("charterdao: unknown proposal #" + strconv.Itoa(id))
	}
	return proposals[id-1]
}

func mustMember(a address) {
	if !isIn(members, a) {
		panic("charterdao: " + a.String() + " is not a member")
	}
}

// mustTitle bounds the title and rejects control characters: an Amend
// title becomes part of the DAO's merge request title and merge commit
// message in redline, and a line break there would forge extra lines in
// the line-oriented redline.Log output.
func mustTitle(t string) {
	if len(t) == 0 || len(t) > MaxTitleBytes {
		panic("charterdao: title must be 1.." + strconv.Itoa(MaxTitleBytes) + " bytes")
	}
	for i := 0; i < len(t); i++ {
		if t[i] < 0x20 || t[i] == 0x7f {
			panic("charterdao: title must not contain control characters (line breaks, tabs)")
		}
	}
}

func isIn(list []address, a address) bool {
	for _, m := range list {
		if m == a {
			return true
		}
	}
	return false
}

func without(list []address, a address) []address {
	out := make([]address, 0, len(list))
	for _, m := range list {
		if m != a {
			out = append(out, m)
		}
	}
	return out
}

func yesNo(yes bool) string {
	if yes {
		return "yes"
	}
	return "no"
}

func short(id string) string {
	if len(id) > 8 {
		return id[:8]
	}
	return id
}
