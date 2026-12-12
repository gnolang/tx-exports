// Package inference is the on-chain task record for a paid off-chain AI
// service. The operator settles tasks through holds in r/behalf; captured
// funds are forwarded to the operator.
package inference

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/a2a/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v0"
	behalf "gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/behalf/v0"
)

const (
	path     = "gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/inference/v0"
	skill    = "infer"
	price    = int64(100000)
	maxInput = 1024
	maxID    = 64
	maxField = 512
	// minHoldLife is the least time a hold must have left to be linked.
	minHoldLife = 60
)

var (
	store    = a2a.NewStore()
	operator address
	// holdTask and taskHold link a hold to its task one-to-one once paid.
	holdTask avl.Tree // hold key -> task id
	taskHold avl.Tree // task id -> hold key
)

// sessionInfo is replaced by tests.
var sessionInfo = runtime.GetSessionInfo

func init(cur realm) {
	operator = unsafe.OriginCaller()
	agents.Register(cross(cur), "inference", path, "github.com/RezaRahemtola/behalf@329306351be9ebf781fe20ecb9ad55b3fa5b0bed", "a2a="+path)
}

// callerID is the session key for session-signed txs, the address for other
// users and the package path for realms.
func callerID(cur realm) string {
	prev := cur.Previous()
	if prev.IsUser() {
		if key, _, _, isSession := sessionInfo(); isSession {
			return key.String()
		}
		return prev.Address().String()
	}
	return prev.PkgPath()
}

// SetOperator hands the operator role to addr. Current operator only, by a
// direct non-session call: a session key must not be able to transfer the role.
func SetOperator(cur realm, addr address) string {
	_, _, _, isSession := sessionInfo()
	if isSession || !isOperator(cur) {
		return "unauthorized"
	}
	if !addr.IsValid() {
		return "bad_request"
	}
	operator = addr
	return "ok"
}

func isOperator(cur realm) bool {
	prev := cur.Previous()
	return prev.IsUserCall() && prev.Address() == operator
}

// validID accepts behalf's paymentID charset; empty is allowed.
func validID(id string) bool {
	if len(id) > maxID {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '.' || c == ':' || c == '-') {
			return false
		}
	}
	return true
}

// SubmitTask records an inference request and asks for payment. Returns the
// task JSON in INPUT_REQUIRED, or "bad_request" (empty input among others).
// The task keeps the input's lowercase hex sha256 as inputHash: the paying
// hold's ref must equal it.
func SubmitTask(cur realm, taskID, skillID, contextID, input string) string {
	if skillID != skill || input == "" || len(input) > maxInput || !validID(taskID) || !validID(contextID) {
		return "bad_request"
	}
	now := time.Now().Unix()
	sum := sha256.Sum256([]byte(input))
	t, err := store.Submit(taskID, callerID(cur), path, skill, contextID, hex.EncodeToString(sum[:]), "", 0, now)
	if err != nil {
		return "bad_request"
	}
	emitTask(t, a2a.StateSubmitted)
	move(t, a2a.StateInputRequired,
		"payment required: "+strconv.FormatInt(price, 10)+" ugnot to "+path, now)
	return GetTaskStatus(t.ID)
}

// GetTaskStatus returns the task JSON or "{}" when unknown.
func GetTaskStatus(taskID string) string {
	t, ok := store.Get(taskID)
	if !ok {
		return "{}"
	}
	return t.JSON()
}

// CancelTask cancels an unpaid task; only its client may cancel. Returns
// a2a.StatusJSON or "unauthorized", "bad_state", "not_found".
func CancelTask(cur realm, taskID string) string {
	t, ok := store.Get(taskID)
	if !ok {
		return "not_found"
	}
	if t.Client != callerID(cur) {
		return "unauthorized"
	}
	if t.State != a2a.StateInputRequired {
		return "bad_state"
	}
	move(t, a2a.StateCanceled, "canceled by client", time.Now().Unix())
	return a2a.StatusJSON(taskID, a2a.StateCanceled)
}

// MarkPaid links a held payment to an unpaid task and starts work. Operator
// only. Returns a2a.StatusJSON or a reason code. The hold's ref must be the
// task's inputHash, else "ref_mismatch". Behalf paymentIDs are unique per
// root grant only, so several holds may carry a taskID; holdTask keeps each
// hold linked to at most one task. A hold key behalf reused after
// garbage-collecting a settled hold stays refused here.
func MarkPaid(cur realm, taskID string, holdKey string) string {
	if !isOperator(cur) {
		return "unauthorized"
	}
	t, ok := store.Get(taskID)
	if !ok {
		return "not_found"
	}
	if t.State != a2a.StateInputRequired {
		return "bad_state"
	}
	_, payee, amount, paymentID, state, deadline, found := behalf.HoldInfo(holdKey)
	switch {
	case !found:
		return "not_found"
	case payee != path:
		return "payee_not_allowed"
	case amount < price:
		return "amount_out_of_range"
	case state != "held":
		return "bad_state"
	case holdTask.Has(holdKey):
		return "already_settled"
	case paymentID != taskID:
		return "unauthorized"
	case deadline <= time.Now().Unix()+minHoldLife:
		return "expired"
	case behalf.HoldRef(holdKey) != t.InputHash:
		return "ref_mismatch"
	}
	store.SetPayment(taskID, paymentID)
	holdTask.Set(holdKey, taskID)
	taskHold.Set(taskID, holdKey)
	move(t, a2a.StateWorking, "paid", time.Now().Unix())
	return a2a.StatusJSON(taskID, a2a.StateWorking)
}

