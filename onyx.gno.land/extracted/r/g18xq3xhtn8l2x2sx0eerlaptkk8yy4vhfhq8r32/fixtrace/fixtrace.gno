// Package fixtrace is the FIXTRACE equipment-passport realm.
//
// An asset passport is an append-only event log for one vehicle or
// generator. Owners register assets, grant technicians write access,
// review technician records, correct mistakes with new events and transfer
// ownership. Nothing is ever edited or deleted: reviews, corrections and
// transfers are new events that reference earlier ones.
//
// Privacy: only bounded descriptive fields are stored. Never put names,
// phone numbers, addresses, plates, full VINs, invoices or raw logs here; a
// VIN or serial can be proven later with the salted identifier commitment.
//
// A record proves which wallet wrote what and when. It does not prove legal
// title, roadworthiness, true mileage or that physical work took place.
package fixtrace

import (
	"chain"
	"chain/runtime"
	"strings"
	"time"

	"gno.land/p/g18xq3xhtn8l2x2sx0eerlaptkk8yy4vhfhq8r32/fxproof"
	"gno.land/p/nt/avl/v0"
)

// Limits mirror packages/shared/src/constants.ts.
const (
	maxMakeModel          = 40
	maxSummary            = 280
	maxReason             = 200
	maxCodes              = 20
	minYear               = 1950
	maxMeter              = int64(1000000000)
	maxEventsPerAsset     = 2000
	maxActiveTechnicians  = 20
	maxGrantRecords       = 200
	maxPageSize           = 50
	futureToleranceSec    = int64(3600)
	maxFutureSec          = int64(366 * 24 * 3600)
	renderRecentEvents    = 20
	renderRecentAssets    = 20
	revokeReasonTransfer  = "ownership_transferred"
	ownerRole             = "owner"
	technicianRole        = "technician"
	recipientRole         = "recipient"
	flagMeterDecrease     = "METER_DECREASE"
	flagFutureDate        = "FUTURE_DATE"
	flagDuplicateEvidence = "DUPLICATE_EVIDENCE"
	flagBeforeModelYear   = "BEFORE_MODEL_YEAR"
)

type ownerEntry struct {
	Owner  address
	Since  int64
	Height int64
}

type pendingTransfer struct {
	Recipient  address
	ProposedBy address
	ProposedAt int64
}

// Grant is one technician authorisation. Grants are never deleted; a
// revoked grant keeps its history.
type Grant struct {
	Technician   address
	GrantedBy    address
	GrantedAt    int64
	RevokedAt    int64
	RevokedBy    address
	RevokeReason string
	Active       bool
}

// Event is one immutable entry in an asset's history. LatestReview and
// SupersededBy are back-references set when a later event points at it.
type Event struct {
	AssetID        string
	ID             string
	Seq            int
	Type           string
	Author         address
	AuthorRole     string
	RecordedAt     int64
	RecordedHeight int64
	OccurredAt     int64
	Meter          int64
	Summary        string
	EvidenceHash   string
	Source         string
	ServiceType    string
	Codes          []string
	Decision       string
	Reason         string
	RefEventID     string
	CorrectionType string
	Subject        address
	Flags          []string

	LatestReview *Event
	SupersededBy string
}

// Asset is one equipment passport.
type Asset struct {
	ID            string
	Owner         address
	Category      string
	Make          string
	Model         string
	Year          int
	MeterUnit     string
	InitialMeter  int64
	Commitment    string
	CreatedAt     int64
	CreatedHeight int64
	Owners        []ownerEntry
	Grants        []*Grant
	Pending       *pendingTransfer

	events        *avl.Tree // PadInt(seq) -> *Event
	evidence      *avl.Tree // evidenceHash -> first event id
	meterBaseline int64     // highest meter since registration / last replacement
}

var (
	assets       = avl.NewTree() // assetID -> *Asset
	assetOrder   = avl.NewTree() // PadInt(n) -> assetID (registration order)
	eventIndex   = avl.NewTree() // eventID -> *Event
	byOwner      = avl.NewTree() // owner -> *avl.Tree(assetID -> true)
	byTechnician = avl.NewTree() // technician -> *avl.Tree(assetID -> true)
	byRecipient  = avl.NewTree() // recipient -> *avl.Tree(assetID -> true)
	totalEvents  = 0
)

var serviceTypes = []string{
	"scheduled_maintenance", "oil_change", "inspection", "repair", "brakes", "tyres",
	"battery", "filters", "cooling", "electrical", "load_test", "other",
}

// ---------------------------------------------------------------- helpers

