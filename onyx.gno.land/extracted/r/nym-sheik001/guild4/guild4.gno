// Package guild4 is the Guild realm, second version. It is a new realm at
// gno.land/r/nym-sheik001/guild4, built from the guild3 source as the
// functional baseline, with one deliberate change: its quorum, outcome, and
// status calculations delegate to the deployed Governance Library
// (gno.land/p/nym-sheik001/governance/v1) instead of duplicating the logic
// locally. Membership, voting, treasury, bounty, and authorization rules are
// unchanged from guild3. See MIGRATION.md for how guild4 relates to guild3.
package guild4

import (
	"strconv"

	"chain"
	"chain/banker"
	"chain/runtime"

	avl "gno.land/p/nt/avl/v0"
	governance "gno.land/p/nym-sheik001/governance/v1"
)

// ---------- rules ----------

const (
	votingPeriodBlocks int64 = 1000 // voting window, in blocks
	minQuorum          int64 = 2    // never fewer than this many votes
	quorumPercent      int64 = 40   // quorum = max(minQuorum, ceil(active members * 40%))
	maxOpenPerMember   int   = 5    // open proposals one member may have at once
	maxTitleLen        int   = 120
	maxDescLen         int   = 500
	maxSubmissionLen   int   = 300

	bootstrapMembers int64 = 3 // founders join directly; afterwards membership is by vouch
	vouchesNeeded    int64 = 2 // distinct active members who must vouch for an applicant
	maxVouchesGiven  int64 = 5 // lifetime vouch limit per member
)

const (
	KindPayout       = "payout" // pays ugnot from the treasury
	KindSignal       = "signal" // non-binding poll, no funds move
	KindRemoveMember = "remove" // deactivates one active member
	KindBounty       = "bounty" // created only by RequestBountyPayout
)

const (
	BountyOpen          = "open"
	BountyClaimed       = "claimed"
	BountySubmitted     = "submitted"
	BountyPayoutPending = "payout-pending"
	BountyPaid          = "paid"
	BountyCancelled     = "cancelled"
)

// Characters allowed in user text. Markdown and HTML characters are excluded,
// so user text can never change the structure of Render(). Non-ASCII letters
// are allowed, except invisible and bidi-control characters.
const allowedPunct = " .,!?'\"()-:&/+@%$;="

const vouchMsg = "membership after founding is by vouch: call Apply, then get two vouches"

// ---------- types ----------

type Member struct {
	Addr         address
	JoinedAt     int64 // block height
	Active       bool  // false after Leave or a successful remove proposal
	VouchesGiven int64
}

type Applicant struct {
	Addr     address
	Gen      int64 // increments on each new application, so old vouches don't count
	Vouchers int64
	Admitted bool
}

type Proposal struct {
	ID        string
	Kind      string
	Title     string
	Desc      string
	Proposer  address
	Recipient address // payout recipient, bounty claimer, or member to remove
	Amount    int64   // ugnot, payout and bounty proposals only
	YesVotes  int64
	NoVotes   int64
	Deadline  int64 // block height when voting closes
	Executed  bool
	Cancelled bool
	BountyID  string // set for bounty proposals
}

type Bounty struct {
	ID             string
	Title          string
	Desc           string
	Reward         int64 // ugnot
	Poster         address
	Claimer        address
	Submission     string
	State          string
	PayoutProposal string
}

var (
	members      avl.Tree // address -> *Member
	memberCount  int64    // active members only
	foundingDone bool     // true once the founding members are in; never reset
	applicants   avl.Tree // address -> *Applicant
	vouchKeys    avl.Tree // "<applicant>|<gen>|<voucher>" -> true
	proposals    avl.Tree // proposal ID -> *Proposal
	votes        avl.Tree // "<proposalID>|<address>" -> true (yes) or false (no)
	bounties     avl.Tree // bounty ID -> *Bounty
	nextID       int64
	nextBountyID int64
)

// init validates the hardcoded governance configuration against the
// Governance Library's rules at deployment. The constants are fixed, so this
// is a deployment-time assertion: if the config were ever edited to an invalid
// value, deployment fails loudly instead of governing with a broken rule.
func init() {
	governance.ValidateConfig(quorumPercent, minQuorum, votingPeriodBlocks)
}

// ---------- helpers ----------

func emit(evt string, kv ...string) {
	chain.Emit(evt, kv...)
}

