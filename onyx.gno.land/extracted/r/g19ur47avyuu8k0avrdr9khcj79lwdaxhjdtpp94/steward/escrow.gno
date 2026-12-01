package steward

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"math/overflow"
	"strconv"
	"strings"

	"gno.land/p/nt/seqid/v0"
)

// Escrow milestone lifecycle states.
const (
	EscrowOpen      = "OPEN"
	EscrowSubmitted = "SUBMITTED"
	EscrowReleased  = "RELEASED"
	EscrowDisputed  = "DISPUTED"
	EscrowRefunded  = "REFUNDED"
	EscrowExpired   = "EXPIRED"
)

// Escrow event names.
const (
	EventEscrowCreated   = "StewardEscrowCreated"
	EventEscrowSubmitted = "StewardEscrowSubmitted"
	EventEscrowReleased  = "StewardEscrowReleased"
	EventEscrowDisputed  = "StewardEscrowDisputed"
	EventEscrowResolved  = "StewardEscrowResolved"
	EventEscrowExpired   = "StewardEscrowExpired"
)

// Escrow locks ugnot from a Vault against a cryptographic deliverable specHash
// and deadline, with an independent Arbiter for disputes.
type Escrow struct {
	ID              uint64
	VaultID         uint64
	Title           string
	Worker          address
	Arbiter         address
	Amount          int64
	SpecHash        string
	ProofHash       string
	ArtifactURI     string
	DeadlineHeight  int64
	CreatedHeight   int64
	SubmittedHeight int64
	Status          string
	DisputeReason   string
}

// CreateEscrow locks amount ugnot from vaultID into a verifiable milestone escrow.
func CreateEscrow(
	cur realm,
	vaultID uint64,
	worker address,
	arbiter address,
	amount int64,
	specHash string,
	deadlineHeight int64,
	title string,
) uint64 {
	assertLiveRealm(cur)
	v := mustVault(vaultID)
	caller := cur.Previous().Address()
	v.Ownership.AssertOwnedBy(caller)
	if v.Frozen {
		panic("steward: vault is frozen")
	}
	if !worker.IsValid() || !arbiter.IsValid() {
		panic("steward: invalid worker or arbiter address")
	}
	if amount <= 0 {
		panic("steward: escrow amount must be positive")
	}
	if amount > v.Available {
		panic("steward: insufficient available vault balance")
	}
	specHash = strings.TrimSpace(specHash)
	title = strings.TrimSpace(title)
	if specHash == "" || len(specHash) > 128 {
		panic("steward: specHash must be 1..128 characters")
	}
	if title == "" || len(title) > MaxLabelLen {
		panic("steward: title must be 1..80 characters")
	}
	h := runtime.ChainHeight()
	if deadlineHeight <= h {
		panic("steward: deadlineHeight must be in the future")
	}

	v.Available = overflow.Sub64p(v.Available, amount)
	v.EscrowLocked = overflow.Add64p(v.EscrowLocked, amount)

	eid := uint64(escrowSeq.Next())
	e := &Escrow{
		ID:             eid,
		VaultID:        vaultID,
		Title:          title,
		Worker:         worker,
		Arbiter:        arbiter,
		Amount:         amount,
		SpecHash:       specHash,
		DeadlineHeight: deadlineHeight,
		CreatedHeight:  h,
		Status:         EscrowOpen,
	}
	escrows.Set(seqid.ID(eid).String(), e)
	v.EscrowIDs = append(v.EscrowIDs, eid)

	recordAudit(vaultID, "ESCROW_CREATED", caller, worker.String(), amount, title)
	chain.Emit(EventEscrowCreated,
		"escrow_id", strconv.FormatUint(eid, 10),
		"vault_id", strconv.FormatUint(vaultID, 10),
		"worker", worker.String(),
		"arbiter", arbiter.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
		"spec_hash", specHash,
	)
	return eid
}

