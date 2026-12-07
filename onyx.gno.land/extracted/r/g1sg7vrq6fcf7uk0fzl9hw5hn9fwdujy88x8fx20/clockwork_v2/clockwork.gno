// Package clockwork_v2 is the public registry for the clockwork workflow engine.
//
// Anyone can declare a workflow (CreateWorkflow), start instances of it
// (StartInstance) and move them (Transition). Every transition carries the
// version the caller last saw; a stale version flags the instance "needs
// review" and only its owner can clear that (Resolve).
//
// The engine itself lives in gno.land/p/g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20/clockwork;
// this realm only stores records, checks callers and renders pages.
package clockwork_v2

import (
	"errors"
	"strconv"
	"strings"

	"chain"
	"chain/runtime"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	cw "gno.land/p/g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20/clockwork"
)

// admin owns the seeded demo records. It is the namespace owner of this realm.
const admin = address("g1sg7vrq6fcf7uk0fzl9hw5hn9fwdujy88x8fx20")

// maxCSVLen caps the participants argument of StartInstance.
const maxCSVLen = 512

// maxIDArgLen caps id and name arguments before any lookup.
const maxIDArgLen = 64

// workflowRec is a stored workflow. Records are realm types (review guide item 11).
type workflowRec struct {
	def       cw.Workflow
	creator   address
	instances *avl.Tree // instance id -> true, in creation order
}

// instanceRec is a stored instance.
type instanceRec struct {
	inst cw.Instance
}

var (
	workflows = avl.NewTree() // workflow id -> *workflowRec
	instances = avl.NewTree() // instance id -> *instanceRec
	wfSeq     seqid.ID
	inSeq     seqid.ID
)