// callerOf returns the signing account. Calls relayed through another realm
// are rejected so a third-party contract cannot act for a user.
func callerOf(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUser() {
		panic("fixtrace: call must come directly from a user account")
	}
	return prev.Address()
}

func fail(msg string) {
	panic("fixtrace: " + msg)
}

func now() int64 { return time.Now().Unix() }

func inList(v string, list []string) bool {
	for _, s := range list {
		if s == v {
			return true
		}
	}
	return false
}

func mustAsset(id string) *Asset {
	v := assets.Get(id)
	if v == nil {
		fail("asset not found")
	}
	return v.(*Asset)
}

func mustText(s string, max int, required bool, field string) string {
	out, err := fxproof.CleanText(s, max, required)
	if err != "" {
		fail(field + ": " + err)
	}
	return out
}

func mustDigest(s string, field string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	if !fxproof.IsDigest(s) {
		fail(field + " must be a 64-character lowercase SHA-256 hex digest")
	}
	return s
}

func mustAddress(s string, field string) address {
	a := address(strings.TrimSpace(s))
	if !a.IsValid() {
		fail(field + " is not a valid address")
	}
	return a
}

func mustMeter(m int64) {
	if m < 0 || m > maxMeter {
		fail("meter out of range")
	}
}

func mustNewEventID(id string) {
	if !fxproof.IsEventID(id) {
		fail("event id must be EV- followed by 12 Crockford base32 characters")
	}
	if eventIndex.Has(id) {
		fail("event id already used")
	}
}

func activeGrant(a *Asset, tech address) *Grant {
	for _, g := range a.Grants {
		if g.Active && g.Technician == tech {
			return g
		}
	}
	return nil
}

func activeGrantCount(a *Asset) int {
	n := 0
	for _, g := range a.Grants {
		if g.Active {
			n++
		}
	}
	return n
}

// roleOf returns "owner", "technician" or fails if caller may not write.
func roleOf(a *Asset, caller address) string {
	if caller == a.Owner {
		return ownerRole
	}
	if activeGrant(a, caller) != nil {
		return technicianRole
	}
	fail("caller is not the owner or an authorised technician")
	return ""
}

func indexAdd(idx *avl.Tree, key address, assetID string) {
	k := key.String()
	var sub *avl.Tree
	if v := idx.Get(k); v != nil {
		sub = v.(*avl.Tree)
	} else {
		sub = avl.NewTree()
		idx.Set(k, sub)
	}
	sub.Set(assetID, true)
}

func indexRemove(idx *avl.Tree, key address, assetID string) {
	k := key.String()
	v := idx.Get(k)
	if v == nil {
		return
	}
	sub := v.(*avl.Tree)
	sub.Remove(assetID)
	if sub.Size() == 0 {
		idx.Remove(k)
	}
}

func systemEventID(a *Asset, seq int) string {
	return "SY-" + a.ID[3:] + "-" + fxproof.PadInt(seq, 4)
}

// appendEvent assigns sequence, block time and height, stores the event and
// updates indexes. It enforces the per-asset event bound.
func appendEvent(a *Asset, e *Event) *Event {
	seq := a.events.Size()
	if seq >= maxEventsPerAsset {
		fail("asset event limit reached")
	}
	e.AssetID = a.ID
	e.Seq = seq
	e.RecordedAt = now()
	e.RecordedHeight = runtime.ChainHeight()
	if e.ID == "" {
		e.ID = systemEventID(a, seq)
	}
	if e.OccurredAt == 0 {
		e.OccurredAt = e.RecordedAt
	}
	if e.Codes == nil {
		e.Codes = []string{}
	}
	if e.Flags == nil {
		e.Flags = []string{}
	}
	a.events.Set(fxproof.PadInt(seq, 6), e)
	eventIndex.Set(e.ID, e)
	totalEvents++
	chain.Emit("FixtraceEvent", "assetId", a.ID, "eventId", e.ID, "type", e.Type)
	return e
}

// writeFlags computes review flags for a meter-bearing record and updates
// the meter baseline. Flags are hints for humans, never verdicts.
func writeFlags(a *Asset, e *Event, checkMeter, checkDuplicate bool) {
	flags := []string{}
	if checkMeter && e.Meter > 0 {
		if e.Meter < a.meterBaseline {
			flags = append(flags, flagMeterDecrease)
		} else {
			a.meterBaseline = e.Meter
		}
	}
	t := now()
	if e.OccurredAt > t+futureToleranceSec {
		flags = append(flags, flagFutureDate)
	}
	modelYearStart := time.Date(a.Year-1, time.January, 1, 0, 0, 0, 0, time.UTC).Unix()
	if e.OccurredAt < modelYearStart {
		flags = append(flags, flagBeforeModelYear)
	}
	if e.EvidenceHash != "" && checkDuplicate {
		if a.evidence.Has(e.EvidenceHash) {
			flags = append(flags, flagDuplicateEvidence)
		} else {
			a.evidence.Set(e.EvidenceHash, e.ID)
		}
	}
	e.Flags = flags
}

