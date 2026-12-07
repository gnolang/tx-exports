package timefork

import (
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/g1gjt893waecpsx3x75rc5h86r0sug6hgdcasn5w/statediff/v3"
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

// ScopedDiff tags a diff entry with the tree it applies to.
type ScopedDiff struct {
	Scope string
	Entry statediff.DiffEntry
}

const (
	ScopeTreasury = "treasury"
	ScopeParams    = "params"
	ScopeSigners   = "signers"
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
	Diff       []ScopedDiff
	Summary    statediff.DiffSummary
	PreviewVer int // state version at preview time
	Previewed  bool
}

// ---------------------------------------------------------------------------
// Realm state
// ---------------------------------------------------------------------------

var (
	treasury     *avl.Tree // key -> balance (string)
	params       *avl.Tree // key -> value (string)
	signers      *avl.Tree // address -> "1"
	proposals    *avl.Tree // id(string) -> Proposal
	nextProposal int
	stateVersion int
	initialized  bool
	maxProposals = 500
	// initialSigner is injected at deploy time (see README deploy notes):
	// the address of the account that deploys the realm. Only this address
	// may call Init, which closes the front-running window between
	// deployment and initialization.
	initialSigner = "g1gjt893waecpsx3x75rc5h86r0sug6hgdcasn5w"
)

const (
	maxTitleLen  = 120
	maxActionLen = 20
	maxKeyLen    = 64
	maxValueLen  = 64
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// callerOf returns the EOA address that called the realm directly.
//
// Cross-realm calls are refused: governance actions must originate in a
// user transaction, never from another realm. Authenticating with
// unsafe.OriginCaller() would be a tx.origin-style vulnerability — a
// malicious realm invoked by a signer could act as that signer. Using
// cur.Previous() + IsUserCall() binds identity to the immediate caller
// and requires it to be a plain user account.
func callerOf(cur realm) string {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("timefork: only direct user calls allowed")
	}
	return prev.Address().String()
}

func requireInitialized() {
	if !initialized {
		panic("timefork: not initialized")
	}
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

func signerCount() int {
	n := 0
	currentSigners().Iterate("", "", func(key string, value any) bool {
		n++
		return false
	})
	return n
}

// allSignersVoted reports whether every current signer has cast a vote on
// the proposal. Execution requires this: no proposal can be finalized
// before all signers have weighed in, which prevents premature
// finalization and stale-vote timing attacks.
func allSignersVoted(v Proposal) bool {
	all := true
	currentSigners().Iterate("", "", func(key string, value any) bool {
		if !v.Voters.Has(key) {
			all = false
		}
		return false
	})
	return all
}

// applyActions runs actions against three statediff overlays — one per
// target tree — and returns the combined, scoped diff. Action kinds are
// routed to their real stores: transfers touch the treasury, params touch
// the params tree, and signer rotation touches the signers tree.
func applyActions(tO, pO, sO *statediff.OverlayTree, actions []Action) []ScopedDiff {
	for _, a := range actions {
		switch a.Kind {
		case ActionTransfer:
			if a.Key == "" {
				panic("timefork: transfer key required")
			}
			if !hasPrefix(a.Key, "treasury/") {
				panic("timefork: transfer key must be under treasury/")
			}
			if a.Value == "" || !isDigits(a.Value) {
				panic("timefork: transfer amount must be a non-negative integer")
			}
			tO.Set(a.Key, a.Value)
		case ActionSetParam:
			if a.Key == "" {
				panic("timefork: param key required")
			}
			pO.Set(a.Key, a.Value)
		case ActionRotateSigner:
			if a.Value == "1" {
				sO.Set(a.Key, "1")
			} else {
				if currentSigners().Size() <= 1 && currentSigners().Has(a.Key) {
					panic("timefork: cannot remove the last signer")
				}
				sO.Remove(a.Key)
			}
		default:
			panic("timefork: unknown action kind")
		}
	}
	diffs := []ScopedDiff{}
	for _, e := range tO.ComputeDiff() {
		diffs = append(diffs, ScopedDiff{Scope: ScopeTreasury, Entry: e})
	}
	for _, e := range pO.ComputeDiff() {
		diffs = append(diffs, ScopedDiff{Scope: ScopeParams, Entry: e})
	}
	for _, e := range sO.ComputeDiff() {
		diffs = append(diffs, ScopedDiff{Scope: ScopeSigners, Entry: e})
	}
	return diffs
}

func summarizeScoped(diffs []ScopedDiff) statediff.DiffSummary {
	entries := make([]statediff.DiffEntry, len(diffs))
	for i, d := range diffs {
		entries[i] = d.Entry
	}
	return statediff.Summarize(entries)
}

// ---------------------------------------------------------------------------
// Public realm functions
// ---------------------------------------------------------------------------

// Init seeds the sandbox with a demo treasury and the deployer as the
// initial signer. It can be called exactly once, and only by the address
// that deployed the realm (see initialSigner).
func Init(cur realm) {
	caller := callerOf(cur)
	if initialized {
		panic("timefork: already initialized")
	}
	if initialSigner == "" || caller != initialSigner {
		panic("timefork: only the deployer may initialize")
	}
	initialized = true
	t := currentTreasury()
	t.Set("treasury/main", "100000")
	t.Set("treasury/dev", "25000")
	currentSigners().Set(caller, "1")
}

// SeedTreasury sets an initial balance for a key (signer-only admin helper).
func SeedTreasury(cur realm, key, amount string) {
	caller := callerOf(cur)
	if !currentSigners().Has(caller) {
		panic("timefork: not a signer")
	}
	if !hasPrefix(key, "treasury/") {
		panic("timefork: treasury key must be under treasury/")
	}
	if amount == "" || !isDigits(amount) {
		panic("timefork: amount must be a non-negative integer")
	}
	currentTreasury().Set(key, amount)
}

// Propose creates a proposal. Anyone may propose; only signers may vote
// and execute. The proposal count is capped, and titles/actions are
// length-limited, to keep storage and index render bounded.
func Propose(cur realm, title string, actions []Action) int {
	caller := callerOf(cur)
	requireInitialized()
	if title == "" {
		panic("timefork: title required")
	}
	if len(title) > maxTitleLen {
		panic("timefork: title too long")
	}
	if len(actions) == 0 {
		panic("timefork: at least one action required")
	}
	if len(actions) > maxActionLen {
		panic("timefork: too many actions")
	}
	for _, a := range actions {
		if len(a.Key) > maxKeyLen {
			panic("timefork: action key too long")
		}
		if len(a.Value) > maxValueLen {
			panic("timefork: action value too long")
		}
	}
	if currentProposals().Size() >= maxProposals {
		panic("timefork: proposal limit reached")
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
	if !hasPrefix(key, "treasury/") {
		panic("timefork: transfer key must be under treasury/")
	}
	return Propose(cur, title, []Action{{Kind: ActionTransfer, Key: key, Value: value}})
}

// ProposeSetParam creates a single set-param proposal (CLI-friendly).
func ProposeSetParam(cur realm, title, key, value string) int {
	return Propose(cur, title, []Action{{Kind: ActionSetParam, Key: key, Value: value}})
}

// ProposeRotateSigner creates a single signer-rotation proposal
// (CLI-friendly). Value "1" adds the key as a signer; any other value
// removes it.
func ProposeRotateSigner(cur realm, title, key, value string) int {
	return Propose(cur, title, []Action{{Kind: ActionRotateSigner, Key: key, Value: value}})
}

// DeleteProposal removes a finalized proposal (executed or rejected) from
// the ledger, freeing a proposal slot. Open proposals cannot be deleted —
// they must be voted to a decision first. Signer-only.
func DeleteProposal(cur realm, id int) {
	caller := callerOf(cur)
	if !currentSigners().Has(caller) {
		panic("timefork: only signers may delete proposals")
	}
	key := itoa(id)
	v, ok := currentProposals().Get(key).(Proposal)
	if !ok {
		panic("timefork: proposal not found")
	}
	if v.Status == StatusOpen {
		panic("timefork: open proposals cannot be deleted; vote them to a decision first")
	}
	currentProposals().Remove(key)
}

// PreviewProposal runs the proposal's actions against shadow forks of the
// treasury, params, and signers trees, and stores the resulting scoped diff.
// The live state is untouched.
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
	tO := statediff.NewOverlay(currentTreasury())
	pO := statediff.NewOverlay(currentParams())
	sO := statediff.NewOverlay(currentSigners())
	v.Diff = applyActions(tO, pO, sO, v.Actions)
	v.Summary = summarizeScoped(v.Diff)
	v.PreviewVer = stateVersion
	v.Previewed = true
	currentProposals().Set(key, v)
}

// Vote casts a yes/no vote (one per address, signers only).
func Vote(cur realm, id int, yes bool) {
	caller := callerOf(cur)
	if !currentSigners().Has(caller) {
		panic("timefork: only signers may vote")
	}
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

// Execute finalizes a proposal once every current signer has voted. It
// re-runs the actions against fresh overlays and rejects if the diff no
// longer matches the stored preview (stale-preview protection). A proposal
// that has not been previewed cannot be finalized, and no proposal can be
// finalized before all signers have voted — so a single address cannot
// pass or kill arbitrary proposals by timing.
func Execute(cur realm, id int) {
	caller := callerOf(cur)
	if !currentSigners().Has(caller) {
		panic("timefork: only signers may execute")
	}
	key := itoa(id)
	v, ok := currentProposals().Get(key).(Proposal)
	if !ok {
		panic("timefork: proposal not found")
	}
	if v.Status != StatusOpen {
		panic("timefork: proposal not open")
	}
	if !v.Previewed {
		panic("timefork: proposal must be previewed before execution")
	}
	if !allSignersVoted(v) {
		panic("timefork: all signers must vote before execution")
	}
	if v.Yes <= v.No {
		v.Status = StatusRejected
		currentProposals().Set(key, v)
		return
	}
	tO := statediff.NewOverlay(currentTreasury())
	pO := statediff.NewOverlay(currentParams())
	sO := statediff.NewOverlay(currentSigners())
	diff := applyActions(tO, pO, sO, v.Actions)
	if len(diff) != len(v.Diff) {
		panic("timefork: state changed since preview; re-preview required")
	}
	for i := range diff {
		if diff[i].Scope != v.Diff[i].Scope ||
			diff[i].Entry.Key != v.Diff[i].Entry.Key ||
			diff[i].Entry.Kind != v.Diff[i].Entry.Kind ||
			diff[i].Entry.OldValue != v.Diff[i].Entry.OldValue ||
			diff[i].Entry.NewValue != v.Diff[i].Entry.NewValue {
			panic("timefork: state changed since preview; re-preview required")
		}
	}
	tO.Commit()
	pO.Commit()
	sO.Commit()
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

	s += "## Live treasury\n\n"
	s += "| Key | Balance |\n"
	s += "|---|---|\n"
	currentTreasury().Iterate("", "", func(key string, value any) bool {
		if v, ok := value.(string); ok {
			s += "| `" + sanitize.InlineText(key) + "` | `" + sanitize.InlineText(v) + "` |\n"
		}
		return false
	})

	s += "\n## Signers (" + itoa(signerCount()) + ")\n\n"
	currentSigners().Iterate("", "", func(key string, value any) bool {
		s += "- `" + sanitize.InlineText(key) + "`\n"
		return false
	})

	s += "\n## Actions\n\n"
	s += "- [Propose a transfer](" + helpLink() + ") — call `ProposeTransfer` from the browser\n"
	s += "- [Vote / Execute](" + helpLink() + ") — governance actions\n"

	s += "\n## Proposals\n\n"
	currentProposals().Iterate("", "", func(key string, value any) bool {
		p, ok := value.(Proposal)
		if ok {
			s += "- [" + sanitize.InlineText(p.Title) + "](" + proposalLink(key) + ") — " + statusLabel(p.Status) + "\n"
		}
		return false
	})
	return s
}

func renderProposal(p Proposal) string {
	s := "# Proposal " + itoa(p.ID) + ": " + sanitize.InlineText(p.Title) + "\n\n"
	s += "- Author: `" + sanitize.InlineText(p.Author) + "`\n"
	s += "- Status: **" + statusLabel(p.Status) + "**\n"
	s += "- Votes: yes " + itoa(p.Yes) + " / no " + itoa(p.No) +
		" · signers " + itoa(signerCount()) + " (all must vote)\n"
	s += "- Preview at state v" + itoa(p.PreviewVer) + "\n\n"

	if !p.Previewed {
		s += "_No preview yet. Call PreviewProposal to simulate._\n"
		return s
	}

	s += "## Simulated state diff\n\n"
	s += "| Scope | Key | Change | Old | New |\n"
	s += "|---|---|---|---|---|\n"
	for _, d := range p.Diff {
		s += "| " + sanitize.TableCell(d.Scope) + " | " + sanitize.TableCell(d.Entry.Key) +
			" | " + d.Entry.Kind.String() + " | " + sanitize.TableCell(d.Entry.OldValue) +
			" | " + sanitize.TableCell(d.Entry.NewValue) + " |\n"
	}
	s += "\n**Summary:** +" + itoa(p.Summary.Added) + " added, ~" + itoa(p.Summary.Modified) +
		" modified, −" + itoa(p.Summary.Deleted) + " deleted"
	if p.Summary.Critical > 0 {
		s += ", ⚠️ " + itoa(p.Summary.Critical) + " critical key(s)"
	}
	s += ".\n"
	return s
}

// proposalLink builds the gnoweb render-arg URL for a proposal, e.g.
// "/r/g1…/timefork/v5:proposal/1". The realm's own package path is read
// from the runtime context; the chain domain prefix is stripped.
func proposalLink(key string) string {
	p := unsafe.CurrentRealm().PkgPath()
	if len(p) > 9 && p[:9] == "gno.land/" {
		return "/" + p[9:] + ":proposal/" + key
	}
	return ":proposal/" + key
}

// helpLink builds the gnoweb "$help" URL for this realm (the interactive
// function-call form page), e.g. "/r/g1…/timefork/v2$help". The realm's
// own package path is read from the runtime context; the chain domain
// prefix is stripped to produce a gnoweb-relative path.
func helpLink() string {
	p := unsafe.CurrentRealm().PkgPath()
	if len(p) > 9 && p[:9] == "gno.land/" {
		return "/" + p[9:] + "$help"
	}
	return "$help"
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

func hasPrefix(s, prefix string) bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}
