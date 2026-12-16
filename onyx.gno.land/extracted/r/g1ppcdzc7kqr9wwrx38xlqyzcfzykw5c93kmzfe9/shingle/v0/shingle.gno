// Package shingle is the Shingle registry and demo service. It stores
// community-drafted agent cards for any realm, lets the address in a realm's
// path approve or replace them, and tracks "draft a card" requests as A2A
// tasks.
//
// Two roles: an immutable deployer address, and a rotatable operator that
// acts as both the service key (RequestDraft) and the worker key (ClaimTask,
// CompleteDraft, FailTask). Only the deployer can hand the operator role to
// another address, so a lost or compromised operator key can always be
// replaced.
package shingle

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	selfPath     = "gno.land/r/g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9/shingle/v0"
	interfaceURL = "https://shingle-tavern.fly.dev"
	cardVersion  = "0.1.0"
	draftSkill   = "draft_card"

	realmPrefix   = "gno.land/r/"
	maxPathLen    = 200
	maxSpecLines  = 32
	maxSpecBytes  = 4096
	maxReasonLen  = 200
	maxDailyReqs  = 5  // new RequestDraft tasks per UTC day (~7.7 KB deposit each)
	maxDailyWrite = 60 // all operator writes together per UTC day
	maxOpenTasks  = 100
	recentEntries = 10
	boardTasks    = 50
	rebumpBlocks  = 100 // a repeat Replace by the same owner within this many blocks keeps its place in "Recent signs"

	statusDraft    = "draft"
	statusApproved = "approved"
)

// Entry is a stored card for one realm path. Only the source of truth is
// stored; the card JSON and sign are built on read.
type Entry struct {
	Name, Description, SkillsSpec string
	Status                        string // "draft" | "approved"
	TaskID                        uint64
	ApprovedBy                    address
	UpdatedHeight                 int64
}

// deployer can rotate the operator. It never changes.
const deployer address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"

var (
	operator = deployer

	tasks    = shingle.NewTaskBook(maxOpenTasks)
	drafts   = avl.NewTree() // realm path -> *Entry
	recent   = avl.NewTree() // padded height + "|" + path -> path
	recentAt = avl.NewTree() // realm path -> its key in recent (one per path)
	openBy   = avl.NewTree() // realm path -> id of its open task; removed when the task ends

	reqDay, opDay     int64 // UTC day of the counters below
	reqCount, opCount int

	nDraft, nApproved int

	card               *shingle.Card
	cardJSON, cardSign string // own card, built once in init
	chainID            string // captured in init: read-only calls may not see it
)

func init() {
	chainID = runtime.ChainID()
	card = shingle.NewCard(
		"Shingle",
		"Drafts, stores and approves A2A agent cards for Gno realms. Ask Shingle to draft a card for any realm; the address in the realm's path can approve it.",
		cardVersion, selfPath, chainID, interfaceURL,
	)
	card.AddSkill(shingle.Skill{
		ID: "draft_card", Name: "Draft a card",
		Description: "Ask Shingle to draft an agent card for a realm. Runs through Shingle's A2A endpoint as a task and is signed by Shingle's operator key, not by you.",
		Tags:        []string{"operator"},
		Examples:    []string{"Draft a card for gno.land/r/gnoland/wugnot"},
		Kind:        shingle.Write, Function: "RequestDraft",
		Params: []shingle.Param{{Name: "realmPath", Type: "string"}},
	})
	card.AddSkill(shingle.Skill{
		ID: "get_card", Name: "Get a card",
		Description: "Read the stored agent card JSON (draft or approved) for a realm path. Empty if none.",
		Kind:        shingle.Read, Function: "CardJSON",
		Params: []shingle.Param{{Name: "realmPath", Type: "string"}},
	})
	card.AddSkill(shingle.Skill{
		ID: "task_status", Name: "Task status",
		Description: "Read one draft task as JSON: state, input realm, result and reason.",
		Kind:        shingle.Read, Function: "TaskJSON",
		Params: []shingle.Param{{Name: "id", Type: "uint64"}},
	})
	card.AddSkill(shingle.Skill{
		ID: "approve_draft", Name: "Approve a draft",
		Description: "Approve the community draft for your realm. Only the g1 address in the realm path can sign this.",
		Kind:        shingle.Write, Function: "Approve",
		Params: []shingle.Param{{Name: "realmPath", Type: "string"}},
	})
	card.AddSkill(shingle.Skill{
		ID: "replace_card", Name: "Replace a card",
		Description: "Publish your own card for your realm (stored as approved). Only the g1 address in the realm path can sign this.",
		Kind:        shingle.Write, Function: "Replace",
		Params: []shingle.Param{
			{Name: "realmPath", Type: "string"},
			{Name: "name", Type: "string"},
			{Name: "description", Type: "string"},
			{Name: "spec", Type: "string"},
		},
	})
	cardJSON = card.JSON()
	cardSign = card.Sign("VERIFIED")
}

