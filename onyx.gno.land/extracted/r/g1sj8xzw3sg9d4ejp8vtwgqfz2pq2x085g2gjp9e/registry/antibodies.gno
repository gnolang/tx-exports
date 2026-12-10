package registry

import (
	"chain/runtime"
	"strconv"
	"time"
)

// Publish records an antibody against a caller seen attacking an enrolled
// victim, and returns its ID (FR-R-10, FR-R-11). Reporter only; the failed
// transaction hash is required as evidence. Publishing the same fingerprint
// (caller, caller realm, victim, rule) again while it is active returns the
// existing ID, so a retrying watcher creates no duplicates (FR-W-24).
// Antibodies against lab realms are sandboxed and always expire (FR-R-18).
func Publish(cur realm, callerAddr address, callerPath, sourceHash, victim, ruleID string, severity int, txHash string) string {
	v := mustRealm(victim)
	rep := mustReporterFor(cur.Previous().Address(), v)
	if !callerAddr.IsValid() {
		panic("registry: invalid caller address")
	}
	if txHash == "" {
		panic("registry: evidence required: failed tx hash")
	}
	if severity < 1 || severity > 3 {
		panic("registry: severity must be 1..3")
	}
	if ruleID == "" || len(ruleID) > 64 || len(callerPath) > 256 || len(sourceHash) > 128 || len(txHash) > 128 {
		panic("registry: field too long or empty rule id")
	}
	h := runtime.ChainHeight()
	for _, id := range idsFor(byAddr, callerAddr.String()) {
		a := getAntibody(id)
		if a.CallerPath == callerPath && a.Victim == victim && a.RuleID == ruleID && a.live(h) {
			return a.ID
		}
	}

	id := strconv.Itoa(nextAntibody)
	nextAntibody++
	a := &Antibody{
		ID: id, CallerAddr: callerAddr, CallerPath: callerPath, SourceHash: sourceHash,
		Victim: victim, RuleID: ruleID, Severity: severity, Status: StatusActive,
		Reporter: rep.Addr, TxHash: txHash, CreatedAt: h,
	}
	if v.Lab {
		a.Sandbox = true
		a.ExpiresAt = h + labMaxExpiry
	}
	store(a)
	rep.Published++
	return id
}

func store(a *Antibody) {
	antibodies.Set(pad(a.ID), a)
	index(byAddr, a.CallerAddr.String(), a.ID)
	if a.CallerPath != "" {
		index(byPath, a.CallerPath, a.ID)
	}
	if a.SourceHash != "" {
		index(byHash, a.SourceHash, a.ID)
	}
}

// PublishVariant links a newly deployed realm whose normalized source hash
// equals a live antibody's to that antibody, so the copy is blocked before
// it attacks (FR-R-16, TH-04, T-22). Reporter only (trusted by the parent's
// victim). The variant inherits victim, rule, severity, sandbox expiry and
// evidence from its parent; callerAddr is the new package's deployer.
// Idempotent per (parent, callerPath).
func PublishVariant(cur realm, parentID string, callerAddr address, callerPath, sourceHash string) string {
	p := getAntibody(parentID)
	if p == nil {
		panic("registry: unknown antibody " + parentID)
	}
	rep := mustReporterFor(cur.Previous().Address(), mustRealm(p.Victim))
	h := runtime.ChainHeight()
	if !p.live(h) {
		panic("registry: parent antibody is not active")
	}
	if p.SourceHash == "" || sourceHash != p.SourceHash {
		panic("registry: source hash does not match the parent antibody")
	}
	if callerPath == "" || len(callerPath) > 256 || !callerAddr.IsValid() {
		panic("registry: variant needs a realm path and a valid deployer address")
	}
	for _, id := range idsFor(byPath, callerPath) {
		if a := getAntibody(id); a.live(h) && (a.ID == p.ID || a.ParentID == p.ID) {
			return a.ID
		}
	}
	id := strconv.Itoa(nextAntibody)
	nextAntibody++
	store(&Antibody{
		ID: id, CallerAddr: callerAddr, CallerPath: callerPath, SourceHash: sourceHash,
		Victim: p.Victim, RuleID: p.RuleID, Severity: p.Severity, Status: StatusActive,
		Sandbox: p.Sandbox, ExpiresAt: p.ExpiresAt, Reporter: rep.Addr,
		TxHash: p.TxHash, CreatedAt: h, ParentID: p.ID,
	})
	rep.Published++
	return id
}

// FindBySourceHash returns the oldest live antibody carrying this source
// hash, or "" (FR-R-16 matching, FR-M-17 autopsy reuse).
func FindBySourceHash(sourceHash string) string {
	h := runtime.ChainHeight()
	for _, id := range idsFor(byHash, sourceHash) {
		if a := getAntibody(id); a.live(h) {
			return a.ID
		}
	}
	return ""
}

// Retire stops an antibody from blocking (FR-R-15), recording why. The
// victim realm's owner or the admin only.
func Retire(cur realm, antibodyID, reason string) {
	a := getAntibody(antibodyID)
	if a == nil {
		panic("registry: unknown antibody " + antibodyID)
	}
	c := cur.Previous().Address()
	if c != admin && c != mustRealm(a.Victim).Owner {
		panic("registry: unauthorized: victim owner or admin only")
	}
	if a.Status == StatusRetired {
		return
	}
	if reason == "" || len(reason) > 256 {
		panic("registry: reason must be 1..256 characters")
	}
	a.Status = StatusRetired
	a.RetireReason = reason
	if v := reporters.Get(a.Reporter.String()); v != nil {
		v.(*Reporter).Retired++
	}
}