// recomputeBaseline rebuilds the meter baseline from records that are not
// superseded, back to the latest meter replacement (or registration).
func recomputeBaseline(a *Asset) {
	base := int64(-1)
	a.events.ReverseIterate("", "", func(_ string, v any) bool {
		e := v.(*Event)
		if e.SupersededBy != "" {
			return false
		}
		isReplacement := e.Type == "correction" && e.CorrectionType == "meter_replacement"
		if e.Type == "registered" || isReplacement {
			if e.Meter > base {
				base = e.Meter
			}
			return true
		}
		if (e.Type == "service" || e.Type == "diagnostic" || e.Type == "correction") && e.Meter > base {
			base = e.Meter
		}
		return false
	})
	if base < 0 {
		base = 0
	}
	a.meterBaseline = base
}

func mustOccurredAt(ts int64) {
	if ts <= 0 {
		fail("service date is required")
	}
	if ts > now()+maxFutureSec {
		fail("service date is too far in the future")
	}
}

// ---------------------------------------------------------------- writes

// RegisterAsset creates a passport owned by the caller. id is chosen by the
// client (FX- + 10 Crockford characters) so the app can confirm the write by
// reading it back. identifierCommitment is an optional salted SHA-256 of a
// VIN or serial; the identifier itself is never sent.
func RegisterAsset(cur realm, id, category, make_, model string, year int, meterUnit string, meter int64, identifierCommitment string) string {
	caller := callerOf(cur)
	if !fxproof.IsAssetID(id) {
		fail("asset id must be FX- followed by 10 Crockford base32 characters")
	}
	if assets.Has(id) {
		fail("asset id already registered")
	}
	if category != "vehicle" && category != "generator" {
		fail("category must be vehicle or generator")
	}
	if meterUnit != "km" && meterUnit != "hours" {
		fail("meter unit must be km or hours")
	}
	make_ = mustText(make_, maxMakeModel, true, "make")
	model = mustText(model, maxMakeModel, true, "model")
	maxYear := time.Now().UTC().Year() + 1
	if year < minYear || year > maxYear {
		fail("year out of range")
	}
	mustMeter(meter)
	commitment := mustDigest(identifierCommitment, "identifier commitment")

	t := now()
	h := runtime.ChainHeight()
	a := &Asset{
		ID:            id,
		Owner:         caller,
		Category:      category,
		Make:          make_,
		Model:         model,
		Year:          year,
		MeterUnit:     meterUnit,
		InitialMeter:  meter,
		Commitment:    commitment,
		CreatedAt:     t,
		CreatedHeight: h,
		Owners:        []ownerEntry{{Owner: caller, Since: t, Height: h}},
		Grants:        []*Grant{},
		events:        avl.NewTree(),
		evidence:      avl.NewTree(),
		meterBaseline: meter,
	}
	assets.Set(id, a)
	assetOrder.Set(fxproof.PadInt(assetOrder.Size(), 9), id)
	indexAdd(byOwner, caller, id)
	appendEvent(a, &Event{
		Type:       "registered",
		Author:     caller,
		AuthorRole: ownerRole,
		Meter:      meter,
		Source:     "system",
	})
	return id
}

// GrantTechnician lets technician submit service and diagnostic records
// for this asset. Only the owner may grant.
func GrantTechnician(cur realm, assetID, technician string) {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	if caller != a.Owner {
		fail("only the owner can grant technicians")
	}
	tech := mustAddress(technician, "technician")
	if tech == a.Owner {
		fail("the owner already has write access")
	}
	if activeGrant(a, tech) != nil {
		fail("technician already authorised")
	}
	if activeGrantCount(a) >= maxActiveTechnicians {
		fail("too many active technicians")
	}
	if len(a.Grants) >= maxGrantRecords {
		fail("grant history limit reached")
	}
	a.Grants = append(a.Grants, &Grant{Technician: tech, GrantedBy: caller, GrantedAt: now(), Active: true})
	indexAdd(byTechnician, tech, a.ID)
	appendEvent(a, &Event{Type: "technician_granted", Author: caller, AuthorRole: ownerRole, Subject: tech, Source: "system"})
}

