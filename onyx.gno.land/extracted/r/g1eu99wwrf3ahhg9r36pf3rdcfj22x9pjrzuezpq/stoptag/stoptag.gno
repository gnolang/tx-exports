// Package stoptag is a shared-equipment checkout desk on Gno.land.
//
// A borrower who returns an asset with a fault puts it on hold. A maintainer
// records the repair, and a different, authorized inspector clears that exact
// repair revision. Until then the realm refuses to issue the asset, whichever
// client sends the transaction. Render serves one walletless status page per
// asset, the target of its QR label, plus an index.
//
// State machine (statemachine.gno):
//
//	AVAILABLE -> CHECKED_OUT -> AVAILABLE                        normal return
//	CHECKED_OUT -> HELD -> REPAIR_RECORDED -> AVAILABLE          fault path
//	AVAILABLE -> HELD, REPAIR_RECORDED -> HELD                   desk hold
//
// Roles (roles.gno): one admin, fixed in source; desk, maintainer and
// inspector are granted by the admin. One address may hold several roles, but
// the signer who recorded a repair can never clear it.
//
// Build stage: framework. Implemented: types and limits, the transition
// table, caller identity and role checks (including GrantRole and RevokeRole),
// label validation, read-only getters and Render. Declared but not
// implemented: the seven lifecycle entry points below. Each one runs its caller
// and role checks and then rejects the call with ErrNotImplemented (fail
// closed). docs/HANDOFF.md lists the remaining work in order.
//
// Check order. When implemented, every lifecycle entry point checks in this
// order and writes nothing until every check has passed, so a rejected call
// leaves state untouched:
//
//  1. Caller: callerOf(cur) accepts only a direct user call.
//  2. Role: requireRole for role-gated actions (wired in the framework).
//  3. Input: label syntax (validLabel), code vocabulary, borrower address.
//  4. Asset: the label is registered (Register: not registered, below MaxAssets).
//  5. Borrower: Return and ReportFault only, caller == asset.Borrower.
//  6. Revision: rev == asset.Rev. For ClearRepair, repairRev == asset.Rev:
//     while REPAIR_RECORDED the asset revision is the repair revision.
//  7. Transition: nextStatus(asset.Status, action) must allow it.
//  8. Action rule: ClearRepair needs caller != asset.Repair.Maintainer.
//
// Effects of an accepted call: set the new status, Rev = Rev + 1, UpdatedAt
// and UpdatedHeight from the current block, append one Transition to History
// (drop the oldest beyond MaxHistory), emit one EventTransition event, and
// return the new revision.
package stoptag

import "strings"

// pkgPath is this realm's package path. It must equal the module in
// gnomod.toml (TestPkgPathMatchesModule checks it); Render builds links from it.
const pkgPath = "gno.land/r/g1eu99wwrf3ahhg9r36pf3rdcfj22x9pjrzuezpq/stoptag"

// Event schema. Each accepted transition emits exactly one event, so a
// transaction receipt identifies the asset, its new revision and the
// transition without reading state:
//
//	chain.Emit(EventTransition,
//		AttrAsset, label, AttrRev, <new revision>, AttrAction, action.String(),
//		AttrFrom, from.String(), AttrTo, to.String(), AttrBy, signer.String(),
//		AttrCode, <fault or repair code, or "none">)
const (
	EventTransition = "StopTagTransition"
	AttrAsset       = "asset"
	AttrRev         = "rev"
	AttrAction      = "action"
	AttrFrom        = "from"
	AttrTo          = "to"
	AttrBy          = "by"
	AttrCode        = "code"
)

// assets holds every registered asset in registration order, at most
// MaxAssets entries. The list is small, so lookups scan it.
var assets []*Asset

// validLabel reports whether s can label an asset: MinLabelLen to MaxLabelLen
// characters from A-Z, 0-9 and '-', starting and ending with a letter or digit.
// Labels appear in URLs and QR codes, so nothing else is accepted.
func validLabel(s string) bool {
	if len(s) < MinLabelLen || len(s) > MaxLabelLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		case c == '-' && i > 0 && i < len(s)-1:
		default:
			return false
		}
	}
	return true
}

// findAsset returns the registered asset with this label, or nil.
func findAsset(label string) *Asset {
	for _, a := range assets {
		if a.Label == label {
			return a
		}
	}
	return nil
}

// mustAsset returns the registered asset with this label or panics with
// ErrUnknownAsset.
func mustAsset(label string) *Asset {
	a := findAsset(label)
	if a == nil {
		panic(ErrUnknownAsset)
	}
	return a
}

// StatusOf returns the status of a registered asset, e.g. "HELD".
// Read-only: query it with vm/qeval, no transaction needed.
func StatusOf(label string) string {
	return mustAsset(label).Status.String()
}

// RevisionOf returns the current revision of a registered asset: the value a
// signer passes as rev to the next write on it. Read-only (vm/qeval).
func RevisionOf(label string) uint64 {
	return mustAsset(label).Rev
}

// Labels returns the registered asset labels, comma-separated, in
// registration order. Read-only (vm/qeval).
func Labels() string {
	out := make([]string, 0, len(assets))
	for _, a := range assets {
		out = append(out, a.Label)
	}
	return strings.Join(out, ",")
}

// Register adds a new asset under a public desk label, in AVAILABLE at
// revision 1. Only the admin may call it (Day 3).
//
// Must, in order: reject a label that fails validLabel (ErrInvalidLabel);
// reject a label already registered (ErrDuplicateAsset); reject a new asset
// once MaxAssets exist (ErrAssetLimit). Then store
// Asset{Label, Status: AVAILABLE, Rev: 1}, record the ActionRegister
// transition (NONE -> AVAILABLE) with the admin as actor, emit EventTransition
// and return 1. Store nothing else about the item: no serials, names or notes.
func Register(cur realm, label string) uint64 {
	caller := callerOf(cur)
	requireRole(caller, RoleAdmin)
	panic(ErrNotImplemented)
}