// ---- roles ----

// Deployer returns the address that can rotate the operator.
func Deployer() address {
	return deployer
}

// Operator returns the service/worker address.
func Operator() address {
	return operator
}

// SetOperator hands the operator role to addr. Only the deployer.
func SetOperator(cur realm, addr address) {
	if cur.Previous().Address() != deployer {
		panic("shingle: deployer only")
	}
	if !addr.IsValid() {
		panic("shingle: invalid address")
	}
	operator = addr
}

func assertOperator(cur realm) {
	if cur.Previous().Address() != operator {
		panic("shingle: operator only")
	}
}

// checkOperatorWrite asserts the caller is the current operator and that
// the daily operator write cap has room. It does not count; each entry point
// calls countOperatorWrite only after all its checks pass.
func checkOperatorWrite(cur realm) {
	assertOperator(cur)
	if operatorWritesToday() >= maxDailyWrite {
		panic("shingle: daily operator write cap reached")
	}
}

// countOperatorWrite counts one operator write for today.
func countOperatorWrite() {
	if d := utcDay(); d != opDay {
		opDay = d
		opCount = 0
	}
	opCount++
}

func utcDay() int64 {
	return time.Now().Unix() / 86400
}

// requestsToday and operatorWritesToday read the counters with a same-day
// guard, so a stale counter from an earlier day reads as 0.
func requestsToday() int {
	if reqDay != utcDay() {
		return 0
	}
	return reqCount
}

func operatorWritesToday() int {
	if opDay != utcDay() {
		return 0
	}
	return opCount
}

// ---- entry points ----

// RequestDraft records an A2A "draft_card" task for realmPath and returns
// its id. If an open task for the same path exists, its id is returned.
// At most 5 new requests per UTC day; every call is an operator write.
// Counters move only after every check has passed.
func RequestDraft(cur realm, realmPath string) uint64 {
	checkOperatorWrite(cur)
	validatePath(realmPath)
	if e := getEntry(realmPath); e != nil && e.Status == statusApproved {
		panic("shingle: already approved")
	}
	if v := openBy.Get(realmPath); v != nil {
		id := v.(uint64)
		if t, ok := tasks.Get(id); ok && !tasks.IsTerminal(t.State) {
			countOperatorWrite()
			return id
		}
	}
	if requestsToday() >= maxDailyReqs {
		panic("shingle: daily request cap reached")
	}
	id := tasks.Submit(operator, draftSkill, realmPath, runtime.ChainHeight())
	openBy.Set(realmPath, id)
	if d := utcDay(); d != reqDay {
		reqDay = d
		reqCount = 0
	}
	reqCount++
	countOperatorWrite()
	return id
}

// ClaimTask moves task id from SUBMITTED to WORKING. Operator only.
func ClaimTask(cur realm, id uint64) {
	checkOperatorWrite(cur)
	tasks.Transition(id, shingle.Working, "", "", runtime.ChainHeight())
	countOperatorWrite()
}

