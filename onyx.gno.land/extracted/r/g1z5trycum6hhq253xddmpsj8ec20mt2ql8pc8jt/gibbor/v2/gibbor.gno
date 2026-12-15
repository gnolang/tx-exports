// Package gibbor is an on-chain SOS and evidence network.
//
// One press of a panic button (a phone, a $4 ESP32 key-fob, or this page)
// raises an incident on Gno.land. The incident:
//
//   - alerts the owner's circle of guardians, who answer on chain;
//   - seals the owner's location as a salted SHA-256 commitment, so the
//     position is provable later but never public by default;
//   - anchors the SHA-256 of every audio/video/photo recorded during the
//     emergency, so anyone can later prove a file existed, unmodified, at
//     that block — without the file ever leaving the victim's phone.
//
// The same anchoring works without an emergency (Notarize) for journalists,
// human-rights defenders, or anyone who needs a tamper-evident timestamp.
package gibbor

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1z5trycum6hhq253xddmpsj8ec20mt2ql8pc8jt/evidence"
	"gno.land/p/nt/avl/v0"
)

var (
	users      = avl.NewTree() // address -> *User
	incidents  = avl.NewTree() // incidentKey(id) -> *Incident
	anchors    = avl.NewTree() // sha256 hex -> *Evidence
	protecting = avl.NewTree() // guardian address -> *addrList (owners they protect)

	lastIncidentID uint64
	openIncidents  int
	totalResponses int
)

// ---------------------------------------------------------------------------
// Profile & circle of trust
// ---------------------------------------------------------------------------

// SetAlias sets a public nickname (optional, max 32 characters).
func SetAlias(cur realm, alias string) {
	caller := cur.Previous().Address()
	alias = cleanText(alias, MaxAliasLen, "alias")
	u := getOrCreateUser(caller)
	u.Alias = alias
}

// AddGuardian adds a trusted contact who will be alerted by your SOS and
// may answer it on chain. label is a private-ish nickname ("Mom", "Roomie").
func AddGuardian(cur realm, guardian address, label string) {
	caller := cur.Previous().Address()
	if !guardian.IsValid() {
		panic("invalid guardian address")
	}
	if guardian == caller {
		panic("you cannot be your own guardian")
	}
	label = cleanText(label, MaxLabelLen, "label")
	u := getOrCreateUser(caller)
	if u.IsGuardian(guardian) {
		panic("already a guardian")
	}
	if len(u.Guardians) >= MaxGuardians {
		panic("guardian limit reached (" + strconv.Itoa(MaxGuardians) + ")")
	}
	pl := protectingList(guardian)
	if len(pl.list) >= MaxProtecting {
		panic("this guardian already protects too many people")
	}
	u.Guardians = append(u.Guardians, Guardian{Addr: guardian, Label: label, Since: time.Now()})
	pl.add(caller)
	chain.Emit("GuardianAdded", "owner", caller.String(), "guardian", guardian.String())
}

// RemoveGuardian removes a guardian from your circle.
func RemoveGuardian(cur realm, guardian address) {
	caller := cur.Previous().Address()
	u := mustGetUser(caller)
	i := u.guardianIndex(guardian)
	if i < 0 {
		panic("not a guardian")
	}
	u.Guardians = append(u.Guardians[:i], u.Guardians[i+1:]...)
	protectingList(guardian).remove(caller)
	chain.Emit("GuardianRemoved", "owner", caller.String(), "guardian", guardian.String())
}

// SetRelayer authorises one device key (e.g. the Gibbor phone app or the
// back-end that listens to an ESP32 panic button) to raise SOS, attach
// evidence, reveal location and close incidents on your behalf. A relayer
// can never change your guardians or your relayer.
func SetRelayer(cur realm, relayer address) {
	caller := cur.Previous().Address()
	if !relayer.IsValid() {
		panic("invalid relayer address")
	}
	if relayer == caller {
		panic("relayer must be a different key")
	}
	u := getOrCreateUser(caller)
	u.Relayer = relayer
	chain.Emit("RelayerSet", "owner", caller.String(), "relayer", relayer.String())
}

// ClearRelayer revokes the relayer, if any.
func ClearRelayer(cur realm) {
	caller := cur.Previous().Address()
	u := mustGetUser(caller)
	u.Relayer = ""
	chain.Emit("RelayerCleared", "owner", caller.String())
}

// ---------------------------------------------------------------------------
// SOS life-cycle
// ---------------------------------------------------------------------------

// TriggerSOS raises an incident and alerts your guardians. locationCommit is
// optional: the salted SHA-256 produced by evidence.CommitLocation (computed
// on your device, so the coordinates never touch the chain until you choose
// to reveal them). note is optional and PUBLIC. Returns the incident id.
func TriggerSOS(cur realm, locationCommit, note string) string {
	owner := cur.Previous().Address()
	return triggerSOS(owner, owner, locationCommit, note, "")
}