func activeMember(addr address) bool {
	v := members.Get(string(addr))
	if v == nil {
		return false
	}
	return v.(*Member).Active
}

func assertMember(addr address) {
	if !activeMember(addr) {
		panic("caller is not a guild member")
	}
}

// admit makes addr an active member, reactivating an old record if one exists.
func admit(addr address) {
	if v := members.Get(string(addr)); v != nil {
		v.(*Member).Active = true
	} else {
		members.Set(string(addr), &Member{Addr: addr, JoinedAt: runtime.ChainHeight(), Active: true})
	}
	memberCount++
	if memberCount >= bootstrapMembers {
		foundingDone = true
	}
	emit("MemberJoined", "address", string(addr))
}

func getProposal(id string) *Proposal {
	v := proposals.Get(id)
	if v == nil {
		panic("proposal not found: " + id)
	}
	return v.(*Proposal)
}

func getBounty(id string) *Bounty {
	v := bounties.Get(id)
	if v == nil {
		panic("bounty not found: " + id)
	}
	return v.(*Bounty)
}

// caller returns the direct user calling a crossing function. Realm-to-realm
// calls are rejected so no other contract can act on a member's behalf.
func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls")
	}
	return cur.Previous().Address()
}

// quorumNeeded delegates to the Governance Library. The library's formula
// is identical to guild3's local formula: max(minQuorum,
// ceil(memberCount*quorumPercent/100)). The library also panics on invalid
// inputs, which cannot occur here because memberCount is never negative and
// the percent and minimum are validated constants.
func quorumNeeded() int64 {
	return governance.QuorumNeeded(memberCount, quorumPercent, minQuorum)
}

func isAllowedPunct(r rune) bool {
	for _, p := range allowedPunct {
		if r == p {
			return true
		}
	}
	return false
}

// validText enforces the allowlist and length limit on user text.
func validText(field, s string, max int, required bool) {
	if required && len(s) == 0 {
		panic(field + " is required")
	}
	if len(s) > max {
		panic(field + " is too long")
	}
	for _, r := range s {
		if r >= 0x80 {
			if (r >= 0x2000 && r <= 0x206F) || r == 0xFEFF {
				panic(field + " contains disallowed characters")
			}
			continue
		}
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') {
			continue
		}
		if !isAllowedPunct(r) {
			panic(field + " contains disallowed characters")
		}
	}
}

// validRecipient checks the g1 + 38 character address shape.
func validRecipient(a address, realmAddr address) {
	s := string(a)
	if len(s) != 40 || s[0] != 'g' || s[1] != '1' {
		panic("invalid recipient address")
	}
	if a == realmAddr {
		panic("recipient cannot be the treasury itself")
	}
}

func treasuryUgnot(realmAddr address) int64 {
	b := banker.NewReadonlyBanker()
	for _, c := range b.GetCoins(realmAddr) {
		if c.Denom == "ugnot" {
			return c.Amount
		}
	}
	return 0
}

func openProposalsBy(m address) int {
	n := 0
	now := runtime.ChainHeight()
	proposals.Iterate("", "", func(key string, value any) bool {
		p := value.(*Proposal)
		if p.Proposer == m && !p.Executed && !p.Cancelled && now <= p.Deadline {
			n++
		}
		return false
	})
	return n
}

// statusOf delegates to the Governance Library. The library's Status uses
// the same check order and the same status strings as guild3's local
// implementation: cancelled, executed, open, failed (quorum not reached),
// failed (rejected), passed (ready to execute). The library panics on
// negative inputs, which cannot occur here because vote counts, deadlines,
// and heights are never negative and quorum is at least minQuorum (2).
func statusOf(p *Proposal) string {
	return governance.Status(p.Cancelled, p.Executed, p.Deadline, runtime.ChainHeight(), p.YesVotes, p.NoVotes, quorumNeeded())
}

// ---------- membership ----------

// Join is open only during the founding phase, before the first three members are in.
func Join(cur realm) {
	m := caller(cur)
	if activeMember(m) {
		panic("already a member")
	}
	if foundingDone {
		panic(vouchMsg)
	}
	admit(m)
}

// Apply asks to join after founding. An applicant needs vouches from two members.
func Apply(cur realm) {
	m := caller(cur)
	if activeMember(m) {
		panic("already a member")
	}
	if !foundingDone {
		panic("founding phase: call Join instead")
	}
	gen := int64(1)
	if v := applicants.Get(string(m)); v != nil {
		old := v.(*Applicant)
		if !old.Admitted {
			panic("application already pending")
		}
		gen = old.Gen + 1
	}
	applicants.Set(string(m), &Applicant{Addr: m, Gen: gen})
	emit("Applied", "address", string(m))
}