// CompleteDraft stores the drafted card for the task's realm path as a
// community draft and completes the task. Operator only; the task must be
// WORKING.
func CompleteDraft(cur realm, id uint64, name, description, spec string) {
	checkOperatorWrite(cur)
	t := mustTask(id)
	if t.Skill != draftSkill {
		panic("shingle: task is not a draft_card task")
	}
	realmPath := t.Input
	buildCard(realmPath, name, description, spec) // validate only
	old := getEntry(realmPath)
	if old != nil && old.Status == statusApproved {
		panic("shingle: already approved")
	}
	h := runtime.ChainHeight()
	finish(id, shingle.Completed, realmPath, "")
	if old == nil {
		nDraft++
	}
	putEntry(realmPath, &Entry{
		Name: name, Description: description, SkillsSpec: spec,
		Status: statusDraft, TaskID: id, UpdatedHeight: h,
	}, true)
	countOperatorWrite()
}

// FailTask moves task id from WORKING to FAILED with a reason. Operator only.
func FailTask(cur realm, id uint64, reason string) {
	checkOperatorWrite(cur)
	checkReason(reason)
	finish(id, shingle.Failed, "", reason)
	countOperatorWrite()
}

// RejectTask moves task id from SUBMITTED or WORKING to REJECTED with a
// reason. Operator only.
func RejectTask(cur realm, id uint64, reason string) {
	checkOperatorWrite(cur)
	checkReason(reason)
	t := mustTask(id)
	if t.State != shingle.Submitted && t.State != shingle.Working {
		panic("shingle: only a SUBMITTED or WORKING task can be rejected")
	}
	finish(id, shingle.Rejected, "", reason)
	countOperatorWrite()
}

func checkReason(reason string) {
	if len(reason) > maxReasonLen {
		panic("shingle: reason longer than " + strconv.Itoa(maxReasonLen) + " bytes")
	}
}

// finish moves task id to a terminal state and frees its realm path for a
// new request.
func finish(id uint64, to shingle.State, result, reason string) {
	t := mustTask(id)
	tasks.Transition(id, to, result, reason, runtime.ChainHeight())
	if v := openBy.Get(t.Input); v != nil && v.(uint64) == id {
		openBy.Remove(t.Input)
	}
}

// CancelTask cancels task id. Only the current operator (tasks are owned by
// whichever operator submitted them, so the owner check alone would lock a
// rotated-in operator out of older tasks and leave a rotated-out one in).
func CancelTask(cur realm, id uint64) {
	checkOperatorWrite(cur)
	finish(id, shingle.Canceled, "", "canceled by operator")
	countOperatorWrite()
}

// Approve marks the community draft for realmPath as approved. Only the g1
// address in the realm path may approve.
func Approve(cur realm, realmPath string) {
	validatePath(realmPath)
	caller := assertPathOwner(cur, realmPath)
	e := getEntry(realmPath)
	if e == nil || e.Status != statusDraft {
		panic("shingle: no draft to approve")
	}
	nDraft--
	nApproved++
	putEntry(realmPath, &Entry{
		Name: e.Name, Description: e.Description, SkillsSpec: e.SkillsSpec,
		Status: statusApproved, TaskID: e.TaskID, ApprovedBy: caller,
		UpdatedHeight: runtime.ChainHeight(),
	}, true)
}

// Replace publishes the path owner's own card for realmPath, stored as
// approved. Only the g1 address in the realm path; works with or without a
// prior draft. A repeat Replace by the same owner within 100 blocks of the
// card's last bump updates the card but keeps its place in "Recent signs"
// and its UpdatedHeight, so the cooldown runs from the last bump rather
// than sliding with every repeat.
func Replace(cur realm, realmPath, name, description, spec string) {
	validatePath(realmPath)
	caller := assertPathOwner(cur, realmPath)
	buildCard(realmPath, name, description, spec) // validate only
	old := getEntry(realmPath)
	if old == nil {
		nApproved++
	} else if old.Status == statusDraft {
		nDraft--
		nApproved++
	}
	h := runtime.ChainHeight()
	repeat := old != nil && old.Status == statusApproved && old.ApprovedBy == caller &&
		h-old.UpdatedHeight < rebumpBlocks
	if repeat {
		h = old.UpdatedHeight
	}
	putEntry(realmPath, &Entry{
		Name: name, Description: description, SkillsSpec: spec,
		Status: statusApproved, ApprovedBy: caller,
		UpdatedHeight: h,
	}, !repeat)
}

