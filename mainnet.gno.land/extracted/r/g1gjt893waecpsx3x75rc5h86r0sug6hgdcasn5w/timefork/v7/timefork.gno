package timefork

import (
	"chain/runtime/unsafe"
	"time"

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
	VoterProof *avl.Tree // address -> preview digest the voter approved
	Diff       []ScopedDiff
	Summary    statediff.DiffSummary
	PreviewVer int // state version at preview time
	Previewed  bool
	// PreviewDigest is the exact, length-prefixed serialisation of the
	// previewed diff. A vote must name this string, so refreshed previews
	// cannot inherit earlier approvals.
	PreviewDigest string
	// Eligible is the signer snapshot the preview was computed for. Votes
	// from addresses outside it are refused, and execution fails if the live
	// signer set changed (the preview must be rerun).
	Eligible *avl.Tree // address -> "1"
	Quorum   int       // yes votes needed: majority of Eligible
	Deadline int64     // unix seconds; after this an under-quorum proposal can be rejected
	// Refused holds a policy refusal (for example a payout above the spending
	// limit). It is visible on the proposal page and blocks execution.
	Refused string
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
	// voteWindowSecs bounds how long a previewed proposal stays open. After
	// it lapses, an under-quorum proposal can be finalized as rejected, so one
	// offline signer cannot hold it open forever.
	voteWindowSecs int64 = 7 * 24 * 60 * 60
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

// sameSigners reports whether the live signer set matches the snapshot the
// proposal was previewed against. A rotation executed after the preview
// invalidates it: the signer must obtain a fresh diff before the proposal can
// commit.
// allEligibleVoted reports whether every signer in the preview snapshot has
// voted. Once they have, a proposal that cannot reach quorum can be rejected
// without waiting for the deadline.
func allEligibleVoted(v Proposal) bool {
	if v.Eligible == nil || v.VoterProof == nil {
		return false
	}
	all := true
	v.Eligible.Iterate("", "", func(signer string, value any) bool {
		if !v.VoterProof.Has(signer) {
			all = false
		}
		return false
	})
	return all
}

func sameSigners(a, b *avl.Tree) bool {
	if a == nil || b == nil || a.Size() != b.Size() {
		return false
	}
	same := true
	a.Iterate("", "", func(key string, value any) bool {
		if !b.Has(key) {
			same = false
		}
		return false
	})
	return same
}

// transferAmount moves gross from treasury/main to a destination key. The
// optional params/spend_limit caps a single payout, which gives the sandbox a
// policy with visible consequences: lowering the limit through one proposal
// makes a later payout above it refuse.
func transferAmount(tO, pO *statediff.OverlayTree, dest, rawAmount string) (bool, string) {
	if dest == "" || !hasPrefix(dest, "treasury/") {
		panic("timefork: transfer destination must be under treasury/")
	}
	if rawAmount == "" || !isDigits(rawAmount) {
		panic("timefork: transfer amount must be a non-negative integer")
	}
	if len(rawAmount) > 15 {
		panic("timefork: transfer amount is too large")
	}
	if dest == "treasury/main" {
		panic("timefork: transfer destination must differ from treasury/main")
	}
	balStr, ok := tO.Get("treasury/main")
	if !ok {
		return false, "treasury/main has no balance"
	}
	bal, ok := atoi(balStr)
	if !ok {
		panic("timefork: treasury/main holds a non-integer balance")
	}
	amount, ok := atoi(rawAmount)
	if !ok {
		panic("timefork: transfer amount must be a non-negative integer")
	}
	if amount > bal {
		return false, "amount exceeds the treasury/main balance"
	}
	if limitStr, has := pO.Get("params/spend_limit"); has {
		limit, ok := atoi(limitStr)
		if !ok {
			panic("timefork: params/spend_limit is not an integer")
		}
		if amount > limit {
			return false, "amount exceeds the spending limit"
		}
	}
	destBal := 0
	if destStr, has := tO.Get(dest); has {
		destBal, ok = atoi(destStr)
		if !ok {
			panic("timefork: destination holds a non-integer balance")
		}
	}
	tO.Set("treasury/main", itoa(bal-amount))
	tO.Set(dest, itoa(destBal+amount))
	return true, ""
}

// applyActions runs actions against three statediff overlays — one per
// target tree — and returns the combined, scoped diff. Action kinds are
// routed to their real stores: transfers touch the treasury, params touch
// the params tree, and signer rotation touches the signers tree.
func applyActions(tO, pO, sO *statediff.OverlayTree, actions []Action) ([]ScopedDiff, string) {
	for _, a := range actions {
		switch a.Kind {
		case ActionTransfer:
			ok, refusal := transferAmount(tO, pO, a.Key, a.Value)
			if !ok {
				return []ScopedDiff{}, refusal
			}
		case ActionSetParam:
			if a.Key == "" {
				panic("timefork: param key required")
			}
			pO.Set(a.Key, a.Value)
		case ActionRotateSigner:
			if sO.Has(a.Key) && sO.Size() <= 1 && a.Value != "1" {
				panic("timefork: cannot remove the last signer")
			}
			if a.Value == "1" {
				sO.Set(a.Key, "1")
			} else {
				sO.Remove(a.Key)
			}
		default:
			panic("timefork: unknown action kind")
		}
	}
	if sO.Size() == 0 {
		panic("timefork: rotation would remove every signer")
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
	return diffs, ""
}

// digestFor builds a length-prefixed canonical string of the preview. Length
// prefixes make it unambiguous even when keys or values contain separators.
func digestFor(v Proposal) string {
	s := "state:" + itoa(len(itoa(v.PreviewVer))) + ":" + itoa(v.PreviewVer) + ";"
	if v.Refused != "" {
		s += "refused:" + itoa(len(v.Refused)) + ":" + v.Refused + ";"
	}
	for _, d := range v.Diff {
		kind := d.Entry.Kind.String()
		s += "entry:" +
			itoa(len(d.Scope)) + ":" + d.Scope + ":" +
			itoa(len(kind)) + ":" + kind + ":" +
			itoa(len(d.Entry.Key)) + ":" + d.Entry.Key + ":" +
			itoa(len(d.Entry.OldValue)) + ":" + d.Entry.OldValue + ":" +
			itoa(len(d.Entry.NewValue)) + ":" + d.Entry.NewValue + ";"
	}
	return s
}

func eligibleSize(p Proposal) int {
	if p.Eligible == nil {
		return 0
	}
	return p.Eligible.Size()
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
	currentParams().Set("params/spend_limit", "50000")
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

// ProposeTransfer creates a single-spend proposal: `value` moves from
// treasury/main to the treasury/<name> destination in `key`. It exists
// because the Gno VM arg converter only accepts primitives, so []Action
// cannot be passed through gnokey/gnoweb.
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
//
// A preview snapshots the eligible signer set, the quorum (a majority of that
// set), the vote deadline, and a canonical digest of the diff. If a later
// preview produces a different digest, all votes are cleared: signers approved
// the change they saw, not merely a proposal ID.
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
	diffs, refusal := applyActions(tO, pO, sO, v.Actions)
	v.Diff = diffs
	v.Summary = summarizeScoped(diffs)
	v.Refused = refusal
	v.PreviewVer = stateVersion
	v.Previewed = true
	v.Eligible = avl.NewTree()
	currentSigners().Iterate("", "", func(signer string, value any) bool {
		v.Eligible.Set(signer, "1")
		return false
	})
	v.Quorum = v.Eligible.Size()/2 + 1
	now := time.Now().Unix()
	v.Deadline = now + voteWindowSecs
	digest := digestFor(v)
	if digest != v.PreviewDigest {
		// The diff changed: earlier approvals no longer apply to what is on
		// screen now.
		v.Voters = avl.NewTree()
		v.VoterProof = avl.NewTree()
		v.Yes = 0
		v.No = 0
	}
	v.PreviewDigest = digest
	currentProposals().Set(key, v)
}

// Vote casts a yes/no vote (one per address, eligible signers only). The
// caller must name the preview digest it approves; a vote for any other
// digest, or one cast before a preview exists, is refused.
func Vote(cur realm, id int, digest string, yes bool) {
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
	if !v.Previewed {
		panic("timefork: proposal must be previewed before voting")
	}
	if digest != v.PreviewDigest {
		panic("timefork: vote does not match the current preview digest")
	}
	if v.Eligible == nil || !v.Eligible.Has(caller) {
		panic("timefork: not eligible for this preview")
	}
	if v.VoterProof.Has(caller) {
		panic("timefork: already voted")
	}
	v.Voters.Set(caller, "1")
	v.VoterProof.Set(caller, digest)
	if yes {
		v.Yes++
	} else {
		v.No++
	}
	currentProposals().Set(key, v)
}

// Execute finalizes a proposal once the quorum has approved the exact preview.
// It re-runs the actions against fresh overlays and rejects if the diff no
// longer matches the stored preview (stale-preview protection), if the live
// signer set differs from the preview's eligible snapshot, or if applying the
// actions would leave no signers. After the deadline an under-quorum proposal
// can be marked rejected, so one offline signer cannot hold it open forever.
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
	if !sameSigners(currentSigners(), v.Eligible) {
		panic("timefork: signer set changed since preview; re-preview required")
	}
	if v.Refused != "" {
		v.Status = StatusRejected
		currentProposals().Set(key, v)
		return
	}
	if v.Yes < v.Quorum || v.Yes <= v.No {
		if allEligibleVoted(v) || time.Now().Unix() >= v.Deadline {
			v.Status = StatusRejected
			currentProposals().Set(key, v)
			return
		}
		panic("timefork: quorum not reached")
	}
	tO := statediff.NewOverlay(currentTreasury())
	pO := statediff.NewOverlay(currentParams())
	sO := statediff.NewOverlay(currentSigners())
	diff, refusal := applyActions(tO, pO, sO, v.Actions)
	if refusal != "" {
		panic("timefork: proposal now refused (" + refusal + "); re-preview required")
	}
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
	if sO.Size() == 0 {
		panic("timefork: rotation would remove every signer")
	}
	tO.Commit()
	pO.Commit()
	sO.Commit()
	v.Status = StatusExecuted
	stateVersion++
	currentProposals().Set(key, v)
}

// PreviewDigest returns the digest a voter must pass to Vote. Empty when the
// proposal has not been previewed.
func PreviewDigest(id int) string {
	v, ok := currentProposals().Get(itoa(id)).(Proposal)
	if !ok || !v.Previewed {
		return ""
	}
	return v.PreviewDigest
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

	s += "\n## Live parameters\n\n"
	s += "| Key | Value |\n"
	s += "|---|---|\n"
	currentParams().Iterate("", "", func(key string, value any) bool {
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
		" · quorum " + itoa(p.Quorum) + " of " + itoa(eligibleSize(p)) + " eligible signers\n"
	s += "- Preview at state v" + itoa(p.PreviewVer)
	if p.Deadline > 0 {
		s += " · voting closes " + time.Unix(p.Deadline, 0).UTC().Format("2006-01-02 15:04 UTC")
	}
	s += "\n\n"

	if !p.Previewed {
		s += "_No preview yet. Call PreviewProposal to simulate._\n"
		return s
	}

	s += "## Preview digest\n\n"
	s += "A vote must name this exact digest. Re-previewing a changed diff clears all votes.\n\n"
	s += "```\n" + p.PreviewDigest + "\n```\n\n"

	if p.Refused != "" {
		s += "## ⚠️ REFUSED BY POLICY\n\n"
		s += sanitize.InlineText(p.Refused) + ". This proposal cannot execute; edit the batch and preview again.\n\n"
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

// atoi parses a non-negative decimal string, reporting overflow instead of
// wrapping. Callers also bound the input length.
func atoi(s string) (int, bool) {
	if s == "" {
		return 0, false
	}
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		d := int(s[i] - '0')
		if n > (922337203685477580-d)/10 {
			return 0, false
		}
		n = n*10 + d
	}
	return n, true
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