// Vouch backs a pending applicant. Two distinct members admit them.
func Vouch(cur realm, applicant address) {
	v := caller(cur)
	assertMember(v)
	if applicant == v {
		panic("cannot vouch for yourself")
	}
	av := applicants.Get(string(applicant))
	if av == nil {
		panic("no pending application for this address")
	}
	app := av.(*Applicant)
	if app.Admitted {
		panic("applicant already admitted")
	}
	key := string(applicant) + "|" + strconv.FormatInt(app.Gen, 10) + "|" + string(v)
	if vouchKeys.Get(key) != nil {
		panic("already vouched")
	}
	mem := members.Get(string(v)).(*Member)
	if mem.VouchesGiven >= maxVouchesGiven {
		panic("voucher has reached the vouch limit")
	}

	vouchKeys.Set(key, true)
	mem.VouchesGiven++
	app.Vouchers++
	emit("Vouched", "applicant", string(applicant), "voucher", string(v))

	if app.Vouchers >= vouchesNeeded {
		app.Admitted = true
		admit(applicant)
	}
}

// Leave deactivates the caller's membership. Past votes still count.
func Leave(cur realm) {
	m := caller(cur)
	assertMember(m)
	members.Get(string(m)).(*Member).Active = false
	memberCount--
	emit("MemberLeft", "address", string(m))
}

// ---------- proposals ----------

// Propose creates a payout, signal, or remove-member proposal.
// Bounty payouts come from RequestBountyPayout.
func Propose(cur realm, kind, title, desc string, recipient address, amount int64) string {
	m := caller(cur)
	assertMember(m)

	validText("title", title, maxTitleLen, true)
	validText("description", desc, maxDescLen, false)
	if openProposalsBy(m) >= maxOpenPerMember {
		panic("too many open proposals for this member")
	}

	realmAddr := cur.Address()
	switch kind {
	case KindPayout:
		validRecipient(recipient, realmAddr)
		if amount <= 0 {
			panic("amount must be positive")
		}
		if amount > treasuryUgnot(realmAddr) {
			panic("amount exceeds treasury balance")
		}
	case KindSignal:
		recipient = ""
		amount = 0
	case KindRemoveMember:
		if !activeMember(recipient) {
			panic("remove target is not an active member")
		}
		amount = 0
	case KindBounty:
		panic("bounty payouts are created with RequestBountyPayout")
	default:
		panic("unknown proposal kind")
	}

	nextID++
	id := strconv.FormatInt(nextID, 10)
	proposals.Set(id, &Proposal{
		ID:        id,
		Kind:      kind,
		Title:     title,
		Desc:      desc,
		Proposer:  m,
		Recipient: recipient,
		Amount:    amount,
		Deadline:  runtime.ChainHeight() + votingPeriodBlocks,
	})
	emit("ProposalCreated", "id", id, "kind", kind, "proposer", string(m))
	return id
}

// Cancel withdraws the caller's own proposal, but only before any vote is cast.
func Cancel(cur realm, id string) {
	m := caller(cur)
	p := getProposal(id)
	if p.Proposer != m {
		panic("only the proposer can cancel")
	}
	if p.Cancelled || p.Executed {
		panic("proposal is already closed")
	}
	if runtime.ChainHeight() > p.Deadline {
		panic("voting period has ended")
	}
	if p.YesVotes+p.NoVotes > 0 {
		panic("cannot cancel after votes are cast")
	}
	p.Cancelled = true
	if p.Kind == KindBounty {
		b := getBounty(p.BountyID)
		b.State = BountySubmitted
		b.PayoutProposal = ""
	}
	emit("ProposalCancelled", "id", id)
}

// Vote records a yes or no vote. One vote per active member per proposal.
func Vote(cur realm, id string, yes bool) {
	m := caller(cur)
	assertMember(m)

	p := getProposal(id)
	if p.Cancelled {
		panic("proposal was cancelled")
	}
	if runtime.ChainHeight() > p.Deadline {
		panic("voting period has ended")
	}
	if p.Executed {
		panic("proposal already executed")
	}

	voteKey := id + "|" + string(m)
	if votes.Get(voteKey) != nil {
		panic("already voted")
	}

	votes.Set(voteKey, yes)
	if yes {
		p.YesVotes++
	} else {
		p.NoVotes++
	}
	emit("VoteCast", "id", id, "voter", string(m), "yes", strconv.FormatBool(yes))
}