func assertPathOwner(cur realm, realmPath string) address {
	owner, ok := pathOwner(realmPath)
	if !ok {
		panic("shingle: namespaced realms cannot be approved by draft")
	}
	caller := cur.Previous().Address()
	if caller != owner {
		panic("shingle: only the address in the realm path can do this")
	}
	return caller
}

// ---- read-only ----

// CardJSON returns the stored card JSON for realmPath, or "".
func CardJSON(realmPath string) string {
	if e := getEntry(realmPath); e != nil {
		return entryCard(realmPath, e).JSON()
	}
	return ""
}

// CardStatus returns "", "draft" or "approved".
func CardStatus(realmPath string) string {
	if e := getEntry(realmPath); e != nil {
		return e.Status
	}
	return ""
}

// TaskJSON returns task id as JSON, or "" if it does not exist.
func TaskJSON(id uint64) string {
	t, ok := tasks.Get(id)
	if !ok {
		return ""
	}
	return taskJSON(t)
}

// ListTasksJSON returns up to limit tasks (max 50), newest first, as a JSON
// array.
func ListTasksJSON(offset, limit int) string {
	var b strings.Builder
	b.WriteString("[")
	for i, t := range tasks.List(offset, limit) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(taskJSON(t))
	}
	b.WriteString("]")
	return b.String()
}

// Stats returns counts as JSON: drafts, approved, requests and operator
// writes today (UTC), and tasks by state.
func Stats() string {
	var b strings.Builder
	b.WriteString(`{"drafts":`)
	b.WriteString(strconv.Itoa(nDraft))
	b.WriteString(`,"approved":`)
	b.WriteString(strconv.Itoa(nApproved))
	b.WriteString(`,"requestsToday":`)
	b.WriteString(strconv.Itoa(requestsToday()))
	b.WriteString(`,"operatorWritesToday":`)
	b.WriteString(strconv.Itoa(operatorWritesToday()))
	b.WriteString(`,"tasks":{`)
	counts := tasks.CountByState()
	for i, s := range states {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(shingle.Quote(string(s)))
		b.WriteString(":")
		b.WriteString(strconv.Itoa(counts[s]))
	}
	b.WriteString("}}")
	return b.String()
}

var states = []shingle.State{
	shingle.Submitted, shingle.Working, shingle.InputRequired, shingle.AuthRequired,
	shingle.Completed, shingle.Failed, shingle.Canceled, shingle.Rejected,
}

func taskJSON(t shingle.Task) string {
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(t.ID, 10))
	b.WriteString(`,"skill":`)
	b.WriteString(shingle.Quote(t.Skill))
	b.WriteString(`,"input":`)
	b.WriteString(shingle.Quote(t.Input))
	b.WriteString(`,"state":`)
	b.WriteString(shingle.Quote(string(t.State)))
	b.WriteString(`,"result":`)
	b.WriteString(shingle.Quote(t.Result))
	b.WriteString(`,"reason":`)
	b.WriteString(shingle.Quote(t.Reason))
	b.WriteString(`,"createdHeight":`)
	b.WriteString(strconv.FormatInt(t.CreatedHeight, 10))
	b.WriteString(`,"updatedHeight":`)
	b.WriteString(strconv.FormatInt(t.UpdatedHeight, 10))
	b.WriteString("}")
	return b.String()
}

// ---- helpers ----

func mustTask(id uint64) shingle.Task {
	t, ok := tasks.Get(id)
	if !ok {
		panic("shingle: task " + strconv.FormatUint(id, 10) + " not found")
	}
	return t
}

// entryCard rebuilds the card for a stored entry. The entry was validated
// by buildCard when it was written.
func entryCard(realmPath string, e *Entry) *shingle.Card {
	return buildCard(realmPath, e.Name, e.Description, e.SkillsSpec)
}

func getEntry(realmPath string) *Entry {
	v := drafts.Get(realmPath)
	if v == nil {
		return nil
	}
	return v.(*Entry)
}

// putEntry stores e. With bump, the path moves to the top of "Recent
// signs"; a path is listed there at most once.
func putEntry(realmPath string, e *Entry, bump bool) {
	drafts.Set(realmPath, e)
	if v := recentAt.Get(realmPath); v != nil {
		if !bump {
			return
		}
		recent.Remove(v.(string))
	}
	k := recentKey(e.UpdatedHeight, realmPath)
	recent.Set(k, realmPath)
	recentAt.Set(realmPath, k)
}