// TriggerSOSFor is TriggerSOS sent by the owner's authorised relayer.
func TriggerSOSFor(cur realm, owner address, locationCommit, note string) string {
	relayer := cur.Previous().Address()
	assertRelayer(owner, relayer)
	return triggerSOS(owner, relayer, locationCommit, note, "via relayer")
}

// triggerSOS opens an incident. via describes how it was raised when the
// actor is not the owner ("via relayer", "missed safe-walk check-in").
func triggerSOS(owner, actor address, locationCommit, note, via string) string {
	commit := normalizeCommit(locationCommit)
	note = cleanText(note, MaxNoteLen, "note")

	u := getOrCreateUser(owner)
	if u.Active >= MaxActivePerUser {
		panic("too many open incidents: mark one as safe first")
	}

	lastIncidentID++
	inc := &Incident{
		ID:             lastIncidentID,
		Owner:          owner,
		Status:         StatusActive,
		Note:           note,
		LocationCommit: commit,
		Created:        time.Now(),
		CreatedHeight:  currentHeight(),
	}
	text := "SOS raised"
	if commit != "" {
		text += " · location sealed"
	}
	if via != "" {
		text += " · " + via
	}
	inc.addEntry(actor, "sos", text)

	incidents.Set(incidentKey(inc.ID), inc)
	u.Incidents = append(u.Incidents, inc.ID)
	u.Active++
	openIncidents++

	id := inc.IDString()
	chain.Emit("SOS",
		"id", id,
		"owner", owner.String(),
		"guardians", strconv.Itoa(len(u.Guardians)),
		"location_sealed", strconv.FormatBool(commit != ""),
	)
	return id
}

// AttachEvidence anchors the SHA-256 of a file recorded during an incident.
// kind is one of audio, video, photo, document, other.
func AttachEvidence(cur realm, incidentID, kind, hash, label string) {
	actor := cur.Previous().Address()
	inc := mustGetIncident(incidentID)
	assertOwnerOrRelayer(inc.Owner, actor)
	if len(inc.Evidence) >= MaxEvidencePerIncident {
		panic("evidence limit reached for this incident")
	}
	ev := anchor(inc.Owner, actor, inc.ID, kind, hash, label)
	inc.Evidence = append(inc.Evidence, ev.Hash)
	inc.addEntry(actor, "evidence", ev.Kind+" sealed · "+evidence.ShortHash(ev.Hash))
	chain.Emit("EvidenceAnchored",
		"incident", inc.IDString(),
		"owner", inc.Owner.String(),
		"kind", ev.Kind,
		"hash", ev.Hash,
	)
}

// Notarize anchors the SHA-256 of any file, outside an emergency: a
// tamper-evident "this existed, unmodified, at this block" receipt.
func Notarize(cur realm, kind, hash, label string) {
	actor := cur.Previous().Address()
	ev := anchor(actor, actor, 0, kind, hash, label)
	u := getOrCreateUser(actor)
	u.Notarized++
	chain.Emit("Notarized", "owner", actor.String(), "kind", ev.Kind, "hash", ev.Hash)
}

func anchor(owner, submitter address, incident uint64, kind, hash, label string) *Evidence {
	if !evidence.IsValidKind(kind) {
		panic("kind must be one of: " + strings.Join(evidence.Kinds(), ", "))
	}
	h, ok := evidence.NormalizeHash(hash)
	if !ok {
		panic("hash must be a sha256 hex digest")
	}
	if anchors.Has(h) {
		// First anchoring wins: a later one could only weaken the proof.
		panic("this file is already anchored (see :verify/" + h + ")")
	}
	ev := &Evidence{
		Hash:      h,
		Kind:      kind,
		Label:     cleanText(label, MaxLabelLen, "label"),
		Incident:  incident,
		Owner:     owner,
		Submitter: submitter,
		Height:    currentHeight(),
		Time:      time.Now(),
	}
	anchors.Set(h, ev)
	return ev
}

// Acknowledge lets a guardian of the incident owner answer the SOS
// ("On my way", "Called 911"). The first answer turns the incident orange.
func Acknowledge(cur realm, incidentID, message string) {
	guardian := cur.Previous().Address()
	inc := mustGetIncident(incidentID)
	owner := mustGetUser(inc.Owner)
	if !owner.IsGuardian(guardian) {
		panic("only a guardian of this person can answer this SOS")
	}
	if !inc.Status.IsOpen() {
		panic("this incident is already closed")
	}
	message = cleanText(message, MaxNoteLen, "message")
	if message == "" {
		message = "I'm on it"
	}
	if !inc.hasResponder(guardian) {
		inc.Responders = append(inc.Responders, guardian)
	}
	inc.Status = StatusAcknowledged
	inc.addEntry(guardian, "ack", message)
	totalResponses++
	chain.Emit("GuardianResponded",
		"incident", inc.IDString(),
		"owner", inc.Owner.String(),
		"guardian", guardian.String(),
	)
}