// Execute carries out a passed proposal after voting closes. Anyone can call it.
// A failed transfer panics, which reverts the whole transaction.
func Execute(cur realm, id string) {
	p := getProposal(id)
	if p.Cancelled {
		panic("proposal was cancelled")
	}
	if runtime.ChainHeight() <= p.Deadline {
		panic("voting still open")
	}
	if p.Executed {
		panic("already executed")
	}
	// The outcome is evaluated by the Governance Library. Its reason strings
	// map to this realm's existing panic messages, which are preserved exactly:
	// "quorum not reached" is identical, and "rejected" (quorum met, yes does
	// not exceed no) maps to "proposal did not pass". The condition is the
	// same; only the library's word differs, so it is translated here rather
	// than changing the on-chain error.
	passed, reason := governance.Outcome(p.YesVotes, p.NoVotes, quorumNeeded())
	if !passed {
		if reason == "quorum not reached" {
			panic("quorum not reached")
		}
		panic("proposal did not pass")
	}

	// Mark executed before any transfer (checks-effects-interactions).
	p.Executed = true

	switch p.Kind {
	case KindPayout, KindBounty:
		realmAddr := cur.Address()
		if treasuryUgnot(realmAddr) < p.Amount {
			panic("treasury balance too low")
		}
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(realmAddr, p.Recipient, chain.Coins{chain.Coin{Denom: "ugnot", Amount: p.Amount}})
		if p.Kind == KindBounty {
			bounty := getBounty(p.BountyID)
			bounty.State = BountyPaid
		}
	case KindRemoveMember:
		m := members.Get(string(p.Recipient)).(*Member)
		if m.Active {
			m.Active = false
			memberCount--
		}
	case KindSignal:
		// Signal proposals record the outcome only.
	}
	emit("ProposalExecuted", "id", id, "kind", p.Kind)
}

// ---------- bounties ----------

// PostBounty offers a reward for work. The reward is checked against the
// treasury when a payout is requested, so bounties can be posted before funding.
func PostBounty(cur realm, title, desc string, reward int64) string {
	m := caller(cur)
	assertMember(m)
	validText("title", title, maxTitleLen, true)
	validText("description", desc, maxDescLen, false)
	if reward <= 0 {
		panic("reward must be positive")
	}

	nextBountyID++
	id := strconv.FormatInt(nextBountyID, 10)
	bounties.Set(id, &Bounty{
		ID:     id,
		Title:  title,
		Desc:   desc,
		Reward: reward,
		Poster: m,
		State:  BountyOpen,
	})
	emit("BountyPosted", "id", id, "poster", string(m))
	return id
}

// CancelBounty lets the poster withdraw an unclaimed bounty.
func CancelBounty(cur realm, id string) {
	m := caller(cur)
	b := getBounty(id)
	if b.Poster != m {
		panic("only the poster can cancel")
	}
	if b.State != BountyOpen {
		panic("bounty is not open")
	}
	b.State = BountyCancelled
	emit("BountyCancelled", "id", id)
}

// ClaimBounty reserves an open bounty for the caller.
func ClaimBounty(cur realm, id string) {
	m := caller(cur)
	assertMember(m)
	b := getBounty(id)
	if b.Poster == m {
		panic("poster cannot claim their own bounty")
	}
	if b.State != BountyOpen {
		panic("bounty is not open")
	}
	b.Claimer = m
	b.State = BountyClaimed
	emit("BountyClaimed", "id", id, "claimer", string(m))
}

// SubmitWork records the claimer's submission, such as a link to the work.
// Submissions use the same character allowlist, so underscores are not allowed.
func SubmitWork(cur realm, id, submission string) {
	m := caller(cur)
	b := getBounty(id)
	if b.Claimer != m {
		panic("only the claimer can submit")
	}
	if b.State != BountyClaimed {
		panic("bounty is not in the claimed state")
	}
	validText("submission", submission, maxSubmissionLen, true)
	b.Submission = submission
	b.State = BountySubmitted
	emit("WorkSubmitted", "id", id)
}

