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
	"gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowrail/v1"
	"gno.land/r/nt/grc20reg/v0"
)

type Proposal struct {
	ID             uint64
	Proposer       address
	AssetKey       string // "ugnot" or canonical grc20reg key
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

// ConfigProposal represents a quorum-gated governance proposal to add/remove a
// DAO council member or update the quorum threshold (prevents single-signer takeover).
type ConfigProposal struct {
	ID         uint64
	Proposer   address
	Target     address
	Add        bool // true = add member, false = remove member (or quorum-only if Target == "")
	NewQuorum  int  // 0 = unchanged
	Memo       string
	Votes      *avl.Tree
	VoteCount  int
	Executed   bool
	CreatedAt  int64
}

// CancelProposal represents a quorum-gated governance proposal to cancel an
// already-executed Flowrail stream (prevents single-member sabotage).
type CancelProposal struct {
	ID         uint64
	Proposer   address
	ProposalID uint64
	Memo       string
	Votes      *avl.Tree
	VoteCount  int
	Executed   bool
	CreatedAt  int64
}

var (
	daoAddr         address
	daoPkgPath      string
	members         = avl.NewTree() // addr -> bool
	memberCount     int
	quorum          int = 1
	proposals       = avl.NewTree() // paddedID -> *Proposal
	nextPropID      uint64
	configProposals = avl.NewTree() // paddedID -> *ConfigProposal
	nextCfgPropID   uint64
	cancelProposals = avl.NewTree() // paddedID -> *CancelProposal
	nextCanPropID   uint64
	streamedInCount         int
	streamedInTotal         int64
	lastHookStream          uint64
	revenueSettlementActive bool = true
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

// countActiveVotes recounts valid approvals strictly against the CURRENT
// DAO member roster so expelled/revoked members can never leave phantom votes.
func countActiveVotes(votes *avl.Tree) int {
	if votes == nil {
		return 0
	}
	active := 0
	votes.Iterate("", "", func(voter string, _ any) bool {
		if members.Get(voter) != nil {
			active++
		}
		return false
	})
	return active
}

// AddMember allows direct council bootstrap ONLY while the DAO is still in its
// initial single-member setup (memberCount == 1 && quorum == 1).
// Once multi-member governance is active (quorum > 1 or memberCount > 1), ALL
// membership and quorum changes MUST pass a quorum-voted ConfigProposal via
// ProposeMemberChange -> VoteConfigProposal -> ExecuteConfigProposal.
func AddMember(cur realm, member address, newQuorum int) {
	assertMember(cur.Previous().Address())
	if memberCount > 1 || quorum > 1 {
		panic("flowdao: multi-member DAO requires ProposeMemberChange + quorum vote")
	}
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

// ProposeMemberChange submits a quorum-gated governance proposal to add/remove
// a member and/or update quorum. Automatically casts the proposer's vote.
func ProposeMemberChange(cur realm, target address, add bool, newQuorum int, memo string) uint64 {
	proposer := cur.Previous().Address()
	assertMember(proposer)
	if target != "" && !target.IsValid() {
		panic("flowdao: invalid target member address")
	}
	if newQuorum < 0 {
		panic("flowdao: invalid quorum")
	}
	nextCfgPropID++
	cp := &ConfigProposal{
		ID:        nextCfgPropID,
		Proposer:  proposer,
		Target:    target,
		Add:       add,
		NewQuorum: newQuorum,
		Memo:      strings.TrimSpace(memo),
		Votes:     avl.NewTree(),
		VoteCount: 1,
		CreatedAt: time.Now().Unix(),
	}
	cp.Votes.Set(proposer.String(), true)
	configProposals.Set(padID(cp.ID), cp)
	chain.Emit("ConfigProposalCreated", "id", strconv.FormatUint(cp.ID, 10), "target", target.String(), "new_quorum", strconv.Itoa(newQuorum))
	return cp.ID
}

// VoteConfigProposal records a DAO member's vote on a membership/quorum config proposal.
func VoteConfigProposal(cur realm, id uint64) int {
	voter := cur.Previous().Address()
	assertMember(voter)
	v := configProposals.Get(padID(id))
	if v == nil {
		panic("flowdao: config proposal not found")
	}
	cp := v.(*ConfigProposal)
	if cp.Executed {
		panic("flowdao: config proposal already executed")
	}
	if cp.Votes.Get(voter.String()) != nil {
		panic("flowdao: already voted on config proposal")
	}
	cp.Votes.Set(voter.String(), true)
	cp.VoteCount++
	return cp.VoteCount
}

// ExecuteConfigProposal applies a quorum-approved membership/quorum change.
func ExecuteConfigProposal(cur realm, id uint64) {
	assertMember(cur.Previous().Address())
	v := configProposals.Get(padID(id))
	if v == nil {
		panic("flowdao: config proposal not found")
	}
	cp := v.(*ConfigProposal)
	if cp.Executed {
		panic("flowdao: config proposal already executed")
	}
	if countActiveVotes(cp.Votes) < quorum {
		panic("flowdao: config proposal quorum not reached")
	}
	cp.Executed = true

	if cp.Target != "" {
		if cp.Add {
			if members.Get(cp.Target.String()) == nil {
				members.Set(cp.Target.String(), true)
				memberCount++
			}
		} else {
			if members.Get(cp.Target.String()) != nil {
				if memberCount <= 1 {
					panic("flowdao: cannot remove final DAO member")
				}
				members.Remove(cp.Target.String())
				memberCount--
			}
		}
	}
	if cp.NewQuorum > 0 {
		if cp.NewQuorum > memberCount {
			panic("flowdao: quorum exceeds member count")
		}
		quorum = cp.NewQuorum
	}
	if quorum > memberCount {
		quorum = memberCount
	}
	chain.Emit("ConfigProposalExecuted", "id", strconv.FormatUint(cp.ID, 10), "members", strconv.Itoa(memberCount), "quorum", strconv.Itoa(quorum))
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

// TreasuryGRC20Balance returns the live GRC20 token balance held by this DAO realm.
func TreasuryGRC20Balance(assetKey string) int64 {
	tok := grc20reg.Get(strings.TrimSpace(assetKey))
	if tok == nil {
		return 0
	}
	return tok.BalanceOf(daoAddr)
}

// TreasuryAddress returns this DAO realm's custody address for funding with ugnot or GRC20 tokens.
func TreasuryAddress() address {
	return daoAddr
}

// EnableRevenueHook enables permissionless cross-realm revenue stream settlement into FlowDAO.
func EnableRevenueHook(cur realm) {
	assertMember(cur.Previous().Address())
	revenueSettlementActive = true
	chain.Emit("DAORevenueSettlementEnabled", "dao", daoAddr.String())
}

// DisableRevenueHook pauses permissionless cross-realm revenue stream settlement into FlowDAO.
func DisableRevenueHook(cur realm) {
	assertMember(cur.Previous().Address())
	revenueSettlementActive = false
	chain.Emit("DAORevenueSettlementDisabled", "dao", daoAddr.String())
}

// ClaimRevenueStream is a pull-safe, permissionless cross-realm settlement entrypoint:
// any caller can trigger FlowDAO to pull accrued vested funds from an incoming Flowrail stream
// addressed to `daoAddr`, atomically recording treasury revenue accounting on-chain with zero
// arbitrary callback reentrancy surface.
func ClaimRevenueStream(cur realm, streamID uint64) int64 {
	if !revenueSettlementActive {
		panic("flowdao: revenue stream settlement is disabled")
	}
	s := flowrail.GetStream(streamID)
	if s.Recipient != daoAddr {
		panic("flowdao: stream recipient is not this DAO treasury")
	}
	amount := flowrail.WithdrawMax(cross(cur), streamID)
	streamedInCount++
	streamedInTotal += amount
	lastHookStream = streamID
	chain.Emit(
		"DAORevenueStreamReceived",
		"stream_id", strconv.FormatUint(streamID, 10),
		"asset", s.AssetKey,
		"amount", strconv.FormatInt(amount, 10),
	)
	return amount
}

// StreamedRevenueStats returns (settlementCount, totalAmountReceived, lastStreamID) settled into FlowDAO.
func StreamedRevenueStats() (int, int64, uint64) {
	return streamedInCount, streamedInTotal, lastHookStream
}

// ProposeStream submits a governance proposal to fund a native ugnot contributor stream on Flowrail.
// Automatically casts the proposer's vote.
func ProposeStream(
	cur realm,
	recipient address,
	amount, durationSec int64,
	cancelable bool,
	cancelWindowSec int64,
	memo string,
) uint64 {
	return proposeInternal(cur.Previous().Address(), "ugnot", recipient, amount, durationSec, cancelable, cancelWindowSec, memo)
}

// ProposeGRC20Stream submits a governance proposal to fund a GRC20 stablecoin/token
// contributor stream on Flowrail from this DAO's multi-asset treasury.
func ProposeGRC20Stream(
	cur realm,
	assetKey string,
	recipient address,
	amount, durationSec int64,
	cancelable bool,
	cancelWindowSec int64,
	memo string,
) uint64 {
	key := strings.TrimSpace(assetKey)
	if key == "" || key == "ugnot" || grc20reg.Get(key) == nil {
		panic("flowdao: unregistered GRC20 asset")
	}
	return proposeInternal(cur.Previous().Address(), key, recipient, amount, durationSec, cancelable, cancelWindowSec, memo)
}

func proposeInternal(
	proposer address,
	assetKey string,
	recipient address,
	amount, durationSec int64,
	cancelable bool,
	cancelWindowSec int64,
	memo string,
) uint64 {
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
		AssetKey:     assetKey,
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

	chain.Emit("ProposalCreated", "id", strconv.FormatUint(p.ID, 10), "asset", assetKey, "recipient", recipient.String(), "amount", strconv.FormatInt(amount, 10))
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

// ExecuteProposal executes a quorum-approved proposal on Flowrail:
//   - Native ugnot: mints a transient canonical Banker and calls `flowrail.CreateLinearFromRealm`
//   - GRC20 token: approves `flowrail.RealmAddress()` via RealmTeller and calls `flowrail.CreateLinearGRC20FromRealm`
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
	if countActiveVotes(p.Votes) < quorum {
		panic("flowdao: quorum not reached")
	}

	isNative := p.AssetKey == "" || p.AssetKey == "ugnot"
	if isNative {
		if TreasuryBalance() < p.Amount {
			panic("flowdao: insufficient DAO treasury balance")
		}
	} else {
		if TreasuryGRC20Balance(p.AssetKey) < p.Amount {
			panic("flowdao: insufficient DAO GRC20 treasury balance")
		}
	}

	now := time.Now().Unix()
	var deadline int64
	if p.Cancelable && p.CancelWindow > 0 {
		deadline = now + p.CancelWindow
	}

	// Mark executed BEFORE cross-realm call (CEI).
	p.Executed = true
	memo := "[FlowDAO #" + strconv.FormatUint(p.ID, 10) + "] " + p.Memo

	var streamID uint64
	if isNative {
		// Mint transient canonical RealmSend banker and stream directly into Flowrail!
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		streamID = flowrail.CreateLinearFromRealm(
			cross(cur),
			b,
			p.Recipient,
			p.Amount,
			now,
			now+p.DurationSec,
			p.Cancelable,
			deadline,
			p.Cancelable, // irrevocable grants are strictly non-pausable (AAA collateral eligible)
			true,
			memo,
		)
	} else {
		tok := grc20reg.Get(p.AssetKey)
		if tok == nil {
			panic("flowdao: unregistered GRC20 asset")
		}
		if err := tok.RealmTeller(0, cur).Approve(0, cur, flowrail.RealmAddress(), p.Amount); err != nil {
			panic("flowdao: GRC20 approve failed: " + err.Error())
		}
		streamID = flowrail.CreateLinearGRC20FromRealm(
			cross(cur),
			p.AssetKey,
			p.Recipient,
			p.Amount,
			now,
			now+p.DurationSec,
			p.Cancelable,
			deadline,
			p.Cancelable, // irrevocable grants are strictly non-pausable (AAA collateral eligible)
			true,
			memo,
		)
	}
	p.FlowrailStream = streamID

	chain.Emit(
		"ProposalExecuted",
		"proposal_id", strconv.FormatUint(p.ID, 10),
		"asset", p.AssetKey,
		"flowrail_stream_id", strconv.FormatUint(streamID, 10),
	)
	return streamID
}

// CancelDAOStream allows direct stream cancellation ONLY while in single-member
// bootstrap mode (memberCount == 1 && quorum == 1). In multi-member governance,
// cancellation MUST pass a quorum vote via ProposeCancelStream -> VoteCancelProposal -> ExecuteCancelProposal.
func CancelDAOStream(cur realm, proposalID uint64) (int64, int64) {
	assertMember(cur.Previous().Address())
	if memberCount > 1 || quorum > 1 {
		panic("flowdao: multi-member DAO requires ProposeCancelStream + quorum vote")
	}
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

// ProposeCancelStream submits a quorum-gated proposal to cancel an executed DAO stream.
func ProposeCancelStream(cur realm, proposalID uint64, memo string) uint64 {
	proposer := cur.Previous().Address()
	assertMember(proposer)
	v := proposals.Get(padID(proposalID))
	if v == nil {
		panic("flowdao: proposal not found")
	}
	p := v.(*Proposal)
	if !p.Executed || p.FlowrailStream == 0 {
		panic("flowdao: proposal not executed")
	}
	nextCanPropID++
	cp := &CancelProposal{
		ID:         nextCanPropID,
		Proposer:   proposer,
		ProposalID: proposalID,
		Memo:       strings.TrimSpace(memo),
		Votes:      avl.NewTree(),
		VoteCount:  1,
		CreatedAt:  time.Now().Unix(),
	}
	cp.Votes.Set(proposer.String(), true)
	cancelProposals.Set(padID(cp.ID), cp)
	chain.Emit("CancelProposalCreated", "id", strconv.FormatUint(cp.ID, 10), "proposal_id", strconv.FormatUint(proposalID, 10))
	return cp.ID
}

// VoteCancelProposal records a DAO member's approval vote to cancel an executed stream.
func VoteCancelProposal(cur realm, id uint64) int {
	voter := cur.Previous().Address()
	assertMember(voter)
	v := cancelProposals.Get(padID(id))
	if v == nil {
		panic("flowdao: cancel proposal not found")
	}
	cp := v.(*CancelProposal)
	if cp.Executed {
		panic("flowdao: cancel proposal already executed")
	}
	if cp.Votes.Get(voter.String()) != nil {
		panic("flowdao: already voted on cancel proposal")
	}
	cp.Votes.Set(voter.String(), true)
	cp.VoteCount++
	return countActiveVotes(cp.Votes)
}

// ExecuteCancelProposal executes a quorum-approved stream cancellation on Flowrail.
func ExecuteCancelProposal(cur realm, id uint64) (int64, int64) {
	assertMember(cur.Previous().Address())
	v := cancelProposals.Get(padID(id))
	if v == nil {
		panic("flowdao: cancel proposal not found")
	}
	cp := v.(*CancelProposal)
	if cp.Executed {
		panic("flowdao: cancel proposal already executed")
	}
	if countActiveVotes(cp.Votes) < quorum {
		panic("flowdao: cancel proposal quorum not reached")
	}
	pv := proposals.Get(padID(cp.ProposalID))
	if pv == nil {
		panic("flowdao: target proposal not found")
	}
	p := pv.(*Proposal)
	if !p.Executed || p.FlowrailStream == 0 {
		panic("flowdao: target proposal not executed")
	}
	cp.Executed = true
	claimable, refunded := flowrail.Cancel(cross(cur), p.FlowrailStream)
	chain.Emit("CancelProposalExecuted", "id", strconv.FormatUint(cp.ID, 10), "stream_id", strconv.FormatUint(p.FlowrailStream, 10))
	return claimable, refunded
}

func escapeJSON(in string) string {
	var b strings.Builder
	for i := 0; i < len(in); i++ {
		c := in[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteByte(' ')
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

// GetDAOStateJSON returns deterministic structured JSON for SDK/Web clients
// (eliminating brittle Markdown scraping).
func GetDAOStateJSON() string {
	var pb strings.Builder
	pb.WriteByte('[')
	first := true
	proposals.ReverseIterate("", "", func(_ string, val any) bool {
		p := val.(*Proposal)
		if !first {
			pb.WriteByte(',')
		}
		first = false
		activeVotes := countActiveVotes(p.Votes)
		status := "Voting"
		if p.Executed {
			status = "Executed"
		} else if activeVotes >= quorum {
			status = "Ready"
		}
		assetKey := p.AssetKey
		if assetKey == "" {
			assetKey = "ugnot"
		}
		pb.WriteString(ufmt.Sprintf(
			`{"id":%d,"memo":"%s","assetKey":"%s","recipient":"%s","amount":"%d","votes":"%d/%d","status":"%s","streamId":%d}`,
			p.ID, escapeJSON(p.Memo), escapeJSON(assetKey), p.Recipient.String(), p.Amount, activeVotes, quorum, status, p.FlowrailStream,
		))
		return false
	})
	pb.WriteByte(']')

	return ufmt.Sprintf(
		`{"daoPkgPath":"%s","treasuryAddr":"%s","treasuryBalanceUgnot":"%d","members":%d,"quorum":%d,"hookActive":%t,"streamedInCount":%d,"streamedInTotal":"%d","proposals":%s}`,
		escapeJSON(daoPkgPath), daoAddr.String(), TreasuryBalance(), memberCount, quorum,
		revenueSettlementActive, streamedInCount, streamedInTotal, pb.String(),
	)
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# FlowDAO — Cross-Realm DAO Treasury Powered by Flowrail\n\n")
	b.WriteString("Demonstrates real Gno `v1.8.0` multi-realm composability: votes on contributor grants and opens native `ugnot` streams directly on **Flowrail** using `banker.IsCanonical` capability delegation.\n\n")

	fundURL := txlink.NewLink("FundTreasury").SetSend("5000000ugnot").URL()
	propURL := txlink.NewLink("ProposeStream").
		AddArgs("recipient", "g1...").
		AddArgs("amount", "1000000").
		AddArgs("durationSec", "604800").
		AddArgs("cancelable", "true").
		AddArgs("cancelWindowSec", "259200").
		AddArgs("memo", "Contributor Grant").
		URL()
	b.WriteString(ufmt.Sprintf(
		"**DAO Treasury Address:** `%s` | **Live Treasury Balance:** `%d ugnot` | **Members:** `%d` | **Quorum:** `%d` | **Revenue Rail:** `%t` (`%d` settlements / `%d` ugnot) | [Fund Treasury (+5 GNOT)](%s) | [+ Propose Stream](%s)\n\n",
		daoAddr.String(), TreasuryBalance(), memberCount, quorum, revenueSettlementActive, streamedInCount, streamedInTotal, fundURL, propURL,
	))

	b.WriteString("## Governance Stream Proposals\n\n")
	if nextPropID == 0 {
		b.WriteString("_No proposals yet._\n")
		return b.String()
	}

	tbl := mdtable.Table{
		Headers: []string{"ID", "Memo", "Asset", "Recipient", "Amount", "Votes", "Status", "Flowrail Stream"},
	}
	proposals.ReverseIterate("", "", func(_ string, val any) bool {
		p := val.(*Proposal)
		idStr := strconv.FormatUint(p.ID, 10)
		assetLabel := "GNOT"
		if p.AssetKey != "" && p.AssetKey != "ugnot" {
			if tok := grc20reg.Get(p.AssetKey); tok != nil {
				assetLabel = tok.GetSymbol()
			} else {
				assetLabel = p.AssetKey
			}
		}
		activeVotes := countActiveVotes(p.Votes)
		status := "Voting"
		streamLink := "-"
		if p.Executed {
			status = "Executed"
			flowrailWebPath := "/" + strings.TrimPrefix(flowrail.RealmPkgPath(), "gno.land/")
			streamLink = ufmt.Sprintf("[Stream #%d](%s:stream/%d)", p.FlowrailStream, flowrailWebPath, p.FlowrailStream)
		} else if activeVotes >= quorum {
			execURL := txlink.NewLink("ExecuteProposal").AddArgs("id", idStr).URL()
			status = ufmt.Sprintf("[Execute Now](%s)", execURL)
		}
		tbl.Append([]string{
			"#" + idStr,
			p.Memo,
			assetLabel,
			p.Recipient.String()[:12] + "...",
			strconv.FormatInt(p.Amount, 10),
			ufmt.Sprintf("%d/%d", activeVotes, quorum),
			status,
			streamLink,
		})
		return false
	})
	b.WriteString(tbl.String())
	b.WriteString("\n")
	return b.String()
}
