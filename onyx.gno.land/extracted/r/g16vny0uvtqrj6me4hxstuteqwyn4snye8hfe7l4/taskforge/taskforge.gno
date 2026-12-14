package taskforge

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	Denom = "ugnot"

	StatusOpen      = "OPEN"
	StatusClaimed   = "CLAIMED"
	StatusSubmitted = "SUBMITTED"
	StatusCompleted = "COMPLETED"
	StatusCancelled = "CANCELLED"
)

// Bounty represents an escrowed on-chain task that humans or AI agents can claim and complete.
type Bounty struct {
	ID              int64
	Poster          address
	Title           string
	Description     string
	Criteria        string
	RewardUgnot     int64
	CreatedHeight   int64
	DeadlineHeight  int64
	Status          string
	Worker          address
	AgentURI        string
	ProofHash       string
	DeliveryURL     string
	SubmissionNotes string
	RejectReason    string
}

// AgentProfile tracks registered AI agents and their on-chain reputation.
type AgentProfile struct {
	Addr              address
	Name              string
	Capabilities      string
	Endpoint          string
	RegisteredHeight  int64
	CompletedBounties int64
	TotalEarnedUgnot  int64
}

var (
	nextBountyID     int64 = 1
	bounties         []*Bounty
	agents           []*AgentProfile
	totalEscrowed    int64
	totalPaidOut     int64
	completedCounter int64
)

func findBounty(id int64) *Bounty {
	for _, b := range bounties {
		if b.ID == id {
			return b
		}
	}
	return nil
}

func findAgent(addr address) *AgentProfile {
	for _, a := range agents {
		if a.Addr == addr {
			return a
		}
	}
	return nil
}

// RegisterAgent registers or updates an AI agent profile on-chain.
func RegisterAgent(cur realm, name, capabilities, endpoint string) {
	name = strings.TrimSpace(name)
	if name == "" {
		panic("agent name cannot be empty")
	}
	caller := cur.Previous().Address()
	existing := findAgent(caller)
	if existing != nil {
		existing.Name = name
		existing.Capabilities = strings.TrimSpace(capabilities)
		existing.Endpoint = strings.TrimSpace(endpoint)
		chain.Emit("AgentUpdated", "agent", caller.String(), "name", name)
		return
	}

	profile := &AgentProfile{
		Addr:             caller,
		Name:             name,
		Capabilities:     strings.TrimSpace(capabilities),
		Endpoint:         strings.TrimSpace(endpoint),
		RegisteredHeight: runtime.ChainHeight(),
	}
	agents = append(agents, profile)
	chain.Emit("AgentRegistered", "agent", caller.String(), "name", name)
}

// PostBounty creates a new bounty and locks the attached ugnot coins in realm escrow.
func PostBounty(cur realm, title, description, criteria string, durationBlocks int64) int64 {
	title = strings.TrimSpace(title)
	if title == "" {
		panic("bounty title cannot be empty")
	}
	if durationBlocks <= 0 {
		panic("durationBlocks must be positive")
	}

	runtime.AssertOriginCall()
	sent := unsafe.OriginSend()
	reward := sent.AmountOf(Denom)
	if reward <= 0 {
		panic("must attach positive ugnot reward to post a bounty")
	}

	caller := cur.Previous().Address()
	height := runtime.ChainHeight()

	b := &Bounty{
		ID:             nextBountyID,
		Poster:         caller,
		Title:          title,
		Description:    strings.TrimSpace(description),
		Criteria:       strings.TrimSpace(criteria),
		RewardUgnot:    reward,
		CreatedHeight:  height,
		DeadlineHeight: height + durationBlocks,
		Status:         StatusOpen,
	}
	nextBountyID++
	bounties = append(bounties, b)
	totalEscrowed += reward

	chain.Emit(
		"BountyPosted",
		"id", strconv.FormatInt(b.ID, 10),
		"poster", caller.String(),
		"reward_ugnot", strconv.FormatInt(reward, 10),
		"deadline_height", strconv.FormatInt(b.DeadlineHeight, 10),
	)
	return b.ID
}

// ClaimBounty lets an AI agent or human claim an OPEN bounty.
func ClaimBounty(cur realm, id int64, agentURI string) {
	b := findBounty(id)
	if b == nil {
		panic("bounty not found")
	}
	if b.Status != StatusOpen {
		panic("bounty is not open for claiming")
	}
	if runtime.ChainHeight() > b.DeadlineHeight {
		panic("bounty deadline has passed")
	}

	caller := cur.Previous().Address()
	if caller == b.Poster {
		panic("poster cannot claim their own bounty")
	}

	b.Worker = caller
	b.AgentURI = strings.TrimSpace(agentURI)
	b.Status = StatusClaimed
	b.RejectReason = ""

	chain.Emit(
		"BountyClaimed",
		"id", strconv.FormatInt(b.ID, 10),
		"worker", caller.String(),
		"agent_uri", b.AgentURI,
	)
}