// RevealLocation opens the location commitment of an incident. The realm
// recomputes sha256("gibbor-loc:v1|lat|lon|salt") on chain and only accepts
// the reveal if it matches what was sealed when the SOS was raised.
func RevealLocation(cur realm, incidentID, lat, lon, salt string) {
	actor := cur.Previous().Address()
	inc := mustGetIncident(incidentID)
	assertOwnerOrRelayer(inc.Owner, actor)
	if inc.LocationCommit == "" {
		panic("this incident has no sealed location")
	}
	if inc.LocationRevealed() {
		panic("location already revealed")
	}
	if !evidence.VerifyLocation(inc.LocationCommit, lat, lon, salt) {
		panic("lat/lon/salt do not match the sealed commitment")
	}
	inc.RevealedLat, inc.RevealedLon, inc.RevealedSalt = lat, lon, salt
	inc.addEntry(actor, "location", "location revealed and verified against the seal")
	chain.Emit("LocationRevealed", "incident", inc.IDString(), "owner", inc.Owner.String())
}

// MarkSafe closes an incident. Only the owner (or their relayer) can do it,
// so an attacker holding a guardian key cannot silence an SOS.
func MarkSafe(cur realm, incidentID, message string) {
	actor := cur.Previous().Address()
	inc := mustGetIncident(incidentID)
	assertOwnerOrRelayer(inc.Owner, actor)
	if !inc.Status.IsOpen() {
		panic("already marked safe")
	}
	message = cleanText(message, MaxNoteLen, "message")
	if message == "" {
		message = "I'm safe"
	}
	inc.Status = StatusSafe
	inc.Resolved = time.Now()
	inc.addEntry(actor, "safe", message)
	u := mustGetUser(inc.Owner)
	u.Active--
	openIncidents--
	chain.Emit("Safe", "incident", inc.IDString(), "owner", inc.Owner.String())
}

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

func getUser(a address) (*User, bool) {
	v := users.Get(a.String())
	if v == nil {
		return nil, false
	}
	return v.(*User), true
}

func mustGetUser(a address) *User {
	u, ok := getUser(a)
	if !ok {
		panic("unknown user: set up your profile or guardians first")
	}
	return u
}

func getOrCreateUser(a address) *User {
	if u, ok := getUser(a); ok {
		return u
	}
	u := &User{Addr: a}
	users.Set(a.String(), u)
	return u
}

func getIncident(id uint64) (*Incident, bool) {
	v := incidents.Get(incidentKey(id))
	if v == nil {
		return nil, false
	}
	return v.(*Incident), true
}

func mustGetIncident(idStr string) *Incident {
	id, ok := parseIncidentID(idStr)
	if !ok {
		panic("invalid incident id")
	}
	inc, found := getIncident(id)
	if !found {
		panic("incident not found")
	}
	return inc
}

func protectingList(g address) *addrList {
	v := protecting.Get(g.String())
	if v != nil {
		return v.(*addrList)
	}
	l := &addrList{}
	protecting.Set(g.String(), l)
	return l
}

// normalizeCommit validates an optional location commitment.
func normalizeCommit(locationCommit string) string {
	if strings.TrimSpace(locationCommit) == "" {
		return ""
	}
	c, ok := evidence.NormalizeHash(locationCommit)
	if !ok {
		panic("locationCommit must be a sha256 hex digest (or empty)")
	}
	return c
}

func assertRelayer(owner, relayer address) {
	u, ok := getUser(owner)
	if !ok || u.Relayer == "" || u.Relayer != relayer {
		panic("caller is not the authorised relayer of this user")
	}
}

func assertOwnerOrRelayer(owner, actor address) {
	if actor == owner {
		return
	}
	assertRelayer(owner, actor)
}

// cleanText trims, rejects control characters and enforces a rune limit.
// Output is still sanitised at Render time; this keeps storage tidy.
func cleanText(s string, max int, field string) string {
	s = strings.TrimSpace(s)
	if evidence.RuneLen(s) > max {
		panic(field + " is too long (max " + strconv.Itoa(max) + " characters)")
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			panic(field + " contains control characters")
		}
	}
	return s
}

func currentHeight() int64 {
	return runtime.ChainHeight()
}
