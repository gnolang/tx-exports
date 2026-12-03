package guild2

import (
	"strconv"

	"chain"
	"chain/banker"
	"chain/runtime"

	avl "gno.land/p/nt/avl/v0"
)

const (
	votingPeriodBlocks int64 = 1000 // voting window, in blocks
	quorumVotes        int64 = 2    // minimum total votes for a proposal to pass
)

type Member struct {
	Addr     address
	JoinedAt int64 // block height
}

type Proposal struct {
	ID        string
	Title     string
	Desc      string
	Proposer  address
	Recipient address
	Amount    int64 // in ugnot
	YesVotes  int64
	NoVotes   int64
	Deadline  int64 // block height when voting closes
	Executed  bool
}

var (
	members   avl.Tree // address (string) -> *Member
	proposals avl.Tree // proposal ID -> *Proposal
	votes     avl.Tree // "<proposalID>|<address>" -> bool (true = yes)
	nextID    int64
)

// ---------- helpers ----------

func isMember(addr address) bool {
	return members.Get(string(addr)) != nil
}

func assertMember(addr address) {
	if !isMember(addr) {
		panic("caller is not a guild member")
	}
}

func getProposal(id string) *Proposal {
	v := proposals.Get(id)
	if v == nil {
		panic("proposal not found: " + id)
	}
	return v.(*Proposal)
}

// caller returns the address of the direct caller of a crossing function.
// All user-facing functions are crossing (they take `cur realm`), because
// v1.8.1 only allows MsgCall on crossing functions: a non-crossing function
// cannot be called with `gnokey maketx call` ("function Join is non-crossing
// and cannot be called with MsgCall"). The caller is the previous realm, and
// only direct user calls are accepted.
func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls")
	}
	return cur.Previous().Address()
}

// ---------- write functions ----------

// Join adds the caller as a guild member.
func Join(cur realm) {
	m := caller(cur)
	if isMember(m) {
		panic("already a member")
	}
	members.Set(string(m), &Member{Addr: m, JoinedAt: runtime.ChainHeight()})
}

// Propose creates a payout proposal. Only members can propose.
func Propose(cur realm, title, desc string, recipient address, amount int64) string {
	m := caller(cur)
	assertMember(m)

	if title == "" {
		panic("title required")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}

	nextID++
	id := strconv.FormatInt(nextID, 10)
	proposals.Set(id, &Proposal{
		ID:        id,
		Title:     title,
		Desc:      desc,
		Proposer:  m,
		Recipient: recipient,
		Amount:    amount,
		Deadline:  runtime.ChainHeight() + votingPeriodBlocks,
	})
	return id
}

// Vote records a yes or no vote. One vote per member per proposal.
func Vote(cur realm, id string, yes bool) {
	m := caller(cur)
	assertMember(m)

	p := getProposal(id)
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
}

// Execute pays out a passed proposal after voting closes. Anyone can call it.
// The cur realm parameter is required by the v1.8.1 banker API: the realm
// banker is created from the calling realm, and gnokey fills cur in
// automatically for maketx call, so the CLI call stays Execute(<id>).
func Execute(cur realm, id string) {
	p := getProposal(id)
	if runtime.ChainHeight() <= p.Deadline {
		panic("voting still open")
	}
	if p.Executed {
		panic("already executed")
	}
	if p.YesVotes+p.NoVotes < quorumVotes {
		panic("quorum not reached")
	}
	if p.YesVotes <= p.NoVotes {
		panic("proposal did not pass")
	}

	// Mark executed before transferring (checks-effects-interactions).
	p.Executed = true

	// Send funds from the realm treasury to the recipient.
	banker := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	banker.SendCoins(realmAddr, p.Recipient, chain.Coins{chain.Coin{Denom: "ugnot", Amount: p.Amount}})
}

// ---------- read functions ----------

// Render returns Markdown for gno.land: members and proposals.
// Verified: Iterate(start, end, cb) where returning true STOPS iteration.
func Render(path string) string {
	out := "# Guild\n\n## Members\n\n"
	members.Iterate("", "", func(key string, value any) bool {
		m := value.(*Member)
		out += "- " + string(m.Addr) + "\n"
		return false
	})

	out += "\n## Proposals\n\n"
	proposals.Iterate("", "", func(key string, value any) bool {
		p := value.(*Proposal)
		status := "open"
		if p.Executed {
			status = "executed"
		} else if runtime.ChainHeight() > p.Deadline {
			status = "closed"
		}
		out += "### " + p.ID + ": " + p.Title + "\n"
		out += "- Status: " + status + "\n"
		out += "- Amount: " + strconv.FormatInt(p.Amount, 10) + " ugnot to " + string(p.Recipient) + "\n"
		out += "- Votes: " + strconv.FormatInt(p.YesVotes, 10) + " yes, " + strconv.FormatInt(p.NoVotes, 10) + " no\n\n"
		return false
	})
	return out
}