// IsBlocked reports whether addr, or the code realm at realmPath, matches an
// active, unexpired antibody of at least minSeverity, and returns its ID
// (FR-R-12, FR-R-13). It matches antibody.BlockCheck. Lookups are indexed by
// address and by path, so the cost does not grow with the registry
// (FR-G-34).
func IsBlocked(addr address, realmPath string, minSeverity int) (bool, string) {
	h := runtime.ChainHeight()
	for _, id := range idsFor(byAddr, addr.String()) {
		if a := getAntibody(id); a.live(h) && a.Severity >= minSeverity {
			return true, a.ID
		}
	}
	if realmPath != "" {
		for _, id := range idsFor(byPath, realmPath) {
			if a := getAntibody(id); a.live(h) && a.Severity >= minSeverity {
				return true, a.ID
			}
		}
	}
	return false, ""
}

func (a *Antibody) live(h int64) bool {
	return a.Status == StatusActive && (a.ExpiresAt == 0 || h < a.ExpiresAt)
}

// displayStatus is active, retired, or expired (computed).
func (a *Antibody) displayStatus(h int64) string {
	if a.Status == StatusActive && a.ExpiresAt != 0 && h >= a.ExpiresAt {
		return StatusExpired
	}
	return a.Status
}

func getAntibody(id string) *Antibody {
	v := antibodies.Get(pad(id))
	if v == nil {
		return nil
	}
	return v.(*Antibody)
}

func idsFor(tree interface{ Get(string) any }, key string) []string {
	v := tree.Get(key)
	if v == nil {
		return nil
	}
	return v.([]string)
}

func index(tree interface {
	Get(string) any
	Set(string, any) bool
}, key, id string) {
	tree.Set(key, append(idsFor(tree, key), id))
}

// ---- trips and autopsies ----------------------------------------------------

// LogTrip appends a trip for an enrolled victim and marks it paused
// (FR-R-20). Reporter only. Logging the same tx hash again returns the
// existing trip ID (FR-W-24).
func LogTrip(cur realm, victim, ruleID, txHash string, height int64) string {
	v := mustRealm(victim)
	rep := mustReporterFor(cur.Previous().Address(), v)
	if txHash == "" || ruleID == "" || len(ruleID) > 64 || len(txHash) > 128 {
		panic("registry: tx hash and rule id required")
	}
	if prior := tripByTx.Get(txHash); prior != nil {
		return prior.(string)
	}
	id := strconv.Itoa(nextTrip)
	trips.Set(padID(nextTrip), &Trip{
		ID: id, Victim: victim, RuleID: ruleID, TxHash: txHash, Height: height,
		Reporter: rep.Addr, LoggedAt: time.Now(),
	})
	nextTrip++
	tripByTx.Set(txHash, id)
	v.Status = StatusPaused
	v.LastTripID = id
	return id
}

// AttachAutopsy stores the Medic's report for an antibody and returns the
// autopsy ID (FR-R-21). Reporter only; at most MaxAutopsySize bytes; one per
// antibody, immutable afterwards (FR-R-23).
func AttachAutopsy(cur realm, antibodyID, markdown, model, promptVersion string) string {
	a := getAntibody(antibodyID)
	if a == nil {
		panic("registry: unknown antibody " + antibodyID)
	}
	mustReporterFor(cur.Previous().Address(), mustRealm(a.Victim))
	if a.AutopsyID != "" {
		panic("registry: autopsy already attached; use AddAddendum")
	}
	if markdown == "" || len(markdown) > MaxAutopsySize {
		panic("registry: autopsy must be 1.." + strconv.Itoa(MaxAutopsySize) + " bytes")
	}
	if len(model) > 64 || len(promptVersion) > 32 {
		panic("registry: model or prompt version too long")
	}
	id := strconv.Itoa(nextAutopsy)
	autopsies.Set(padID(nextAutopsy), &Autopsy{
		ID: id, AntibodyID: a.ID, Markdown: markdown, Model: model,
		PromptVersion: promptVersion, CreatedAt: runtime.ChainHeight(),
	})
	nextAutopsy++
	a.AutopsyID = id
	return id
}

// AddAddendum appends a dated correction to an autopsy (FR-R-23). Reporter
// only. The original text never changes.
func AddAddendum(cur realm, autopsyID, markdown string) {
	au := getAutopsy(autopsyID)
	if au == nil {
		panic("registry: unknown autopsy " + autopsyID)
	}
	mustReporterFor(cur.Previous().Address(), mustRealm(getAntibody(au.AntibodyID).Victim))
	if markdown == "" || len(markdown) > 2048 || len(au.Addenda) >= 10 {
		panic("registry: addendum must be 1..2048 bytes, at most 10 per autopsy")
	}
	au.Addenda = append(au.Addenda, Addendum{Height: runtime.ChainHeight(), Markdown: markdown})
}

func getAutopsy(id string) *Autopsy {
	v := autopsies.Get(pad(id))
	if v == nil {
		return nil
	}
	return v.(*Autopsy)
}
