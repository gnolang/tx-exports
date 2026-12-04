package timefork

import (
	"chain/runtime/unsafe"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/g1gjt893waecpsx3x75rc5h86r0sug6hgdcasn5w/statediff"
)

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

type ActionKind uint8

const (
	ActionTransfer ActionKind = iota
	ActionSetParam
	ActionRotateSigner
)

type Action struct {
	Kind  ActionKind
	Key   string
	Value string
}

type ProposalStatus uint8

const (
	StatusOpen ProposalStatus = iota
	StatusExecuted
	StatusRejected
)

type Proposal struct {
	ID         int
	Author     string
	Title      string
	Actions    []Action
	Status     ProposalStatus
	Yes        int
	No         int
	Voters     *avl.Tree // address -> "1"
	Diff       []statediff.DiffEntry
	Summary    statediff.DiffSummary
	PreviewVer int // state version at preview time
}

// ---------------------------------------------------------------------------
// Realm state
// ---------------------------------------------------------------------------

var (
	treasury      *avl.Tree // key -> balance (string)
	params        *avl.Tree // key -> value (string)
	signers       *avl.Tree // address -> "1"
	proposals     *avl.Tree // id(string) -> Proposal
	nextProposal  int
	stateVersion  int
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func callerOf(cur realm) string {
	if !cur.IsCurrent() {
		panic("timefork: not a live realm call")
	}
	return unsafe.OriginCaller().String()
}

func currentTreasury() *avl.Tree {
	if treasury == nil {
		treasury = avl.NewTree()
	}
	return treasury
}

func currentParams() *avl.Tree {
	if params == nil {
		params = avl.NewTree()
	}
	return params
}

func currentSigners() *avl.Tree {
	if signers == nil {
		signers = avl.NewTree()
	}
	return signers
}

func currentProposals() *avl.Tree {
	if proposals == nil {
		proposals = avl.NewTree()
	}
	return proposals
}

// applyActions runs actions against a statediff overlay. Returns the diff.
func applyActions(o *statediff.OverlayTree, actions []Action) []statediff.DiffEntry {
	for _, a := range actions {
		switch a.Kind {
		case ActionTransfer:
			if a.Value == "" {
				panic("timefork: transfer amount required")
			}
			o.Set(a.Key, a.Value)
		case ActionSetParam:
			o.Set(a.Key, a.Value)
		case ActionRotateSigner:
			if a.Value == "1" {
				o.Set(a.Key, "1")
			} else {
				o.Remove(a.Key)
			}
		default:
			panic("timefork: unknown action kind")
		}
	}
	return o.ComputeDiff()
}

// ---------------------------------------------------------------------------
// Public realm functions
// ---------------------------------------------------------------------------

// Init seeds the sandbox with a demo treasury and signers.
func Init(cur realm) {
	callerOf(cur)
	t := currentTreasury()
	t.Set("treasury/main", "100000")
	t.Set("treasury/dev", "25000")
	s := currentSigners()
	s.Set(callerOf(cur), "1")
}

// SeedTreasury sets an initial balance for a key (admin helper).
func SeedTreasury(cur realm, key, amount string) {
	caller := callerOf(cur)
	if !currentSigners().Has(caller) {
		panic("timefork: not a signer")
	}
	currentTreasury().Set(key, amount)
}

// Propose creates a proposal.
func Propose(cur realm, title string, actions []Action) int {
	caller := callerOf(cur)
	if title == "" {
		panic("timefork: title required")
	}
	if len(actions) == 0 {
		panic("timefork: at least one action required")
	}
	nextProposal++
	p := Proposal{
		ID:      nextProposal,
		Author:  caller,
		Title:   title,
		Actions: actions,
		Status:  StatusOpen,
		Voters:  avl.NewTree(),
	}
	currentProposals().Set(itoa(nextProposal), p)
	return nextProposal
}

// ProposeTransfer creates a single-transfer proposal. It exists because the
// Gno VM arg converter only accepts primitives, so []Action cannot be passed
// through gnokey/gnoweb; this helper keeps the realm fully usable from
// standard tooling.
func ProposeTransfer(cur realm, title, key, value string) int {
	return Propose(cur, title, []Action{{Kind: ActionTransfer, Key: key, Value: value}})
}

// ProposeSetParam creates a single set-param proposal (CLI-friendly).
func ProposeSetParam(cur realm, title, key, value string) int {
	return Propose(cur, title, []Action{{Kind: ActionSetParam, Key: key, Value: value}})
}

// PreviewProposal runs the proposal's actions against a shadow fork of the
// current treasury and stores the resulting diff. The live state is untouched.
func PreviewProposal(cur realm, id int) {
	callerOf(cur)
	key := itoa(id)
	v, ok := currentProposals().Get(key).(Proposal)
	if !ok {
		panic("timefork: proposal not found")
	}
	if v.Status != StatusOpen {
		panic("timefork: proposal not open")
	}
	o := statediff.NewOverlay(currentTreasury())
	diff := applyActions(o, v.Actions)
	v.Diff = diff
	v.Summary = statediff.Summarize(diff)
	v.PreviewVer = stateVersion
	currentProposals().Set(key, v)
}

// Vote casts a yes/no vote (one per address).
func Vote(cur realm, id int, yes bool) {
	caller := callerOf(cur)
	key := itoa(id)
	v, ok := currentProposals().Get(key).(Proposal)
	if !ok {
		panic("timefork: proposal not found")
	}
	if v.Status != StatusOpen {
		panic("timefork: proposal not open")
	}
	if v.Voters.Has(caller) {
		panic("timefork: already voted")
	}
	v.Voters.Set(caller, "1")
	if yes {
		v.Yes++
	} else {
		v.No++
	}
	currentProposals().Set(key, v)
}

// Execute commits a proposal if it has more yes than no votes. It re-runs
// the actions against a fresh overlay and rejects if the diff no longer
// matches the stored preview (stale-preview protection).
func Execute(cur realm, id int) {
	callerOf(cur)
	key := itoa(id)
	v, ok := currentProposals().Get(key).(Proposal)
	if !ok {
		panic("timefork: proposal not found")
	}
	if v.Status != StatusOpen {
		panic("timefork: proposal not open")
	}
	if v.Yes <= v.No {
		v.Status = StatusRejected
		currentProposals().Set(key, v)
		return
	}
	o := statediff.NewOverlay(currentTreasury())
	diff := applyActions(o, v.Actions)
	if len(diff) != len(v.Diff) {
		panic("timefork: state changed since preview; re-preview required")
	}
	for i := range diff {
		if diff[i].Key != v.Diff[i].Key || diff[i].Kind != v.Diff[i].Kind ||
			diff[i].OldValue != v.Diff[i].OldValue || diff[i].NewValue != v.Diff[i].NewValue {
			panic("timefork: state changed since preview; re-preview required")
		}
	}
	o.Commit()
	v.Status = StatusExecuted
	stateVersion++
	currentProposals().Set(key, v)
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

func Render(path string) string {
	if path == "" || path == "/" {
		return renderIndex()
	}
	// normalize: accept both "/proposal/1" and "proposal/1"
	if len(path) > 0 && path[0] == '/' {
		path = path[1:]
	}
	if len(path) >= 9 && path[:9] == "proposal/" {
		id := path[9:]
		if !isDigits(id) {
			return "invalid proposal id"
		}
		v, ok := currentProposals().Get(id).(Proposal)
		if !ok {
			return "proposal not found"
		}
		return renderProposal(v)
	}
	return "unknown path"
}

func renderIndex() string {
	s := "# TimeFork — Governance Sandbox\n\n"
	s += "A copy-on-write state-diff preview engine for Gno.land.\n\n"
	s += "## Proposals\n\n"
	currentProposals().Iterate("", "", func(key string, value any) bool {
		p, ok := value.(Proposal)
		if ok {
			s += "- [" + sanitize.InlineText(p.Title) + "](/proposal/" + key + ") — " + statusLabel(p.Status) + "\n"
		}
		return false
	})
	return s
}

func renderProposal(p Proposal) string {
	s := "# Proposal " + itoa(p.ID) + ": " + sanitize.InlineText(p.Title) + "\n\n"
	s += "- Author: `" + sanitize.InlineText(p.Author) + "`\n"
	s += "- Status: **" + statusLabel(p.Status) + "**\n"
	s += "- Votes: yes " + itoa(p.Yes) + " / no " + itoa(p.No) + "\n"
	s += "- Preview at state v" + itoa(p.PreviewVer) + "\n\n"

	if len(p.Diff) == 0 {
		s += "_No preview yet. Call PreviewProposal to simulate._\n"
		return s
	}

	s += "## Simulated state diff\n\n"
	s += "| Key | Change | Old | New |\n"
	s += "|---|---|---|---|\n"
	for _, e := range p.Diff {
		s += "| `" + sanitize.InlineText(e.Key) + "` | " + e.Kind.String() + " | `" +
			sanitize.InlineText(e.OldValue) + "` | `" + sanitize.InlineText(e.NewValue) + "` |\n"
	}
	s += "\n**Summary:** +" + itoa(p.Summary.Added) + " added, ~" + itoa(p.Summary.Modified) +
		" modified, −" + itoa(p.Summary.Deleted) + " deleted"
	if p.Summary.Critical > 0 {
		s += ", ⚠️ " + itoa(p.Summary.Critical) + " critical key(s)"
	}
	s += ".\n"
	return s
}

func statusLabel(s ProposalStatus) string {
	switch s {
	case StatusOpen:
		return "OPEN"
	case StatusExecuted:
		return "EXECUTED"
	case StatusRejected:
		return "REJECTED"
	}
	return "UNKNOWN"
}

// ---------------------------------------------------------------------------
// Small helpers (no strconv dependency needed)
// ---------------------------------------------------------------------------

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}
