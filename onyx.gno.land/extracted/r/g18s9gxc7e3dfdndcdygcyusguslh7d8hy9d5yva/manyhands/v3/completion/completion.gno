// Package completion is realm C of manyhands.
//
// It completes a grant milestone only if the verification realm recorded an
// approval for it and the registry agrees it is approved. Only the grantee
// can complete it, which claims the payout: the registry releases the
// escrowed grant to the grantee in the same transaction. Realm C keeps its
// own record of completions, which makes a duplicate completion (and a
// second payout) impossible.
package completion

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/flow"
	"gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/registry"
	"gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/verification"
)

type Completion struct {
	WorkflowID  int
	CompletedBy address
	Height      int64
	Time        int64
}

var completions = map[int]*Completion{}

// Complete marks an approved milestone as completed and pays out its grant.
// Only the milestone's grantee may complete it.
func Complete(cur realm, id int) {
	if !registry.Exists(id) {
		panic("unknown milestone: " + strconv.Itoa(id))
	}
	if _, done := completions[id]; done {
		panic("milestone " + strconv.Itoa(id) + " is already completed")
	}
	// Two independent checks: the verification realm's own record, and the
	// registry's canonical status. Neither realm can be bypassed.
	if !verification.IsApproved(id) {
		panic("milestone " + strconv.Itoa(id) + " has not been approved by the verification realm")
	}
	if status := registry.StatusOf(id); status != flow.StatusApproved {
		panic("milestone " + strconv.Itoa(id) + " is not approved (status: " + status + ")")
	}
	caller := cur.Previous().Address()
	if caller != registry.GranteeOf(id) {
		panic("unauthorized: only the grantee can complete this milestone and claim the payout")
	}

	completions[id] = &Completion{
		WorkflowID:  id,
		CompletedBy: caller,
		Height:      runtime.ChainHeight(),
		Time:        time.Now().Unix(),
	}

	// Cross-realm call into the registry, which re-checks the transition
	// and releases the escrowed grant to the grantee.
	registry.RecordCompletion(cross(cur), id, caller)

	chain.Emit("WorkflowCompleted", "id", strconv.Itoa(id))
}

// --- read-only helpers ---

func IsCompleted(id int) bool {
	_, ok := completions[id]
	return ok
}

// CompletionJSON returns the completion record for id, or "null".
func CompletionJSON(id int) string {
	c, ok := completions[id]
	if !ok {
		return "null"
	}
	return `{"workflowId":` + strconv.Itoa(c.WorkflowID) +
		`,"completedBy":` + flow.JSONString(c.CompletedBy.String()) +
		`,"height":` + strconv.FormatInt(c.Height, 10) +
		`,"time":` + strconv.FormatInt(c.Time, 10) + `}`
}

func Render(path string) string {
	out := "# manyhands · completion\n\n" +
		"Realm C. Completes grant milestones that the verification realm approved, exactly once; completing one pays out its grant to the grantee.\n\n" +
		"Completions recorded: " + strconv.Itoa(len(completions)) + "\n"
	if path != "" {
		if id, err := strconv.Atoi(path); err == nil {
			if c, ok := completions[id]; ok {
				out += "\n## " + flow.FormatID(id) + "\n\n- completed by: " + c.CompletedBy.String() +
					"\n- block: " + strconv.FormatInt(c.Height, 10) + "\n"
			}
		}
	}
	return out
}