// Issue checks an AVAILABLE asset out to borrower. Only a desk signer may call
// it (Day 3).
//
// Must, in order: reject an invalid label or borrower address
// (ErrInvalidLabel, ErrInvalidAddress; store the borrower as returned by
// canonicalAddress so Return can match the signer); reject an unknown label
// (ErrUnknownAsset); reject rev != asset.Rev (ErrStaleRevision), which also
// refuses a replayed or out-of-date issue; reject any status but AVAILABLE
// (ErrInvalidTransition), which refuses a double issue and checkout in both
// hold states. Then set CHECKED_OUT, record borrower, bump the revision,
// append the transition, emit EventTransition and return the new revision.
func Issue(cur realm, label string, rev uint64, borrower address) uint64 {
	caller := callerOf(cur)
	requireRole(caller, RoleDesk)
	panic(ErrNotImplemented)
}

// Return gives a CHECKED_OUT asset back with no fault. Only the recorded
// borrower may call it, whatever roles other signers hold (Day 3).
//
// Must, in order: reject an invalid or unknown label (ErrInvalidLabel,
// ErrUnknownAsset); reject a caller other than asset.Borrower
// (ErrNotBorrower); reject rev != asset.Rev (ErrStaleRevision); reject any
// status but CHECKED_OUT (ErrInvalidTransition). Then set AVAILABLE, clear
// Borrower, bump the revision, append the transition, emit EventTransition
// and return the new revision.
func Return(cur realm, label string, rev uint64) uint64 {
	callerOf(cur)
	panic(ErrNotImplemented)
}

// ReportFault returns a CHECKED_OUT asset with a fault, which puts it on hold.
// Only the recorded borrower may call it (Day 4).
//
// fault is one of "not-working", "damaged", "missing-part" or "other"
// (ParseFaultCode); no freeform text is accepted. Must, in order: reject an
// invalid label or fault code (ErrInvalidLabel, ErrInvalidFault); reject an
// unknown label (ErrUnknownAsset); reject a caller other than asset.Borrower
// (ErrNotBorrower); reject rev != asset.Rev (ErrStaleRevision); reject any
// status but CHECKED_OUT (ErrInvalidTransition). Then set HELD, store the
// fault code, clear Borrower, bump the revision, append the transition, emit
// EventTransition and return the new revision. From here Issue is refused
// until a repair is recorded and cleared by a different inspector.
func ReportFault(cur realm, label string, rev uint64, fault string) uint64 {
	callerOf(cur)
	panic(ErrNotImplemented)
}

// Hold puts an asset on hold for a fault found at the desk. Only a desk signer
// may call it (Day 4, second-fault case on Day 5).
//
// Allowed from AVAILABLE and from REPAIR_RECORDED. From REPAIR_RECORDED it is
// the "second fault": it must discard the pending repair (asset.Repair = nil),
// so a later ClearRepair naming that repair revision is refused as stale.
// Must, in order: reject an invalid label or fault code (ErrInvalidLabel,
// ErrInvalidFault); reject an unknown label (ErrUnknownAsset); reject
// rev != asset.Rev (ErrStaleRevision); reject CHECKED_OUT and HELD
// (ErrInvalidTransition). Then set HELD, store the fault code, bump the
// revision, append the transition, emit EventTransition and return the new
// revision.
func Hold(cur realm, label string, rev uint64, fault string) uint64 {
	caller := callerOf(cur)
	requireRole(caller, RoleDesk)
	panic(ErrNotImplemented)
}

// RecordRepair records the repair of a HELD asset and opens it for an
// independent clearance. Only a maintainer may call it (Day 4).
//
// repair is one of "fixed", "part-replaced" or "no-fault-found"
// (ParseRepairCode). Must, in order: reject an invalid label or repair code
// (ErrInvalidLabel, ErrInvalidRepair); reject an unknown label
// (ErrUnknownAsset); reject rev != asset.Rev (ErrStaleRevision); reject any
// status but HELD (ErrInvalidTransition). Then set REPAIR_RECORDED, bump the
// revision, store asset.Repair = RepairRevision{Rev: new revision, Code,
// Maintainer: caller, RecordedAt, RecordedHeight}, append the transition, emit
// EventTransition and return the repair revision. Checkout stays refused.
func RecordRepair(cur realm, label string, rev uint64, repair string) uint64 {
	caller := callerOf(cur)
	requireRole(caller, RoleMaintainer)
	panic(ErrNotImplemented)
}

// ClearRepair clears one exact recorded repair revision and makes the asset
// AVAILABLE again. Only an inspector who did not record that repair may call
// it (Day 5).
//
// Must, in order: reject an invalid or unknown label (ErrInvalidLabel,
// ErrUnknownAsset); reject repairRev != asset.Rev (ErrStaleRevision). While
// REPAIR_RECORDED the asset revision is the repair revision, and a new fault
// (Hold) bumps it, so this refuses a clearance aimed at an invalidated
// repair. Then reject any status but REPAIR_RECORDED (ErrInvalidTransition);
// reject caller == asset.Repair.Maintainer (ErrSameSigner), even when that
// signer also holds the inspector role. Then
// set AVAILABLE, stamp Inspector, ClearedAt and ClearedHeight on the repair,
// move it to asset.LastCleared, set asset.Repair = nil and Fault = FaultNone,
// bump the revision, append the transition, emit EventTransition and return
// the new revision.
func ClearRepair(cur realm, label string, repairRev uint64) uint64 {
	caller := callerOf(cur)
	requireRole(caller, RoleInspector)
	panic(ErrNotImplemented)
}
