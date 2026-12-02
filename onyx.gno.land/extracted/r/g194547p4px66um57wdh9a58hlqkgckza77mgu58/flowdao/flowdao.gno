// Package flowdao is a live on-chain DAO Governance & Treasury realm that
// demonstrates real multi-realm Gno v1.8.0 composability:
//
//   - Imports pure math package `p/flowrail/flowcurve` to validate schedules
//   - Holds native `ugnot` treasury funds on its own realm address
//   - Votes on contributor streaming proposals and executes them by minting a
//     transient canonical Banker (`banker.NewBanker(BankerTypeRealmSend, cur)`)
//     and calling `flowrail.CreateLinearFromRealm(cross(cur), b, ...)`
package flowdao

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowrail/v2"
)

type Proposal struct {
	ID             uint64
	Proposer       address
	Recipient      address
	Amount         int64
	DurationSec    int64
	Cancelable     bool
	CancelWindow   int64 // seconds from execution until cancel window closes (0 = unlimited)
	Memo           string
	Votes          *avl.Tree // voterAddr -> bool
	VoteCount      int
	Executed       bool
	FlowrailStream uint64
	CreatedAt      int64
}

var (
	daoAddr      address
	daoPkgPath   string
	members      = avl.NewTree() // addr -> bool
	memberCount  int
	quorum       int = 1
	proposals    = avl.NewTree() // paddedID -> *Proposal
	nextPropID   uint64
)

func init(cur realm) {
	daoAddr = cur.Address()
	daoPkgPath = cur.PkgPath()
	// Bootstrap creator as initial DAO member with quorum=1 (expandable via AddMember).
	creator := cur.Previous().Address()
	if creator.IsValid() {
		members.Set(creator.String(), true)
		memberCount = 1
	}
}

func padID(id uint64) string {
	raw := strconv.FormatUint(id, 10)
	if len(raw) >= 12 {
		return raw
	}
	return strings.Repeat("0", 12-len(raw)) + raw
}

func assertMember(addr address) {
	if members.Get(addr.String()) == nil {
		panic("flowdao: caller is not a DAO member")
	}
}

// AddMember adds a new council member and optionally updates quorum.
func AddMember(cur realm, member address, newQuorum int) {
	assertMember(cur.Previous().Address())
	if !member.IsValid() {
		panic("flowdao: invalid member address")
	}
	if members.Get(member.String()) == nil {
		members.Set(member.String(), true)
		memberCount++
	}
	if newQuorum > 0 {
		if newQuorum > memberCount {
			panic("flowdao: quorum exceeds member count")
		}
		quorum = newQuorum
	}
}

// FundTreasury accepts native ugnot contributions into the DAO treasury.
func FundTreasury(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("flowdao: direct user call required")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("flowdao: send positive ugnot to fund treasury")
	}
	chain.Emit("TreasuryFunded", "from", cur.Previous().Address().String(), "amount", strconv.FormatInt(sent, 10))
	return sent
}

// TreasuryBalance returns the live ugnot balance held by this DAO realm.
func TreasuryBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(daoAddr, "ugnot")
}

// ProposeStream submits a governance proposal to fund a contributor stream on Flowrail.
// Automatically casts the proposer's vote.
func ProposeStream(
	cur realm,
	recipient address,
	amount, durationSec int64,
	cancelable bool,
	cancelWindowSec int64,
	memo string,
) uint64 {
	proposer := cur.Previous().Address()
	assertMember(proposer)
	if !recipient.IsValid() {
		panic("flowdao: invalid recipient")
	}
	if durationSec < 60 {
		panic("flowdao: duration must be at least 60 seconds")
	}
	now := time.Now().Unix()
	// Composable validation using pure package `flowcurve` BEFORE creating proposal!
	if err := flowcurve.ValidateSpec(flowcurve.CurveSpec{
		Kind:    flowcurve.CurveLinear,
		Deposit: amount,
		Start:   now,
		End:     now + durationSec,
	}); err != nil {
		panic("flowdao: " + err.Error())
	}

	nextPropID++
	p := &Proposal{
		ID:           nextPropID,
		Proposer:     proposer,
		Recipient:    recipient,
		Amount:       amount,
		DurationSec:  durationSec,
		Cancelable:   cancelable,
		CancelWindow: cancelWindowSec,
		Memo:         strings.TrimSpace(memo),
		Votes:        avl.NewTree(),
		VoteCount:    1,
		CreatedAt:    now,
	}
	p.Votes.Set(proposer.String(), true)
	proposals.Set(padID(p.ID), p)

	chain.Emit("ProposalCreated", "id", strconv.FormatUint(p.ID, 10), "recipient", recipient.String(), "amount", strconv.FormatInt(amount, 10))
	return p.ID
}