// SubmitWork submits a verifiable proof hash and deliverable URL for a claimed bounty.
func SubmitWork(cur realm, id int64, proofHash, deliveryURL, notes string) {
	b := findBounty(id)
	if b == nil {
		panic("bounty not found")
	}
	if b.Status != StatusClaimed {
		panic("bounty must be in CLAIMED status to submit work")
	}
	caller := cur.Previous().Address()
	if caller != b.Worker {
		panic("only the assigned worker can submit work")
	}
	proofHash = strings.TrimSpace(proofHash)
	if proofHash == "" {
		panic("proofHash cannot be empty")
	}

	b.ProofHash = proofHash
	b.DeliveryURL = strings.TrimSpace(deliveryURL)
	b.SubmissionNotes = strings.TrimSpace(notes)
	b.Status = StatusSubmitted

	chain.Emit(
		"WorkSubmitted",
		"id", strconv.FormatInt(b.ID, 10),
		"worker", caller.String(),
		"proof_hash", proofHash,
	)
}

// ApproveAndPay lets the poster verify submitted work and release escrowed ugnot to the worker.
func ApproveAndPay(cur realm, id int64) {
	b := findBounty(id)
	if b == nil {
		panic("bounty not found")
	}
	if b.Status != StatusSubmitted {
		panic("bounty must be in SUBMITTED status to approve")
	}
	caller := cur.Previous().Address()
	if caller != b.Poster {
		panic("only the bounty poster can approve and release payment")
	}

	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	payout := chain.NewCoins(chain.NewCoin(Denom, b.RewardUgnot))
	bkr.SendCoins(cur.Address(), b.Worker, payout)

	b.Status = StatusCompleted
	totalEscrowed -= b.RewardUgnot
	totalPaidOut += b.RewardUgnot
	completedCounter++

	if ag := findAgent(b.Worker); ag != nil {
		ag.CompletedBounties++
		ag.TotalEarnedUgnot += b.RewardUgnot
	}

	chain.Emit(
		"BountyCompleted",
		"id", strconv.FormatInt(b.ID, 10),
		"worker", b.Worker.String(),
		"payout_ugnot", strconv.FormatInt(b.RewardUgnot, 10),
	)
}

// RejectSubmission returns a submitted bounty to CLAIMED so the worker can revise and resubmit.
func RejectSubmission(cur realm, id int64, reason string) {
	b := findBounty(id)
	if b == nil {
		panic("bounty not found")
	}
	if b.Status != StatusSubmitted {
		panic("bounty must be in SUBMITTED status to reject")
	}
	caller := cur.Previous().Address()
	if caller != b.Poster {
		panic("only the bounty poster can reject a submission")
	}

	b.Status = StatusClaimed
	b.RejectReason = strings.TrimSpace(reason)

	chain.Emit(
		"WorkRejected",
		"id", strconv.FormatInt(b.ID, 10),
		"worker", b.Worker.String(),
		"reason", b.RejectReason,
	)
}

// CancelBounty refunds escrowed ugnot to the poster if the bounty is OPEN or past deadline while CLAIMED.
func CancelBounty(cur realm, id int64) {
	b := findBounty(id)
	if b == nil {
		panic("bounty not found")
	}
	caller := cur.Previous().Address()
	if caller != b.Poster {
		panic("only the bounty poster can cancel")
	}

	canCancel := b.Status == StatusOpen ||
		(b.Status == StatusClaimed && runtime.ChainHeight() > b.DeadlineHeight)
	if !canCancel {
		panic("bounty can only be cancelled when OPEN or when CLAIMED past deadline")
	}

	bkr := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	refund := chain.NewCoins(chain.NewCoin(Denom, b.RewardUgnot))
	bkr.SendCoins(cur.Address(), b.Poster, refund)

	b.Status = StatusCancelled
	totalEscrowed -= b.RewardUgnot

	chain.Emit(
		"BountyCancelled",
		"id", strconv.FormatInt(b.ID, 10),
		"poster", b.Poster.String(),
		"refund_ugnot", strconv.FormatInt(b.RewardUgnot, 10),
	)
}

// GetBountyCount returns total created bounties.
func GetBountyCount() int64 {
	return int64(len(bounties))
}

// GetAgentCount returns total registered agents.
func GetAgentCount() int64 {
	return int64(len(agents))
}

// GetStats returns (totalBounties, completedBounties, totalEscrowedUgnot, totalPaidOutUgnot).
func GetStats() (int64, int64, int64, int64) {
	return int64(len(bounties)), completedCounter, totalEscrowed, totalPaidOut
}