// TaskHold returns the hold key MarkPaid linked to taskID, "" when none.
func TaskHold(taskID string) string {
	hold, _ := taskHold.Get(taskID).(string)
	return hold
}

// Complete stores the artifact, captures the task's hold and completes the
// task. Operator only. Returns a2a.StatusJSON or a reason code; a refused
// capture leaves the task unchanged.
func Complete(cur realm, taskID, artifactHash, artifactURI string) string {
	if !isOperator(cur) {
		return "unauthorized"
	}
	if len(artifactHash) > maxField || len(artifactURI) > maxField {
		return "bad_request"
	}
	t, ok := store.Get(taskID)
	if !ok {
		return "not_found"
	}
	hold, linked := taskHold.Get(taskID).(string)
	if t.State != a2a.StateWorking || !linked {
		return "bad_state"
	}
	_, _, amount, _, _, _, _ := behalf.HoldInfo(hold)
	if r := behalf.Capture(cross(cur), hold); r != "ok" {
		return r
	}
	forward(cur, amount)
	store.SetArtifact(taskID, artifactHash, artifactURI)
	move(t, a2a.StateCompleted, "done", time.Now().Unix())
	return a2a.StatusJSON(taskID, a2a.StateCompleted)
}

// Fail voids the task's hold, if any, and fails the task. Operator only.
// Returns a2a.StatusJSON or a reason code.
func Fail(cur realm, taskID, reason string) string {
	if !isOperator(cur) {
		return "unauthorized"
	}
	if len(reason) > maxField {
		return "bad_request"
	}
	t, ok := store.Get(taskID)
	if !ok {
		return "not_found"
	}
	if t.State.Terminal() {
		return "bad_state"
	}
	if hold, linked := taskHold.Get(taskID).(string); linked {
		// bad_state means the hold was already closed elsewhere.
		if r := behalf.Void(cross(cur), hold); r != "ok" && r != "bad_state" {
			return r
		}
	}
	move(t, a2a.StateFailed, reason, time.Now().Unix())
	return a2a.StatusJSON(taskID, a2a.StateFailed)
}

// move is store.Move plus its TaskUpdated event.
func move(t *a2a.Task, to a2a.State, note string, now int64) error {
	if err := store.Move(t.ID, to, note, now); err != nil {
		return err
	}
	emitTask(t, to)
	return nil
}

// emitTask emits TaskUpdated; bridges re-read the task with GetTaskStatus.
func emitTask(t *a2a.Task, s a2a.State) {
	chain.Emit("TaskUpdated", "task", t.ID, "state", string(s), "context", t.ContextID, "client", t.Client)
}

func card() a2a.Card {
	return a2a.Card{
		Name:        "inference",
		Description: "Paid AI inference. Submit a task, pay " + strconv.FormatInt(price, 10) + " ugnot through a Behalf hold to this realm, then collect the result.",
		URL:         path,
		Version:     "1.0.0",
		Skills: []a2a.Skill{{
			ID: skill, Name: "Infer", Description: "Runs an AI inference request off-chain; the input is the prompt.",
			Tags: []string{"ai", "paid"},
		}},
	}
}

// AgentCard returns the A2A agent card JSON.
func AgentCard() string { return card().JSON() }

// forward sends captured funds on to the operator; the guard keeps the realm
// from overdrafting.
func forward(cur realm, amount int64) {
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot") < amount {
		panic("inference: realm balance too low")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), operator, chain.Coins{{"ugnot", amount}})
}

const recentTasks = 10

// Render serves the agent card with recent tasks at "" and a task page at
// "task/<id>"; GetTaskStatus and AgentCard stay the machine-readable forms.
func Render(p string) string {
	if i := strings.IndexByte(p, '?'); i >= 0 {
		p = p[:i]
	}
	switch {
	case p == "":
		return card().Markdown() + "- **Track record**: [agent registry profile](" + agents.ProfileLink(path) + ")\n" + priceMarkdown() + "\n" + store.RecentMarkdown(path, recentTasks)
	case strings.HasPrefix(p, "task/"):
		if t, ok := store.Get(p[len("task/"):]); ok {
			return t.Markdown(path)
		}
		return "task not found"
	}
	return "not found"
}

func priceMarkdown() string {
	p := strconv.FormatInt(price, 10)
	return "\n## Price\n\n**" + p + " ugnot** (" + a2a.GNOT(price) + " GNOT) per task, paid through a Behalf hold to this realm:\n\n" +
		"1. `SubmitTask` answers `input required` with the price.\n" +
		"2. The client's grant agent calls Behalf `Authorize` for " + p + " ugnot to `" + path + "`, with the task id as paymentID and the task's input hash as ref.\n" +
		"3. The operator links the hold (`MarkPaid`), runs the request off-chain and calls `Complete`, which captures the hold; `Fail` voids it.\n"
}