// RevokeTechnician ends a technician's write access. The grant record and
// everything the technician already wrote remain in the history.
func RevokeTechnician(cur realm, assetID, technician, reason string) {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	if caller != a.Owner {
		fail("only the owner can revoke technicians")
	}
	tech := mustAddress(technician, "technician")
	g := activeGrant(a, tech)
	if g == nil {
		fail("technician is not authorised")
	}
	reason = mustText(reason, maxReason, false, "reason")
	g.Active = false
	g.RevokedAt = now()
	g.RevokedBy = caller
	g.RevokeReason = reason
	indexRemove(byTechnician, tech, a.ID)
	appendEvent(a, &Event{Type: "technician_revoked", Author: caller, AuthorRole: ownerRole, Subject: tech, Reason: reason, Source: "system"})
}

// SubmitService records maintenance claimed by the owner or an authorised
// technician. Technician records stay "awaiting owner review" until the
// owner confirms or disputes them.
func SubmitService(cur realm, assetID, eventID, serviceType string, meter int64, occurredAt int64, summary, evidenceHash string) string {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	role := roleOf(a, caller)
	mustNewEventID(eventID)
	if !inList(serviceType, serviceTypes) {
		fail("unknown service type")
	}
	mustMeter(meter)
	mustOccurredAt(occurredAt)
	summary = mustText(summary, maxSummary, true, "summary")
	digest := mustDigest(evidenceHash, "evidence hash")

	e := &Event{
		ID:           eventID,
		Type:         "service",
		Author:       caller,
		AuthorRole:   role,
		OccurredAt:   occurredAt,
		Meter:        meter,
		Summary:      summary,
		EvidenceHash: digest,
		Source:       "manual",
		ServiceType:  serviceType,
	}
	writeFlags(a, e, true, true)
	appendEvent(a, e)
	return eventID
}

// SubmitDiagnostic records stored diagnostic trouble codes. codes is a
// comma-separated list of OBD-II (P0420) or J1939 (SPN110-FMI0) codes; an
// empty list records a scan that found none. Imported or simulated reports
// must carry the evidence hash of the report file.
func SubmitDiagnostic(cur realm, assetID, eventID string, meter int64, codes, evidenceHash, sourceType string) string {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	role := roleOf(a, caller)
	mustNewEventID(eventID)
	mustMeter(meter)
	list, err := fxproof.ParseCodes(codes, maxCodes)
	if err != "" {
		fail(err)
	}
	if sourceType != "manual" && sourceType != "import" && sourceType != "simulated" {
		fail("source type must be manual, import or simulated")
	}
	digest := mustDigest(evidenceHash, "evidence hash")
	if sourceType != "manual" && digest == "" {
		fail("imported and simulated reports need an evidence hash")
	}
	e := &Event{
		ID:           eventID,
		Type:         "diagnostic",
		Author:       caller,
		AuthorRole:   role,
		OccurredAt:   now(),
		Meter:        meter,
		EvidenceHash: digest,
		Source:       sourceType,
		Codes:        list,
	}
	writeFlags(a, e, true, true)
	appendEvent(a, e)
	return eventID
}

// ReviewService appends the owner's decision on a technician record. Reviews
// are append-only: a later review replaces the effective decision but the
// earlier one stays in history.
func ReviewService(cur realm, assetID, eventID, decision, reason string) string {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	if caller != a.Owner {
		fail("only the owner can review records")
	}
	v := eventIndex.Get(eventID)
	if v == nil {
		fail("event not found")
	}
	target := v.(*Event)
	if target.AssetID != a.ID {
		fail("event belongs to another asset")
	}
	if target.Type != "service" && target.Type != "diagnostic" && target.Type != "correction" {
		fail("only service, diagnostic and correction records can be reviewed")
	}
	if target.AuthorRole != technicianRole {
		fail("owner-authored records do not need review")
	}
	if decision != "confirmed" && decision != "disputed" {
		fail("decision must be confirmed or disputed")
	}
	reason = mustText(reason, maxReason, decision == "disputed", "reason")
	r := appendEvent(a, &Event{
		Type:       "review",
		Author:     caller,
		AuthorRole: ownerRole,
		Decision:   decision,
		Reason:     reason,
		RefEventID: target.ID,
		Source:     "manual",
	})
	target.LatestReview = r
	return r.ID
}