func recentKey(h int64, realmPath string) string {
	s := strconv.FormatInt(h, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s + "|" + realmPath
}

// validatePath panics unless p is a well-formed realm path.
func validatePath(p string) {
	if msg := pathError(p); msg != "" {
		panic(msg)
	}
}

// pathError returns why p is not a well-formed realm path, or "". A
// well-formed path is gno.land/r/ followed by at least 2 segments, each
// matching [a-z][a-z0-9]*([_-][a-z0-9]+)* (so no ".", no empty segment).
// The first segment is a g1 address or a namespace.
func pathError(p string) string {
	if !strings.HasPrefix(p, realmPrefix) {
		return "shingle: realm path must start with gno.land/r/"
	}
	if len(p) > maxPathLen {
		return "shingle: realm path longer than " + strconv.Itoa(maxPathLen) + " bytes"
	}
	segs := strings.Split(p[len(realmPrefix):], "/")
	if len(segs) < 2 {
		return "shingle: realm path needs at least 2 segments after gno.land/r/"
	}
	for _, seg := range segs {
		if !validSegment(seg) {
			return "shingle: realm path has an invalid segment"
		}
	}
	return ""
}

// validSegment reports whether s matches [a-z][a-z0-9]*([_-][a-z0-9]+)*.
func validSegment(s string) bool {
	if s == "" || s[0] < 'a' || s[0] > 'z' {
		return false
	}
	afterSep := false
	for i := 1; i < len(s); i++ {
		c := s[i]
		switch {
		case (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'):
			afterSep = false
		case c == '_' || c == '-':
			if afterSep {
				return false
			}
			afterSep = true
		default:
			return false
		}
	}
	return !afterSep
}

// pathOwner returns the g1 address that owns realmPath, if its first
// segment is one. Namespaced realms return false.
func pathOwner(p string) (address, bool) {
	if !strings.HasPrefix(p, realmPrefix) {
		return "", false
	}
	seg := p[len(realmPrefix):]
	if i := strings.Index(seg, "/"); i >= 0 {
		seg = seg[:i]
	}
	if !strings.HasPrefix(seg, "g1") {
		return "", false
	}
	addr := address(seg)
	if !addr.IsValid() {
		return "", false
	}
	return addr, true
}

// buildCard parses a skills spec and builds the card through the package,
// so the package validates every field.
//
// Spec: one skill per line, 5 tab-separated fields:
// id \t kind \t function \t params \t description
// params is "name:type,name:type" or "-". Trailing newlines are ignored.
func buildCard(realmPath, name, description, spec string) *shingle.Card {
	if len(spec) > maxSpecBytes {
		panic("shingle: spec longer than " + strconv.Itoa(maxSpecBytes) + " bytes")
	}
	lines := strings.Split(strings.TrimRight(spec, "\n"), "\n")
	if len(lines) > maxSpecLines {
		panic("shingle: spec has more than " + strconv.Itoa(maxSpecLines) + " lines")
	}
	c := shingle.NewCard(name, description, cardVersion, realmPath, chainID, interfaceURL)
	for i, line := range lines {
		f := strings.Split(line, "\t")
		if len(f) != 5 {
			panic("shingle: spec line " + strconv.Itoa(i+1) + " must have 5 tab-separated fields")
		}
		c.AddSkill(shingle.Skill{
			ID:          f[0],
			Name:        f[2],
			Kind:        shingle.Kind(f[1]),
			Function:    f[2],
			Params:      parseParams(i+1, f[3]),
			Description: f[4],
		})
	}
	return c
}

func parseParams(line int, s string) []shingle.Param {
	if s == "-" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([]shingle.Param, 0, len(parts))
	for _, p := range parts {
		nt := strings.Split(p, ":")
		if len(nt) != 2 || nt[0] == "" || nt[1] == "" {
			panic("shingle: spec line " + strconv.Itoa(line) + " has a bad param " + strconv.Quote(p))
		}
		out = append(out, shingle.Param{Name: nt[0], Type: nt[1]})
	}
	return out
}
