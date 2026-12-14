// Package echo is an A2A agent that exercises every task state.
package echo

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"strings"
	"time"

	"gno.land/p/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/a2a/v1"
	"gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/v1"
)

const (
	path     = "gno.land/r/g1z3es82a9ww66ahklr04gsam8x6j9stp0pzrxf4/agents/echo/v1"
	maxInput = 1024
	maxID    = 64
	skill    = "echo"
	maxURL   = 512
)

var store = a2a.NewStore()

func init(cur realm) {
	agents.Register(cross(cur), "echo", path, "github.com/RezaRahemtola/behalf@f09567146557b8c410ba5893bc45a09fabb0cff5", "a2a="+path)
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

// SubmitTask runs the echo skill and returns the task JSON, or "bad_request",
// "unauthorized" or "bad_state". A repeated taskID continues an INPUT_REQUIRED
// task of the same client and contextID.
func SubmitTask(cur realm, taskID, skillID, contextID, input string) string {
	if skillID != skill || len(input) > maxInput || !validID(taskID) || !validID(contextID) {
		return "bad_request"
	}
	now := time.Now().Unix()
	client := callerID(cur)
	if taskID != "" {
		if t, ok := store.Get(taskID); ok {
			if t.Client != client {
				return "unauthorized"
			}
			if t.State != a2a.StateInputRequired || t.ContextID != contextID {
				return "bad_state"
			}
			step(t, a2a.StateWorking, "continued", now)
			complete(t, input, "data:text/plain,"+input, now)
			store.Save(t)
			return t.JSON()
		}
	}
	content, uri, ok := artifact(input)
	if !ok {
		return "bad_request"
	}
	t, err := store.Submit(taskID, client, path, skill, contextID, hashHex(input), "", 0, now)
	if err != nil {
		return "bad_request"
	}
	emitTask(t, a2a.StateSubmitted)
	switch {
	case strings.HasPrefix(input, "fail"):
		step(t, a2a.StateFailed, "failed as requested", now)
	case strings.HasPrefix(input, "input"):
		step(t, a2a.StateInputRequired, "more input required", now)
	case strings.HasPrefix(input, "reject"):
		step(t, a2a.StateRejected, "rejected as requested", now)
	default:
		step(t, a2a.StateWorking, "working", now)
		complete(t, content, uri, now)
	}
	store.Save(t)
	return t.JSON()
}

// artifact returns the artifact content and URI for input. Inputs starting
// with "artifact-file", "artifact-url" or "artifact-data" (alone or followed
// by a space) pick the kind; ok is false when their argument is invalid.
//   - artifact-file <text>: file output.txt, text/plain, base64 content
//   - artifact-url <url>: the https URL itself (maxURL bytes, no spaces,
//     quotes, angle brackets or control characters)
//   - artifact-data <k=v&...>: a JSON object, base64; distinct keys and
//     values match validID, values of 1-15 digits (exact as float64) are
//     numbers
//
// Any other input is its own text/plain artifact.
func artifact(input string) (content, uri string, ok bool) {
	if arg, is := cutWord(input, "artifact-file"); is {
		return arg, "data:text/plain;name=output.txt;base64," + base64.StdEncoding.EncodeToString([]byte(arg)), true
	}
	if arg, is := cutWord(input, "artifact-url"); is {
		return arg, arg, validURL(arg)
	}
	if arg, is := cutWord(input, "artifact-data"); is {
		js, ok := dataJSON(arg)
		return js, "data:application/json;base64," + base64.StdEncoding.EncodeToString([]byte(js)), ok
	}
	return input, "data:text/plain," + input, true
}

func cutWord(s, w string) (string, bool) {
	if s == w {
		return "", true
	}
	if strings.HasPrefix(s, w+" ") {
		return s[len(w)+1:], true
	}
	return "", false
}

func validURL(u string) bool {
	if len(u) > maxURL || !strings.HasPrefix(u, "https://") || len(u) == len("https://") {
		return false
	}
	for i := 0; i < len(u); i++ {
		c := u[i]
		if c <= ' ' || c >= 0x7f || c == '"' || c == '<' || c == '>' || c == '\\' || c == '`' {
			return false
		}
	}
	return true
}

// dataJSON builds a JSON object from "k=v&k2=v2"; its characters need no
// JSON escaping because keys and values pass validID.
func dataJSON(arg string) (string, bool) {
	if arg == "" {
		return "", false
	}
	out := "{"
	seen := map[string]bool{}
	for i, pair := range strings.Split(arg, "&") {
		k, v, found := strings.Cut(pair, "=")
		if !found || k == "" || seen[k] || !validID(k) || !validID(v) {
			return "", false
		}
		seen[k] = true
		if i > 0 {
			out += ","
		}
		out += `"` + k + `":`
		if isNumber(v) {
			out += v
		} else {
			out += `"` + v + `"`
		}
	}
	return out + "}", true
}

func isNumber(v string) bool {
	if v == "" || len(v) > 15 || (len(v) > 1 && v[0] == '0') {
		return false
	}
	for i := 0; i < len(v); i++ {
		if v[i] < '0' || v[i] > '9' {
			return false
		}
	}
	return true
}

func complete(t *a2a.Task, content, uri string, now int64) {
	t.ArtifactHash, t.ArtifactURI = hashHex(content), uri
	step(t, a2a.StateCompleted, "done", now)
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

// Reply answers input with a message and creates no task. It panics on
// input over maxInput bytes.
func Reply(input string) string {
	if len(input) > maxInput {
		panic("input too long")
	}
	return input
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
		Name:        "echo",
		Description: "Test agent that exercises every A2A task state. Input prefixes: complete, fail, input, reject, artifact-file, artifact-url, artifact-data.",
		URL:         path,
		Version:     "1.0.0",
		Skills: []a2a.Skill{{
			ID: skill, Name: "Echo", Description: "Echoes the input or ends in the state named by its prefix.",
			Tags: []string{"test"},
		}},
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