// SubmitCorrection appends a correction. "meter_replacement" documents a
// replaced or reset meter and starts a new comparison baseline (owner only).
// "supersede" replaces an earlier service/diagnostic/correction record; the
// original stays visible and is marked superseded. The owner may supersede
// any record, a technician only their own.
func SubmitCorrection(cur realm, assetID, eventID, correctionType, targetEventID string, meter int64, summary, evidenceHash string) string {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	role := roleOf(a, caller)
	mustNewEventID(eventID)
	mustMeter(meter)
	summary = mustText(summary, maxSummary, true, "summary")
	digest := mustDigest(evidenceHash, "evidence hash")

	e := &Event{
		ID:             eventID,
		Type:           "correction",
		Author:         caller,
		AuthorRole:     role,
		Meter:          meter,
		Summary:        summary,
		EvidenceHash:   digest,
		Source:         "manual",
		CorrectionType: correctionType,
	}
	switch correctionType {
	case "meter_replacement":
		if role != ownerRole {
			fail("only the owner can record a meter replacement")
		}
		e.OccurredAt = now()
		e.Flags = []string{}
		a.meterBaseline = meter
		if digest != "" && !a.evidence.Has(digest) {
			a.evidence.Set(digest, eventID)
		}
	case "supersede":
		v := eventIndex.Get(targetEventID)
		if v == nil {
			fail("target event not found")
		}
		target := v.(*Event)
		if target.AssetID != a.ID {
			fail("target event belongs to another asset")
		}
		if target.Type != "service" && target.Type != "diagnostic" && target.Type != "correction" {
			fail("only service, diagnostic and correction records can be superseded")
		}
		if target.Type == "correction" && target.CorrectionType == "meter_replacement" {
			fail("a meter replacement cannot be superseded; record a new one")
		}
		if target.SupersededBy != "" {
			fail("target event is already superseded")
		}
		if role == technicianRole && target.Author != caller {
			fail("technicians can only supersede their own records")
		}
		e.RefEventID = target.ID
		e.OccurredAt = target.OccurredAt
		writeFlags(a, e, false, false)
		target.SupersededBy = eventID
		recomputeBaseline(a)
		if e.Meter > a.meterBaseline {
			a.meterBaseline = e.Meter
		}
	default:
		fail("correction type must be meter_replacement or supersede")
	}
	appendEvent(a, e)
	return eventID
}

// ProposeTransfer offers the passport to recipient. Only one transfer can
// be pending; nothing changes until the recipient accepts.
func ProposeTransfer(cur realm, assetID, recipient string) {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	if caller != a.Owner {
		fail("only the owner can transfer")
	}
	to := mustAddress(recipient, "recipient")
	if to == a.Owner {
		fail("recipient is already the owner")
	}
	if a.Pending != nil {
		fail("a transfer is already pending; cancel it first")
	}
	a.Pending = &pendingTransfer{Recipient: to, ProposedBy: caller, ProposedAt: now()}
	indexAdd(byRecipient, to, a.ID)
	appendEvent(a, &Event{Type: "transfer_proposed", Author: caller, AuthorRole: ownerRole, Subject: to, Source: "system"})
}

// CancelTransfer withdraws (owner) or declines (recipient) a pending transfer.
func CancelTransfer(cur realm, assetID string) {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	if a.Pending == nil {
		fail("no pending transfer")
	}
	role := ""
	switch caller {
	case a.Owner:
		role = ownerRole
	case a.Pending.Recipient:
		role = recipientRole
	default:
		fail("only the owner or the recipient can cancel")
	}
	to := a.Pending.Recipient
	indexRemove(byRecipient, to, a.ID)
	a.Pending = nil
	appendEvent(a, &Event{Type: "transfer_cancelled", Author: caller, AuthorRole: role, Subject: to, Source: "system"})
}

// AcceptTransfer completes a transfer. The caller becomes owner and every
// technician grant is revoked, so the new owner starts with a clean
// permission set.
func AcceptTransfer(cur realm, assetID string) {
	caller := callerOf(cur)
	a := mustAsset(assetID)
	if a.Pending == nil || a.Pending.Recipient != caller {
		fail("no pending transfer to the caller")
	}
	prev := a.Owner
	t := now()
	for _, g := range a.Grants {
		if g.Active {
			g.Active = false
			g.RevokedAt = t
			g.RevokedBy = caller
			g.RevokeReason = revokeReasonTransfer
			indexRemove(byTechnician, g.Technician, a.ID)
		}
	}
	indexRemove(byRecipient, caller, a.ID)
	indexRemove(byOwner, prev, a.ID)
	indexAdd(byOwner, caller, a.ID)
	a.Owner = caller
	a.Pending = nil
	a.Owners = append(a.Owners, ownerEntry{Owner: caller, Since: t, Height: runtime.ChainHeight()})
	appendEvent(a, &Event{Type: "transfer_accepted", Author: caller, AuthorRole: ownerRole, Subject: prev, Source: "system"})
}
