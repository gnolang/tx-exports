// Package registry is realm A of manyhands: the workflow registry.
//
// A workflow is a grant milestone. The funder creates it, naming a grantee
// and a reviewer (the verifier), and locks the grant here in escrow. The
// registry owns the canonical status and the escrowed funds, but decides
// nothing itself: only the verification realm may record the reviewer's
// decision, and only the completion realm may mark a milestone completed.
// A rejection refunds the funder and a completion pays the grantee, in the
// same transaction as the status change. Every status change is checked
// against flow.CanTransition.
package registry

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/flow"
)

// The only realms allowed to change a workflow's status after creation.
// scripts/build.sh rewrites these paths to the deployment namespace.
const (
	selfPath          = "gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/registry"
	VerificationRealm = "gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/verification"
	CompletionRealm   = "gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/completion"
)

type Workflow struct {
	ID          int
	Title       string
	Description string
	Creator     address // the funder, who locked the grant
	Grantee     address // receives the grant on completion
	Verifier    address // the reviewer
	Amount      int64   // grant in flow.Denom, held by this realm until paid or refunded
	Settlement  string  // "", "paid", "refunded" or "reclaimed"
	ReviewBy    int64   // unix seconds; after this, an undecided grant can be reclaimed
	Status      string
	CreatedAt   int64 // block height
	CreatedTime int64 // unix seconds (block time)
	UpdatedAt   int64 // block height of the last status change
}

// Event is one entry of the registry's activity log.
type Event struct {
	Kind       string // "created", "approved", "rejected", "completed", "reclaimed"
	WorkflowID int
	Actor      address // the user behind the action
	Realm      string  // the realm that performed the change
	Height     int64
	Time       int64
}

var (
	workflows []*Workflow // workflows[i] has ID i+1
	events    []*Event

	escrowed int64 // grants currently held, in flow.Denom
	paidOut  int64 // grants paid to grantees
	refunded int64 // grants returned to funders (rejected or reclaimed)
)

// Create registers a new grant milestone and returns its id. It must be
// called directly by the funder (not through another realm), with the grant
// attached as the transaction's send amount: that is the escrow. The funder
// names the grantee, who is paid on completion, and the reviewer (verifier),
// who approves or rejects within reviewDays. If the reviewer has not decided
// by then, the funder can Reclaim the grant. Any of the three may be the same
// address, see docs/SECURITY.md.
func Create(cur realm, title, description string, grantee, verifier address, reviewDays int) int {
	flow.MustValid(flow.ValidateTitle(title))
	flow.MustValid(flow.ValidateText("description", description, flow.MaxDescriptionLen))
	if !grantee.IsValid() {
		panic("invalid grantee address: " + grantee.String())
	}
	if !verifier.IsValid() {
		panic("invalid reviewer address: " + verifier.String())
	}
	if reviewDays < flow.MinReviewDays || reviewDays > flow.MaxReviewDays {
		panic("review deadline must be between " + strconv.Itoa(flow.MinReviewDays) + " and " +
			strconv.Itoa(flow.MaxReviewDays) + " days")
	}
	// The escrow is the coins sent with this call, so the call must come
	// straight from the user: an intermediate realm could otherwise reuse
	// the same send envelope.
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("milestones must be created directly by the funder")
	}
	amount := grantFrom(unsafe.OriginSend())

	creator := cur.Previous().Address()
	id := len(workflows) + 1
	h := runtime.ChainHeight()
	now := time.Now().Unix()
	workflows = append(workflows, &Workflow{
		ID:          id,
		Title:       strings.TrimSpace(title),
		Description: strings.TrimSpace(description),
		Creator:     creator,
		Grantee:     grantee,
		Verifier:    verifier,
		Amount:      amount,
		Status:      flow.StatusAwaitingVerification,
		CreatedAt:   h,
		CreatedTime: now,
		UpdatedAt:   h,
		ReviewBy:    now + int64(reviewDays)*86400,
	})
	escrowed += amount
	logEvent("created", id, creator, cur.PkgPath())
	chain.Emit("WorkflowCreated",
		"id", strconv.Itoa(id),
		"creator", creator.String(),
		"grantee", grantee.String(),
		"verifier", verifier.String(),
		"amount", strconv.FormatInt(amount, 10),
		"reviewBy", strconv.FormatInt(now+int64(reviewDays)*86400, 10))
	return id
}

// Reclaim returns an undecided grant to its funder once the review deadline
// has passed. Only the funder can call it, and only while the milestone is
// still awaiting review: a reviewer's decision before that wins.
func Reclaim(cur realm, id int) {
	w := mustGet(id)
	caller := cur.Previous().Address()
	if caller != w.Creator {
		panic("unauthorized: only the funder can reclaim this grant")
	}
	if w.Status != flow.StatusAwaitingVerification {
		panic("milestone " + strconv.Itoa(id) + " can no longer be reclaimed (status: " + w.Status + ")")
	}
	if time.Now().Unix() <= w.ReviewBy {
		panic("milestone " + strconv.Itoa(id) + " is still within its review deadline")
	}
	flow.AssertTransition(w.Status, flow.StatusReclaimed)
	w.Status = flow.StatusReclaimed
	w.UpdatedAt = runtime.ChainHeight()
	logEvent(flow.StatusReclaimed, id, caller, cur.PkgPath())
	chain.Emit("WorkflowReclaimed", "id", strconv.Itoa(id))
	release(cur, w, w.Creator, "reclaimed")
}