func init() {
	def, err := cw.Parse(wfSeq.Next().String(), "Handshake",
		"proposed=Proposed, accepted=Accepted, done*=Done, rejected*=Rejected",
		"accept: proposed > accepted @participant; "+
			"reject: proposed > rejected @participant; "+
			"complete: accepted > done @owner")
	if err != nil {
		panic(err.Error())
	}
	rec := &workflowRec{def: def, creator: admin, instances: avl.NewTree()}
	workflows.Set(def.ID, rec)

	in, err := cw.Start(def, inSeq.Next().String(), admin, nil, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	instances.Set(in.ID, &instanceRec{inst: in})
	rec.instances.Set(in.ID, true)
}

// CreateWorkflow declares a new workflow and returns its id.
// See cw.Parse for the statesSpec and transitionsSpec formats, for example
// statesSpec "draft, review, published*" and transitionsSpec
// "submit: draft > review; publish: review > published @owner".
func CreateWorkflow(cur realm, name, statesSpec, transitionsSpec string) string {
	if !cur.IsCurrent() {
		panic("clockwork: spoofed realm")
	}
	caller := cur.Previous().Address()
	id := wfSeq.Next().String()
	def, err := cw.Parse(id, name, statesSpec, transitionsSpec)
	if err != nil {
		panic(err.Error())
	}
	workflows.Set(id, &workflowRec{def: def, creator: caller, instances: avl.NewTree()})
	chain.Emit("WorkflowCreated", "workflow", id, "creator", caller.String())
	return id
}

// StartInstance starts an instance of a workflow, owned by the caller, and
// returns its id. participantsCSV is a comma-separated list of up to
// cw.MaxParticipants addresses, or "".
func StartInstance(cur realm, workflowID, participantsCSV string) string {
	if !cur.IsCurrent() {
		panic("clockwork: spoofed realm")
	}
	caller := cur.Previous().Address()
	wf := mustWorkflow(workflowID)
	if len(participantsCSV) > maxCSVLen {
		panic("clockwork: participants list too long")
	}
	var participants []address
	for _, part := range strings.Split(participantsCSV, ",") {
		if p := strings.TrimSpace(part); p != "" {
			participants = append(participants, address(p))
		}
	}
	in, err := cw.Start(wf.def, inSeq.Next().String(), caller, participants, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	instances.Set(in.ID, &instanceRec{inst: in})
	wf.instances.Set(in.ID, true)
	chain.Emit("InstanceStarted", "instance", in.ID, "workflow", wf.def.ID, "owner", caller.String())
	return in.ID
}

// Transition fires the named transition on an instance. expectedVersion is
// the version the caller last saw (shown on the instance page).
//
// It returns "ok vN" on success. A version conflict raised by the owner or a
// participant does not abort: the instance is stored flagged "needs review"
// and the call returns "conflict: ...". Every other refusal aborts the
// transaction, so nothing is written.
func Transition(cur realm, instanceID, name string, expectedVersion int) string {
	if !cur.IsCurrent() {
		panic("clockwork: spoofed realm")
	}
	caller := cur.Previous().Address()
	rec := mustInstance(instanceID)
	wf := mustWorkflow(rec.inst.Workflow)
	checkArg(name)
	expected := toVersion(expectedVersion)

	from := rec.inst.State
	next, err := cw.Apply(wf.def, rec.inst, name, caller, expected, runtime.ChainHeight())
	if err != nil {
		if errors.Is(err, cw.ErrVersionConflict) && next.NeedsReview {
			rec.inst = next
			chain.Emit("Conflict",
				"instance", instanceID, "transition", name,
				"version", strconv.Itoa(int(next.Version)), "caller", caller.String())
			return "conflict: instance " + instanceID + " needs review by its owner"
		}
		panic(err.Error())
	}
	rec.inst = next
	chain.Emit("Transition",
		"instance", instanceID, "transition", name,
		"from", from, "to", next.State,
		"version", strconv.Itoa(int(next.Version)), "caller", caller.String())
	return "ok v" + strconv.Itoa(int(next.Version))
}

// Resolve clears a "needs review" instance. Only the instance owner can call
// it. branch is a transition leaving the current state, or "" to stay.
func Resolve(cur realm, instanceID, branch string, expectedVersion int) string {
	if !cur.IsCurrent() {
		panic("clockwork: spoofed realm")
	}
	caller := cur.Previous().Address()
	rec := mustInstance(instanceID)
	wf := mustWorkflow(rec.inst.Workflow)
	checkArg(branch)

	from := rec.inst.State
	next, err := cw.Resolve(wf.def, rec.inst, branch, caller, toVersion(expectedVersion), runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	rec.inst = next
	chain.Emit("ConflictResolved",
		"instance", instanceID, "branch", branch,
		"from", from, "to", next.State,
		"version", strconv.Itoa(int(next.Version)), "caller", caller.String())
	return "ok v" + strconv.Itoa(int(next.Version))
}

// InstanceState returns the current state, version and review flag of an instance.
func InstanceState(instanceID string) (state string, version int, needsReview bool) {
	rec := mustInstance(instanceID)
	return rec.inst.State, int(rec.inst.Version), rec.inst.NeedsReview
}

// WorkflowCount returns how many workflows are registered.
func WorkflowCount() int { return workflows.Size() }

// InstanceCount returns how many instances have been started.
func InstanceCount() int { return instances.Size() }

func mustWorkflow(id string) *workflowRec {
	checkArg(id)
	v := workflows.Get(id)
	if v == nil {
		panic("clockwork: unknown workflow")
	}
	return v.(*workflowRec)
}

func mustInstance(id string) *instanceRec {
	checkArg(id)
	v := instances.Get(id)
	if v == nil {
		panic("clockwork: unknown instance")
	}
	return v.(*instanceRec)
}

func checkArg(s string) {
	if len(s) > maxIDArgLen {
		panic("clockwork: argument too long")
	}
}

func toVersion(v int) uint {
	if v < 0 {
		panic("clockwork: negative version")
	}
	return uint(v)
}