// ReopenBounty returns a claimed or submitted bounty to open, for example
// when a claimer stops responding. The poster decides.
func ReopenBounty(cur realm, id string) {
	m := caller(cur)
	b := getBounty(id)
	if b.Poster != m {
		panic("only the poster can reopen")
	}
	if b.State != BountyClaimed && b.State != BountySubmitted {
		panic("bounty is not claimed")
	}
	b.Claimer = ""
	b.Submission = ""
	b.State = BountyOpen
	emit("BountyReopened", "id", id)
}

// RequestBountyPayout turns a submitted bounty into a payout proposal that
// members vote on. Anyone who is a member can request it.
func RequestBountyPayout(cur realm, id string) string {
	m := caller(cur)
	assertMember(m)
	b := getBounty(id)
	if b.State != BountySubmitted {
		panic("bounty is not awaiting payout: submit work first")
	}
	if b.Reward > treasuryUgnot(cur.Address()) {
		panic("reward exceeds treasury balance")
	}
	if openProposalsBy(m) >= maxOpenPerMember {
		panic("too many open proposals for this member")
	}

	nextID++
	pid := strconv.FormatInt(nextID, 10)
	proposals.Set(pid, &Proposal{
		ID:        pid,
		Kind:      KindBounty,
		Title:     "Bounty " + id + ": " + b.Title,
		Desc:      "Reward for submitted work: " + b.Submission,
		Proposer:  m,
		Recipient: b.Claimer,
		Amount:    b.Reward,
		Deadline:  runtime.ChainHeight() + votingPeriodBlocks,
		BountyID:  id,
	})
	b.State = BountyPayoutPending
	b.PayoutProposal = pid
	emit("BountyPayoutRequested", "id", id, "proposal", pid)
	return pid
}

// ---------- read functions ----------

// Render returns Markdown with members, proposals, and bounties.
func Render(path string) string {
	out := "# Guild\n\n"
	out += "Active members: " + strconv.FormatInt(memberCount, 10) +
		". Quorum: " + strconv.FormatInt(quorumNeeded(), 10) + " votes.\n\n"

	out += "## Members\n\n"
	members.Iterate("", "", func(key string, value any) bool {
		m := value.(*Member)
		if m.Active {
			out += "- " + string(m.Addr) + "\n"
		}
		return false
	})

	out += "\n## Applicants\n\n"
	applicants.Iterate("", "", func(key string, value any) bool {
		a := value.(*Applicant)
		if !a.Admitted {
			out += "- " + string(a.Addr) + " (vouches: " + strconv.FormatInt(a.Vouchers, 10) + "/" + strconv.FormatInt(vouchesNeeded, 10) + ")\n"
		}
		return false
	})

	out += "\n## Proposals\n\n"
	proposals.Iterate("", "", func(key string, value any) bool {
		p := value.(*Proposal)
		out += "### " + p.ID + ": " + p.Title + "\n"
		out += "- Kind: " + p.Kind + "\n"
		out += "- Proposer: " + string(p.Proposer) + "\n"
		out += "- Status: " + statusOf(p) + "\n"
		out += "- Votes: " + strconv.FormatInt(p.YesVotes, 10) + " yes, " +
			strconv.FormatInt(p.NoVotes, 10) + " no\n"
		out += "- Deadline: block " + strconv.FormatInt(p.Deadline, 10) + "\n"
		if p.Kind == KindPayout || p.Kind == KindBounty {
			out += "- Amount: " + strconv.FormatInt(p.Amount, 10) + " ugnot to " + string(p.Recipient) + "\n"
		}
		if p.Kind == KindRemoveMember {
			out += "- Removes: " + string(p.Recipient) + "\n"
		}
		if p.Desc != "" {
			out += "- Description: " + p.Desc + "\n"
		}
		out += "\n"
		return false
	})

	out += "## Bounties\n\n"
	bounties.Iterate("", "", func(key string, value any) bool {
		b := value.(*Bounty)
		out += "### " + b.ID + ": " + b.Title + "\n"
		out += "- Poster: " + string(b.Poster) + "\n"
		out += "- State: " + b.State + "\n"
		out += "- Reward: " + strconv.FormatInt(b.Reward, 10) + " ugnot\n"
		if b.Claimer != "" {
			out += "- Claimer: " + string(b.Claimer) + "\n"
		}
		if b.Submission != "" {
			out += "- Submission: " + b.Submission + "\n"
		}
		if b.Desc != "" {
			out += "- Description: " + b.Desc + "\n"
		}
		out += "\n"
		return false
	})
	return out
}