// RecordVerification is called by the verification realm only, with the
// verifier's decision. It moves the workflow to approved or rejected.
func RecordVerification(cur realm, id int, approved bool, verifier address) {
	requireCaller(cur, VerificationRealm)
	to := flow.StatusRejected
	if approved {
		to = flow.StatusApproved
	}
	w := mustGet(id)
	flow.AssertTransition(w.Status, to)
	if verifier != w.Verifier {
		panic("verifier mismatch")
	}
	w.Status = to
	w.UpdatedAt = runtime.ChainHeight()
	logEvent(to, id, verifier, VerificationRealm)
	chain.Emit("WorkflowVerified", "id", strconv.Itoa(id), "status", to)
	if !approved {
		// A rejected milestone can never be completed: return the grant.
		release(cur, w, w.Creator, "refunded")
	}
}

// RecordCompletion is called by the completion realm only.
func RecordCompletion(cur realm, id int, completedBy address) {
	requireCaller(cur, CompletionRealm)
	w := mustGet(id)
	flow.AssertTransition(w.Status, flow.StatusCompleted)
	if completedBy != w.Grantee {
		panic("grantee mismatch")
	}
	w.Status = flow.StatusCompleted
	w.UpdatedAt = runtime.ChainHeight()
	logEvent(flow.StatusCompleted, id, completedBy, CompletionRealm)
	chain.Emit("WorkflowCompleted", "id", strconv.Itoa(id))
	release(cur, w, w.Grantee, "paid")
}

// --- read-only helpers, used by the other realms and by the frontend ---

func Exists(id int) bool { return id >= 1 && id <= len(workflows) }

func Count() int { return len(workflows) }

func StatusOf(id int) string { return mustGet(id).Status }

func CreatorOf(id int) address { return mustGet(id).Creator }

func VerifierOf(id int) address { return mustGet(id).Verifier }

func GranteeOf(id int) address { return mustGet(id).Grantee }

func AmountOf(id int) int64 { return mustGet(id).Amount }

func ReviewByOf(id int) int64 { return mustGet(id).ReviewBy }

// Escrowed returns the total of grants currently held in escrow, by this
// realm's own bookkeeping.
func Escrowed() int64 { return escrowed }

// Holdings returns this realm's actual bank balance in flow.Denom. It should
// always equal Escrowed(): anyone can check the escrow is fully backed.
func Holdings() int64 {
	return banker.NewReadonlyBanker().GetCoins(chain.PackageAddress(selfPath)).AmountOf(flow.Denom)
}

// --- internals ---

func requireCaller(cur realm, path string) {
	caller := cur.Previous().PkgPath()
	if caller != path {
		if caller == "" {
			caller = cur.Previous().Address().String()
		}
		panic("unauthorized: only " + path + " may call this, got " + caller)
	}
}

// grantFrom returns the grant in the coins sent with Create. Exactly one
// coin, in flow.Denom, of at least flow.MinGrant.
func grantFrom(sent chain.Coins) int64 {
	if len(sent) != 1 || sent[0].Denom != flow.Denom {
		panic("send the grant as a single " + flow.Denom + " amount, e.g. -send 1000000" + flow.Denom)
	}
	if sent[0].Amount < flow.MinGrant {
		panic("grant too small: minimum is " + strconv.FormatInt(flow.MinGrant, 10) + flow.Denom)
	}
	return sent[0].Amount
}

// release sends a milestone's escrowed grant to "to" exactly once.
func release(cur realm, w *Workflow, to address, settlement string) {
	if w.Settlement != "" {
		panic("grant already " + w.Settlement)
	}
	w.Settlement = settlement
	escrowed -= w.Amount
	if settlement == "paid" {
		paidOut += w.Amount
	} else {
		refunded += w.Amount
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{flow.Denom, w.Amount}})
	chain.Emit("GrantReleased",
		"id", strconv.Itoa(w.ID),
		"to", to.String(),
		"amount", strconv.FormatInt(w.Amount, 10),
		"settlement", settlement)
}

func mustGet(id int) *Workflow {
	if !Exists(id) {
		panic("unknown milestone: " + strconv.Itoa(id))
	}
	return workflows[id-1]
}

func logEvent(kind string, id int, actor address, realmPath string) {
	events = append(events, &Event{
		Kind:       kind,
		WorkflowID: id,
		Actor:      actor,
		Realm:      realmPath,
		Height:     runtime.ChainHeight(),
		Time:       time.Now().Unix(),
	})
}
