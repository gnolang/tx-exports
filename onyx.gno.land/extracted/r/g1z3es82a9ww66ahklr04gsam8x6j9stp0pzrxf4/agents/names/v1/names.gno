// Package names is an A2A lookup agent over the chain's username registry.
package names

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/a2a/v1"
	"gno.land/p/moul/txlink/v0"
	"gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v1"
	namereg "gno.land/r/sys/namereg/v0"
	susers "gno.land/r/sys/users"
)

const (
	path        = "gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/names/v1"
	nameregPath = "gno.land/r/sys/namereg/v0"
	maxInput    = 1024
	maxID       = 64
)

var store = a2a.NewStore()

func init(cur realm) {
	agents.Register(cross(cur), "names", path, "github.com/RezaRahemtola/behalf@f09567146557b8c410ba5893bc45a09fabb0cff5", "a2a="+path)
}

// sessionInfo is replaced by tests.
var sessionInfo = runtime.GetSessionInfo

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

func hashHex(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

// SubmitTask runs a skill (lookup or available) to completion and returns the
// task JSON, or "bad_request".
func SubmitTask(cur realm, taskID, skill, contextID, input string) string {
	if (skill != "lookup" && skill != "available") || len(input) > maxInput ||
		!validID(taskID) || !validID(contextID) {
		return "bad_request"
	}
	now := time.Now().Unix()
	t, err := store.Submit(taskID, callerID(cur), path, skill, contextID, hashHex(input), "", 0, now)
	if err != nil {
		return "bad_request"
	}
	emitTask(t, a2a.StateSubmitted)
	step(t, a2a.StateWorking, "working", now)
	var text, failure string
	switch skill {
	case "lookup":
		text, failure = lookup(input)
	default:
		text, failure = available(input)
	}
	if failure != "" {
		step(t, a2a.StateFailed, failure, now)
		store.Save(t)
		return t.JSON()
	}
	artifact := text
	note := "done"
	if skill == "available" && text == "available" {
		artifact = "available"
		note = "available; register: " + txlink.Realm(nameregPath).NewLink("Register").AddArgs("username", input).URL()
	}
	t.ArtifactHash, t.ArtifactURI = hashHex(artifact), "data:text/plain,"+artifact
	step(t, a2a.StateCompleted, note, now)
	store.Save(t)
	return t.JSON()
}

// step applies a transition to t, a task from store.Get, and emits its
// TaskUpdated event; the caller saves t.
func step(t *a2a.Task, to a2a.State, note string, now int64) error {
	if err := t.Move(to, note, now); err != nil {
		return err
	}
	emitTask(t, to)
	return nil
}

// emitTask emits TaskUpdated; bridges re-read the task with GetTaskStatus.
func emitTask(t *a2a.Task, s a2a.State) {
	chain.Emit("TaskUpdated", "task", t.ID, "state", string(s), "context", t.ContextID, "client", t.Client)
}

func lookup(input string) (text, failure string) {
	data, _ := susers.ResolveAny(input)
	if data == nil {
		return "", "not found"
	}
	return data.Name() + " -> " + data.Addr().String(), ""
}

func available(name string) (text, failure string) {
	if err := namereg.ValidateNymFormat(name); err != nil {
		return "", err.Error()
	}
	// ValidateNymFormat guarantees nym-<stem><3 digits>.
	if namereg.IsReserved(name[4 : len(name)-3]) {
		return "", "reserved name"
	}
	if susers.IsNameTaken(name) {
		return "taken", ""
	}
	if _, taken := susers.IsCanonicalTaken(name); taken {
		return "taken", ""
	}
	return "available", ""
}

// GetTaskStatus returns the task JSON or "{}" when unknown.
func GetTaskStatus(taskID string) string {
	t, ok := store.Get(taskID)
	if !ok {
		return "{}"
	}
	return t.JSON()
}

// CancelTask cancels a non-terminal task; only its client may cancel. Returns
// a2a.StatusJSON or "unauthorized", "bad_state", "not_found".
func CancelTask(cur realm, taskID string) string {
	t, ok := store.Get(taskID)
	if !ok {
		return "not_found"
	}
	if t.Client != callerID(cur) {
		return "unauthorized"
	}
	if step(t, a2a.StateCanceled, "canceled by client", time.Now().Unix()) != nil {
		return "bad_state"
	}
	store.Save(t)
	return a2a.StatusJSON(taskID, a2a.StateCanceled)
}

func card() a2a.Card {
	return a2a.Card{
		Name:        "names",
		Description: "Username registry lookups for gno.land.",
		URL:         path,
		Version:     "1.0.0",
		Skills: []a2a.Skill{
			{ID: "lookup", Name: "Lookup", Description: "Resolves a username or address; input is the name or address.", Tags: []string{"names"}},
			{ID: "available", Name: "Available", Description: "Checks whether a username can be registered; input is the candidate name.", Tags: []string{"names"}},
		},
	}
}

// AgentCard returns the A2A agent card JSON.
func AgentCard() string { return card().JSON() }

const recentTasks = 10

// Render serves the agent card with recent tasks at "" and a task page at
// "task/<id>"; GetTaskStatus and AgentCard stay the machine-readable forms.
func Render(p string) string {
	if i := strings.IndexByte(p, '?'); i >= 0 {
		p = p[:i]
	}
	switch {
	case p == "":
		return card().Markdown() + "- **Track record**: [agent registry profile](" + agents.ProfileLink(path) + ")\n" + "\n" + store.RecentMarkdown(path, recentTasks)
	case strings.HasPrefix(p, "task/"):
		if t, ok := store.Get(p[len("task/"):]); ok {
			return t.Markdown(path)
		}
		return "task not found"
	}
	return "not found"
}