// SubmitDeliverable commits the worker's deliverable proof hash and artifact URI.
func SubmitDeliverable(cur realm, escrowID uint64, proofHash string, artifactURI string) {
	assertLiveRealm(cur)
	e := mustEscrow(escrowID)
	v := mustVault(e.VaultID)
	caller := cur.Previous().Address()
	if caller != e.Worker {
		panic("steward: only assigned worker may submit deliverable")
	}
	if v.Frozen {
		panic("steward: vault is frozen")
	}
	if e.Status != EscrowOpen {
		panic("steward: escrow is not open for submission")
	}
	h := runtime.ChainHeight()
	if h > e.DeadlineHeight {
		panic("steward: escrow deadline passed")
	}
	proofHash = strings.TrimSpace(proofHash)
	artifactURI = strings.TrimSpace(artifactURI)
	if proofHash == "" || len(proofHash) > 128 {
		panic("steward: proofHash must be 1..128 characters")
	}
	if len(artifactURI) > MaxMemoLen {
		panic("steward: artifactURI exceeds 240 chars")
	}

	e.ProofHash = proofHash
	e.ArtifactURI = artifactURI
	e.SubmittedHeight = h
	e.Status = EscrowSubmitted

	recordAudit(e.VaultID, "ESCROW_SUBMITTED", caller, proofHash, e.Amount, e.Title)
	chain.Emit(EventEscrowSubmitted,
		"escrow_id", strconv.FormatUint(escrowID, 10),
		"worker", caller.String(),
		"proof_hash", proofHash,
	)
}

// ApproveEscrow releases locked ugnot to the worker after deliverable verification.
func ApproveEscrow(cur realm, escrowID uint64) {
	assertLiveRealm(cur)
	e := mustEscrow(escrowID)
	v := mustVault(e.VaultID)
	caller := cur.Previous().Address()
	v.Ownership.AssertOwnedBy(caller)
	if v.Frozen {
		panic("steward: vault is frozen")
	}
	if e.Status != EscrowSubmitted {
		panic("steward: escrow must be in SUBMITTED status")
	}

	// CEI state transition before Banker transfer.
	e.Status = EscrowReleased
	v.EscrowLocked = overflow.Sub64p(v.EscrowLocked, e.Amount)
	v.TotalSpent = overflow.Add64p(v.TotalSpent, e.Amount)
	totalTrackedUgnot = overflow.Sub64p(totalTrackedUgnot, e.Amount)
	totalDisbursed = overflow.Add64p(totalDisbursed, e.Amount)

	sendUgnot(cur, e.Worker, e.Amount)

	recordAudit(e.VaultID, "ESCROW_RELEASED", caller, e.Worker.String(), e.Amount, e.Title)
	chain.Emit(EventEscrowReleased,
		"escrow_id", strconv.FormatUint(escrowID, 10),
		"vault_id", strconv.FormatUint(e.VaultID, 10),
		"worker", e.Worker.String(),
		"amount_ugnot", strconv.FormatInt(e.Amount, 10),
	)
}

// DisputeEscrow places an open or submitted escrow into DISPUTED status for the Arbiter.
// Callable by Vault Owner or assigned Worker.
func DisputeEscrow(cur realm, escrowID uint64, reason string) {
	assertLiveRealm(cur)
	e := mustEscrow(escrowID)
	v := mustVault(e.VaultID)
	caller := cur.Previous().Address()
	if !v.Ownership.OwnedBy(caller) && caller != e.Worker {
		panic("steward: only vault owner or worker may dispute escrow")
	}
	if e.Status != EscrowOpen && e.Status != EscrowSubmitted {
		panic("steward: escrow cannot be disputed in current status")
	}
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > MaxMemoLen {
		panic("steward: dispute reason must be 1..240 characters")
	}

	e.Status = EscrowDisputed
	e.DisputeReason = reason

	recordAudit(e.VaultID, "ESCROW_DISPUTED", caller, e.Arbiter.String(), e.Amount, reason)
	chain.Emit(EventEscrowDisputed,
		"escrow_id", strconv.FormatUint(escrowID, 10),
		"by", caller.String(),
		"reason", reason,
	)
}