// Vote records a DAO member's approval vote for proposal `id`.
func Vote(cur realm, id uint64) int {
	voter := cur.Previous().Address()
	assertMember(voter)
	v := proposals.Get(padID(id))
	if v == nil {
		panic("flowdao: proposal not found")
	}
	p := v.(*Proposal)
	if p.Executed {
		panic("flowdao: proposal already executed")
	}
	if p.Votes.Get(voter.String()) != nil {
		panic("flowdao: already voted")
	}
	p.Votes.Set(voter.String(), true)
	p.VoteCount++
	return p.VoteCount
}

// ExecuteProposal executes a quorum-approved proposal by minting a transient
// canonical Banker and calling `flowrail.CreateLinearFromRealm(cross(cur), ...)`!
func ExecuteProposal(cur realm, id uint64) uint64 {
	assertMember(cur.Previous().Address())
	v := proposals.Get(padID(id))
	if v == nil {
		panic("flowdao: proposal not found")
	}
	p := v.(*Proposal)
	if p.Executed {
		panic("flowdao: already executed")
	}
	if p.VoteCount < quorum {
		panic("flowdao: quorum not reached")
	}
	if TreasuryBalance() < p.Amount {
		panic("flowdao: insufficient DAO treasury balance")
	}

	now := time.Now().Unix()
	var deadline int64
	if p.Cancelable && p.CancelWindow > 0 {
		deadline = now + p.CancelWindow
	}

	// Mark executed BEFORE cross-realm call (CEI).
	p.Executed = true

	// Mint transient canonical RealmSend banker and stream directly into Flowrail!
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	streamID := flowrail.CreateLinearFromRealm(
		cross(cur),
		b,
		p.Recipient,
		p.Amount,
		now,
		now+p.DurationSec,
		p.Cancelable,
		deadline,
		true,
		true,
		"[FlowDAO #" + strconv.FormatUint(p.ID, 10) + "] " + p.Memo,
	)
	p.FlowrailStream = streamID

	chain.Emit(
		"ProposalExecuted",
		"proposal_id", strconv.FormatUint(p.ID, 10),
		"flowrail_stream_id", strconv.FormatUint(streamID, 10),
	)
	return streamID
}

// CancelDAOStream allows a DAO member to cancel an executed Flowrail stream
// funded by this DAO (demonstrating full cross-realm lifecycle control).
func CancelDAOStream(cur realm, proposalID uint64) (int64, int64) {
	assertMember(cur.Previous().Address())
	v := proposals.Get(padID(proposalID))
	if v == nil {
		panic("flowdao: proposal not found")
	}
	p := v.(*Proposal)
	if !p.Executed || p.FlowrailStream == 0 {
		panic("flowdao: proposal not executed")
	}
	return flowrail.Cancel(cross(cur), p.FlowrailStream)
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# FlowDAO — Cross-Realm DAO Treasury Powered by Flowrail\n\n")
	b.WriteString("Demonstrates real Gno `v1.8.0` multi-realm composability: votes on contributor grants and opens native `ugnot` streams directly on **Flowrail** using `banker.IsCanonical` capability delegation.\n\n")

	fundURL := txlink.NewLink("FundTreasury").SetSend("5000000ugnot").URL()
	b.WriteString(ufmt.Sprintf(
		"**DAO Treasury Address:** `%s` | **Live Treasury Balance:** `%d ugnot` | **Members:** `%d` | **Quorum:** `%d` | [Fund Treasury (+5 GNOT)](%s)\n\n",
		daoAddr.String(), TreasuryBalance(), memberCount, quorum, fundURL,
	))

	b.WriteString("## Governance Stream Proposals\n\n")
	if nextPropID == 0 {
		b.WriteString("_No proposals yet._\n")
		return b.String()
	}

	tbl := mdtable.Table{
		Headers: []string{"ID", "Memo", "Recipient", "Amount (ugnot)", "Votes", "Status", "Flowrail Stream"},
	}
	proposals.ReverseIterate("", "", func(_ string, val any) bool {
		p := val.(*Proposal)
		idStr := strconv.FormatUint(p.ID, 10)
		status := "Voting"
		streamLink := "-"
		if p.Executed {
			status = "Executed"
			streamLink = ufmt.Sprintf("Stream #%d", p.FlowrailStream)
		} else if p.VoteCount >= quorum {
			execURL := txlink.NewLink("ExecuteProposal").AddArgs("id", idStr).URL()
			status = ufmt.Sprintf("[Execute Now](%s)", execURL)
		}
		tbl.Append([]string{
			"#" + idStr,
			p.Memo,
			p.Recipient.String()[:12] + "...",
			strconv.FormatInt(p.Amount, 10),
			ufmt.Sprintf("%d/%d", p.VoteCount, quorum),
			status,
			streamLink,
		})
		return false
	})
	b.WriteString(tbl.String())
	b.WriteString("\n")
	return b.String()
}
