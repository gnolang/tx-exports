// Package steward_agent is an Interrealm v2 autonomous bounty-ops consumer
// realm that holds 0 coins and 0 raw Banker instances of its own.
//
// It executes bounded payouts exclusively by crossing into Steward via
// cross(cur) under an explicit Vault Mandate assigned to this realm's address.
package steward_agent

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math/overflow"
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/r/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward"
)

const (
	defaultAdmin    = address("g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94")
	stewardPkgPath  = "gno.land/r/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward"
	agentDefaultPkg = "gno.land/r/g19ur47avyuu8k0avrdr9khcj79lwdaxhjdtpp94/steward_agent"
)

const EventAgentPayout = "StewardAgentPayout"

type PayoutRecord struct {
	Height     int64
	Recipient  address
	Amount     int64
	TaskRef    string
	ProposalID uint64
}

var (
	owner         = ownable.NewWithAddress(defaultAdmin)
	agentAddr     address
	vaultID       uint64
	mandateID     uint64
	configured    bool
	totalExecuted int64
	totalQueued   int64
	records       []PayoutRecord
)

func init(cur realm) {
	if cur.Previous().IsUserCall() && cur.Previous().Address().IsValid() {
		owner = ownable.NewWithAddress(cur.Previous().Address())
	}
	agentAddr = cur.Address()
}

// Configure binds this autonomous agent realm to a Steward vault & mandate.
func Configure(cur realm, vid uint64, mid uint64) {
	if !cur.IsCurrent() {
		panic("steward_agent: invalid realm")
	}
	owner.AssertOwnedBy(cur.Previous().Address())
	if vid == 0 || mid == 0 {
		panic("steward_agent: vaultID and mandateID must be non-zero")
	}
	vaultID = vid
	mandateID = mid
	configured = true
}

// TransferAgentOwnership transfers control of this agent realm to newOwner.
func TransferAgentOwnership(cur realm, newOwner address) {
	if !cur.IsCurrent() {
		panic("steward_agent: invalid realm")
	}
	if err := owner.TransferOwnership(0, cur, newOwner); err != nil {
		panic(err.Error())
	}
}

// AgentAddress returns the package address of this consumer realm
// (pass this address as `delegate` when calling steward.CreateMandate).
func AgentAddress() address {
	if agentAddr.IsValid() {
		return agentAddr
	}
	return chain.PackageAddress(agentDefaultPkg)
}

// QuotePayout runs a read-only Steward pre-flight policy check for this agent.
func QuotePayout(recipient address, amount int64) string {
	if !configured {
		return `{"allowed":false,"action":"DENY","reason":"agent not configured"}`
	}
	return steward.QuoteSpend(vaultID, mandateID, AgentAddress(), recipient, amount)
}

// PayoutBounty crosses into Steward using cross(cur) to execute (or timelock-queue)
// a policy-bounded payout without holding any coins on the agent realm itself.
func PayoutBounty(cur realm, recipient address, amount int64, taskRef string) uint64 {
	if !cur.IsCurrent() {
		panic("steward_agent: invalid realm")
	}
	owner.AssertOwnedBy(cur.Previous().Address())
	if !configured {
		panic("steward_agent: agent not configured")
	}
	taskRef = strings.TrimSpace(taskRef)
	if taskRef == "" {
		panic("steward_agent: taskRef required")
	}

	// Interrealm v2 cross(cur) call into Steward: Steward sees cur.Previous()
	// equal to steward_agent's realm address and enforces this agent's Mandate.
	propID := steward.Spend(cross(cur), vaultID, mandateID, recipient, amount, taskRef)

	if propID == 0 {
		totalExecuted = overflow.Add64p(totalExecuted, amount)
	} else {
		totalQueued = overflow.Add64p(totalQueued, amount)
	}
	records = append(records, PayoutRecord{
		Height:     runtime.ChainHeight(),
		Recipient:  recipient,
		Amount:     amount,
		TaskRef:    taskRef,
		ProposalID: propID,
	})

	chain.Emit(EventAgentPayout,
		"vault_id", strconv.FormatUint(vaultID, 10),
		"mandate_id", strconv.FormatUint(mandateID, 10),
		"recipient", recipient.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
		"proposal_id", strconv.FormatUint(propID, 10),
	)
	return propID
}

// Render serves the gnoweb status view proving 0-balance Interrealm v2 execution.
func Render(_ string) string {
	rb := banker.NewReadonlyBanker()
	selfAddr := AgentAddress()
	selfBal := rb.GetCoins(selfAddr)
	balStr := "0ugnot"
	if len(selfBal) > 0 {
		balStr = selfBal.String()
	}

	stewardRel := "/" + strings.TrimPrefix(stewardPkgPath, runtime.ChainDomain()+"/")
	_ = unsafe.CurrentRealm()

	var sb strings.Builder
	sb.WriteString(md.H1("Steward Agent — Zero-Custody Autonomous Bounty Operator"))
	sb.WriteString(md.Paragraph("Demonstrates Interrealm v2 (`cross(cur)`) execution: this realm holds **0 coins** and **0 Bankers** of its own, disbursing bounties strictly inside its Steward Vault Mandate."))
	sb.WriteString(md.Paragraph(
		md.Link("Open Steward Vaults", stewardRel) + " · " +
			md.Link("Configure Agent", txlink.NewLink("Configure").AddArgs("vid", "1", "mid", "1").URL()) + " · " +
			md.Link("Trigger Bounty Payout", txlink.NewLink("PayoutBounty").URL()),
	))

	cfgStr := "NOT CONFIGURED"
	if configured {
		cfgStr = "Vault #" + strconv.FormatUint(vaultID, 10) + " / Mandate #" + strconv.FormatUint(mandateID, 10)
	}

	sb.WriteString(md.ColumnsN([]string{
		md.Bold("Agent Realm Balance") + "\n\n" + sanitize.InlineCode(balStr),
		md.Bold("Agent Delegate Address") + "\n\n" + sanitize.InlineCode(selfAddr.String()),
		md.Bold("Linked Mandate") + "\n\n" + cfgStr,
		md.Bold("Executed / Queued") + "\n\n" + strconv.FormatInt(totalExecuted, 10) + " / " + strconv.FormatInt(totalQueued, 10) + " ugnot",
	}, 4, false))
	sb.WriteString("\n")

	if configured {
		sb.WriteString(md.H2("Live Steward Vault Snapshot"))
		sb.WriteString(md.LanguageCodeBlock("json", steward.VaultJSON(vaultID)))
		sb.WriteString("\n\n")
	}

	sb.WriteString(md.H2("Recent Cross-Realm Payouts"))
	if len(records) == 0 {
		sb.WriteString(md.Paragraph("No cross-realm payouts executed yet."))
		return sb.String()
	}

	sb.WriteString("| Height | Recipient | Amount (ugnot) | Mode | Task Ref |\n")
	sb.WriteString("|---:|---|---:|---|---|\n")
	for i := len(records) - 1; i >= 0; i-- {
		rec := records[i]
		mode := "EXECUTED"
		if rec.ProposalID > 0 {
			mode = "TIMELOCK #" + strconv.FormatUint(rec.ProposalID, 10)
		}
		sb.WriteString("| " + strconv.FormatInt(rec.Height, 10) +
			" | " + sanitize.TableCell(rec.Recipient.String()) +
			" | " + strconv.FormatInt(rec.Amount, 10) +
			" | " + mode +
			" | " + sanitize.TableCell(rec.TaskRef) + " |\n")
	}
	return sb.String()
}