// ResolveDispute lets the designated Arbiter release funds to Worker or refund to Vault.
func ResolveDispute(cur realm, escrowID uint64, awardToWorker bool) {
	assertLiveRealm(cur)
	e := mustEscrow(escrowID)
	v := mustVault(e.VaultID)
	caller := cur.Previous().Address()
	if caller != e.Arbiter {
		panic("steward: only arbiter may resolve dispute")
	}
	if e.Status != EscrowDisputed {
		panic("steward: escrow is not disputed")
	}
	if awardToWorker {
		if v.Frozen {
			panic("steward: cannot pay out while vault is frozen")
		}
		e.Status = EscrowReleased
		v.EscrowLocked = overflow.Sub64p(v.EscrowLocked, e.Amount)
		v.TotalSpent = overflow.Add64p(v.TotalSpent, e.Amount)
		totalTrackedUgnot = overflow.Sub64p(totalTrackedUgnot, e.Amount)
		totalDisbursed = overflow.Add64p(totalDisbursed, e.Amount)

		sendUgnot(cur, e.Worker, e.Amount)
		recordAudit(e.VaultID, "ESCROW_RESOLVED_WORKER", caller, e.Worker.String(), e.Amount, e.Title)
	} else {
		e.Status = EscrowRefunded
		v.EscrowLocked = overflow.Sub64p(v.EscrowLocked, e.Amount)
		v.Available = overflow.Add64p(v.Available, e.Amount)
		recordAudit(e.VaultID, "ESCROW_RESOLVED_REFUND", caller, v.Label, e.Amount, e.Title)
	}

	chain.Emit(EventEscrowResolved,
		"escrow_id", strconv.FormatUint(escrowID, 10),
		"arbiter", caller.String(),
		"award_to_worker", boolStr(awardToWorker),
		"amount_ugnot", strconv.FormatInt(e.Amount, 10),
	)
}

// ReclaimExpiredEscrow unlocks funds back to Vault.Available if deadline passed
// without a deliverable submission.
func ReclaimExpiredEscrow(cur realm, escrowID uint64) {
	assertLiveRealm(cur)
	e := mustEscrow(escrowID)
	v := mustVault(e.VaultID)
	caller := cur.Previous().Address()
	v.Ownership.AssertOwnedBy(caller)
	if e.Status != EscrowOpen {
		panic("steward: only unsubmitted open escrows can expire")
	}
	if runtime.ChainHeight() <= e.DeadlineHeight {
		panic("steward: deadline has not passed yet")
	}

	e.Status = EscrowExpired
	v.EscrowLocked = overflow.Sub64p(v.EscrowLocked, e.Amount)
	v.Available = overflow.Add64p(v.Available, e.Amount)

	recordAudit(e.VaultID, "ESCROW_EXPIRED", caller, v.Label, e.Amount, e.Title)
	chain.Emit(EventEscrowExpired,
		"escrow_id", strconv.FormatUint(escrowID, 10),
		"vault_id", strconv.FormatUint(e.VaultID, 10),
		"amount_ugnot", strconv.FormatInt(e.Amount, 10),
	)
}

// VerifyDeliverableHash checks whether sha256(rawContent) matches the escrow's ProofHash.
func VerifyDeliverableHash(escrowID uint64, rawContent string) bool {
	e := getEscrow(escrowID)
	if e == nil || e.ProofHash == "" {
		return false
	}
	sum := sha256.Sum256([]byte(rawContent))
	return strings.ToLower(e.ProofHash) == hex.EncodeToString(sum[:])
}

// EscrowJSON returns deterministic JSON metadata for escrowID.
func EscrowJSON(escrowID uint64) string {
	e := getEscrow(escrowID)
	if e == nil {
		return `{"error":"escrow not found"}`
	}
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(e.ID, 10))
	sb.WriteString(`,"vault_id":`)
	sb.WriteString(strconv.FormatUint(e.VaultID, 10))
	sb.WriteString(`,"title":"`)
	sb.WriteString(escapeJSON(e.Title))
	sb.WriteString(`","worker":"`)
	sb.WriteString(e.Worker.String())
	sb.WriteString(`","arbiter":"`)
	sb.WriteString(e.Arbiter.String())
	sb.WriteString(`","amount_ugnot":`)
	sb.WriteString(strconv.FormatInt(e.Amount, 10))
	sb.WriteString(`,"status":"`)
	sb.WriteString(e.Status)
	sb.WriteString(`","spec_hash":"`)
	sb.WriteString(escapeJSON(e.SpecHash))
	sb.WriteString(`","proof_hash":"`)
	sb.WriteString(escapeJSON(e.ProofHash))
	sb.WriteString(`","deadline_height":`)
	sb.WriteString(strconv.FormatInt(e.DeadlineHeight, 10))
	sb.WriteString(`}`)
	return sb.String()
}

func getEscrow(id uint64) *Escrow {
	v := escrows.Get(seqid.ID(id).String())
	if v == nil {
		return nil
	}
	return v.(*Escrow)
}

func mustEscrow(id uint64) *Escrow {
	e := getEscrow(id)
	if e == nil {
		panic("steward: escrow not found")
	}
	return e
}
