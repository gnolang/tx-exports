// Package verification is realm B of manyhands.
//
// It receives a workflow id, checks with the registry that the workflow
// exists and is awaiting verification, checks that the caller is the
// verifier assigned to that workflow, stores the decision in its own state,
// and then reports the result to the registry through a cross-realm call.
//
// The decision record and the registry status change happen in the same
// transaction: if the registry refuses the change, the whole transaction
// (including the record written here) is reverted.
package verification

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/flow"
	"gno.land/r/g18s9gxc7e3dfdndcdygcyusguslh7d8hy9d5yva/manyhands/v3/registry"
)

type Decision struct {
	WorkflowID int
	Approved   bool
	Verifier   address
	Note       string
	Height     int64
	Time       int64
}

var decisions = map[int]*Decision{} // keyed by workflow id

// Approve approves a workflow. Only its assigned verifier may call it.
func Approve(cur realm, id int, note string) {
	decide(cur, id, true, note)
}

// Reject rejects a workflow. A reason is required.
func Reject(cur realm, id int, reason string) {
	if strings.TrimSpace(reason) == "" {
		panic("a rejection reason is required")
	}
	decide(cur, id, false, reason)
}

func decide(cur realm, id int, approved bool, note string) {
	flow.MustValid(flow.ValidateText("note", note, flow.MaxNoteLen))
	if !registry.Exists(id) {
		panic("unknown milestone: " + strconv.Itoa(id))
	}
	if _, done := decisions[id]; done {
		panic("milestone " + strconv.Itoa(id) + " has already been verified")
	}
	if status := registry.StatusOf(id); status != flow.StatusAwaitingVerification {
		panic("milestone " + strconv.Itoa(id) + " is not awaiting verification (status: " + status + ")")
	}
	caller := cur.Previous().Address()
	if caller != registry.VerifierOf(id) {
		panic("unauthorized: only the assigned reviewer " + registry.VerifierOf(id).String() + " can review this milestone")
	}

	decisions[id] = &Decision{
		WorkflowID: id,
		Approved:   approved,
		Verifier:   caller,
		Note:       strings.TrimSpace(note),
		Height:     runtime.ChainHeight(),
		Time:       time.Now().Unix(),
	}

	// Cross-realm call: the registry checks that the caller is this realm and
	// that the transition is legal before changing the status.
	registry.RecordVerification(cross(cur), id, approved, caller)

	chain.Emit("VerificationDecided", "id", strconv.Itoa(id), "approved", strconv.FormatBool(approved))
}

// --- read-only helpers ---

// IsApproved reports whether this realm recorded an approval for id. The
// completion realm relies on it.
func IsApproved(id int) bool {
	d, ok := decisions[id]
	return ok && d.Approved
}

// HasDecision reports whether a decision exists for id.
func HasDecision(id int) bool {
	_, ok := decisions[id]
	return ok
}

// DecisionJSON returns the decision for id, or "null".
func DecisionJSON(id int) string {
	d, ok := decisions[id]
	if !ok {
		return "null"
	}
	return `{"workflowId":` + strconv.Itoa(d.WorkflowID) +
		`,"approved":` + strconv.FormatBool(d.Approved) +
		`,"verifier":` + flow.JSONString(d.Verifier.String()) +
		`,"note":` + flow.JSONString(d.Note) +
		`,"height":` + strconv.FormatInt(d.Height, 10) +
		`,"time":` + strconv.FormatInt(d.Time, 10) + `}`
}

func Render(path string) string {
	out := "# manyhands · verification\n\n" +
		"Realm B. Approves or rejects workflows on behalf of their assigned verifier, then reports the result to the registry.\n\n" +
		"Decisions recorded: " + strconv.Itoa(len(decisions)) + "\n"
	if path != "" {
		id, err := strconv.Atoi(path)
		if err == nil {
			if d, ok := decisions[id]; ok {
				verdict := "rejected"
				if d.Approved {
					verdict = "approved"
				}
				out += "\n## " + flow.FormatID(id) + "\n\n- decision: **" + verdict + "**\n- verifier: " +
					d.Verifier.String() + "\n- note: " + flow.MarkdownEscape(d.Note) + "\n- block: " + strconv.FormatInt(d.Height, 10) + "\n"
			}
		}
	}
	return out
}
