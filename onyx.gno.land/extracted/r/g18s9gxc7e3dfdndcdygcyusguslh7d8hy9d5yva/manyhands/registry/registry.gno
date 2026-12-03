// Package registry is realm A of manyhands: the workflow registry.
//
// It creates workflows, assigns their ids, records the creator and the
// assigned verifier, and owns the canonical workflow status. It does not
// decide anything itself: only the verification realm may record a
// verification result, and only the completion realm may mark a workflow
// completed. Every status change is checked against flow.CanTransition.
package registry

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/flow"
)

// The only realms allowed to change a workflow's status after creation.
// scripts/build.sh rewrites these paths to the deployment namespace.
const (
	VerificationRealm = "gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/verification"
	CompletionRealm   = "gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/completion"
)

type Workflow struct {
	ID          int
	Title       string
	Description string
	Creator     address
	Verifier    address
	Status      string
	CreatedAt   int64 // block height
	CreatedTime int64 // unix seconds (block time)
	UpdatedAt   int64 // block height of the last status change
}

// Event is one entry of the registry's activity log.
type Event struct {
	Kind       string // "created", "approved", "rejected", "completed"
	WorkflowID int
	Actor      address // the user behind the action
	Realm      string  // the realm that performed the change
	Height     int64
	Time       int64
}

var (
	workflows []*Workflow // workflows[i] has ID i+1
	events    []*Event
)

// Create registers a new workflow and returns its id. The caller becomes the
// creator; verifier is the address allowed to approve or reject it (it may be
// the creator's own address, see docs/SECURITY.md).
func Create(cur realm, title, description string, verifier address) int {
	flow.MustValid(flow.ValidateTitle(title))
	flow.MustValid(flow.ValidateText("description", description, flow.MaxDescriptionLen))
	if !verifier.IsValid() {
		panic("invalid verifier address: " + verifier.String())
	}

	creator := cur.Previous().Address()
	id := len(workflows) + 1
	h := runtime.ChainHeight()
	workflows = append(workflows, &Workflow{
		ID:          id,
		Title:       strings.TrimSpace(title),
		Description: strings.TrimSpace(description),
		Creator:     creator,
		Verifier:    verifier,
		Status:      flow.StatusAwaitingVerification,
		CreatedAt:   h,
		CreatedTime: time.Now().Unix(),
		UpdatedAt:   h,
	})
	logEvent("created", id, creator, cur.PkgPath())
	chain.Emit("WorkflowCreated",
		"id", strconv.Itoa(id),
		"creator", creator.String(),
		"verifier", verifier.String())
	return id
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
}

// RecordCompletion is called by the completion realm only.
func RecordCompletion(cur realm, id int, completedBy address) {
	requireCaller(cur, CompletionRealm)
	w := mustGet(id)
	flow.AssertTransition(w.Status, flow.StatusCompleted)
	w.Status = flow.StatusCompleted
	w.UpdatedAt = runtime.ChainHeight()
	logEvent(flow.StatusCompleted, id, completedBy, CompletionRealm)
	chain.Emit("WorkflowCompleted", "id", strconv.Itoa(id))
}

// --- read-only helpers, used by the other realms and by the frontend ---

func Exists(id int) bool { return id >= 1 && id <= len(workflows) }

func Count() int { return len(workflows) }

func StatusOf(id int) string { return mustGet(id).Status }

func CreatorOf(id int) address { return mustGet(id).Creator }

func VerifierOf(id int) address { return mustGet(id).Verifier }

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

func mustGet(id int) *Workflow {
	if !Exists(id) {
		panic("unknown workflow: " + strconv.Itoa(id))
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
