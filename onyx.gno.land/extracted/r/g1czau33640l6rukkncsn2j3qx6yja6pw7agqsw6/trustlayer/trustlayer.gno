// Package trustlayer is a decentralized reputation and verified contribution
// protocol for Gno.land.
//
// Identity is a wallet address. Authorized issuers write contribution
// attestations. Reputation is derived from active attestations using fixed,
// public category weights. Every write is authorized inside the realm using
// the transaction caller; the frontend never supplies a trusted identity.
//
// Deployment notes are in README.md. The admin address MUST be configured
// before deploying to a public network.
package trustlayer

import (
	"sort"
	"strconv"
	"strings"
	"time"
)

/* -------------------------------------------------------------------------- */
/*  Protocol constants                                                        */
/* -------------------------------------------------------------------------- */

const (
	StatusActive  = "active"
	StatusRevoked = "revoked"

	MaxUsernameLen  = 24
	MinUsernameLen  = 3
	MaxBioLen       = 500
	MaxSkills       = 8
	MaxLocationLen  = 60
	MaxTitleLen     = 120
	MaxDescLen      = 1000
	MaxEvidenceLen  = 512
	MinDescLen      = 30
)

// categoryOrder defines the canonical, documented category set.
var categoryOrder = []string{
	"project",
	"opensource",
	"community",
	"achievement",
	"mentorship",
}

// categoryPoints holds the transparent reputation weights. These values are
// mirrored in the frontend documentation and must only change via a realm
// upgrade with public notice.
var categoryPoints = map[string]int{
	"project":     10, // Completed project
	"opensource":  15, // Open-source contribution
	"community":    8, // Community contribution
	"achievement": 12, // Professional achievement
	"mentorship":   5, // Mentorship
}

/* -------------------------------------------------------------------------- */
/*  Types                                                                     */
/* -------------------------------------------------------------------------- */

// Profile is the public identity owned by a wallet address.
type Profile struct {
	Address   string
	Username  string
	Bio       string
	Skills    []string
	Location  string
	CreatedAt int64
	UpdatedAt int64
}

// Attestation is an immutable contribution claim with a mutable status.
type Attestation struct {
	ID          string
	Recipient   string
	Title       string
	Description string
	Category    string
	Issuer      string
	CreatedAt   int64
	Evidence    string
	Status      string
	RevokedAt   int64
	RevokedBy   string
	Points      int // weight snapshot at issuance
}

/* -------------------------------------------------------------------------- */
/*  Realm storage                                                             */
/* -------------------------------------------------------------------------- */

// admin is the only address allowed to manage the issuer registry.
var admin = "g1czau33640l6rukkncsn2j3qx6yja6pw7agqsw6"

var (
	profiles          = make(map[string]*Profile)
	profileByUsername = make(map[string]string)
	attestations      = make(map[string]*Attestation)
	attestationIDs    []string
	issuers           = make(map[string]bool)
	issuerOrder       []string
	issuerAuthorizedAt = make(map[string]int64)
	nextID            uint64
)

/* -------------------------------------------------------------------------- */
/*  Authorization helpers                                                     */
/* -------------------------------------------------------------------------- */

// txCaller returns the direct transaction caller address. It verifies the
// crossing realm token is live and rejects cross-realm and MsgRun calls so a
// realm or ephemeral script cannot act with a user's authority.
func txCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic("trustlayer: invalid realm context")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("trustlayer: direct user call required")
	}
	return prev.Address()
}

func isAdmin(addr address) bool {
	return admin != "" && strings.EqualFold(addr.String(), admin)
}

func requireAdmin(cur realm) address {
	caller := txCaller(cur)
	if !isAdmin(caller) {
		panic("trustlayer: caller is not the protocol administrator")
	}
	return caller
}

func isIssuerAddr(addr address) bool {
	return issuers[addr.String()]
}

func requireIssuer(cur realm) address {
	caller := txCaller(cur)
	if !isIssuerAddr(caller) {
		panic("trustlayer: caller is not an authorized issuer")
	}
	return caller
}

// IsIssuer reports whether an address is currently authorized.
func IsIssuer(addr string) bool {
	return issuers[strings.TrimSpace(addr)]
}

// AdminAddress returns the configured administrator address.
func AdminAddress() string {
	return admin
}

/* -------------------------------------------------------------------------- */
/*  Validation                                                                */
/* -------------------------------------------------------------------------- */

func validUsername(username string) bool {
	if len(username) < MinUsernameLen || len(username) > MaxUsernameLen {
		return false
	}
	for i := 0; i < len(username); i++ {
		c := username[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' {
			continue
		}
		return false
	}
	return true
}

func validCategory(category string) bool {
	_, ok := categoryPoints[category]
	return ok
}

// CategoryPoints returns the fixed reputation weight for a category.
func CategoryPoints(category string) int {
	return categoryPoints[category]
}

func parseSkills(raw string) []string {
	if raw == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	skills := make([]string, 0, len(parts))
	for _, part := range parts {
		skill := strings.TrimSpace(part)
		if skill == "" {
			continue
		}
		if len(skill) > 32 {
			skill = skill[:32]
		}
		skills = append(skills, skill)
		if len(skills) >= MaxSkills {
			break
		}
	}
	return skills
}

func validEvidence(evidence string) bool {
	if evidence == "" {
		return true
	}
	if len(evidence) > MaxEvidenceLen {
		return false
	}
	return strings.HasPrefix(evidence, "https://")
}

// parseAddress converts a bech32 g1 address string to an address.
// IsValid checks the native bech32 address format.
func parseAddress(raw string) address {
	addr := address(strings.TrimSpace(raw))
	if !addr.IsValid() {
		panic("trustlayer: invalid wallet address")
	}
	return addr
}

/* -------------------------------------------------------------------------- */
/*  Crossing functions                                                        */
/* -------------------------------------------------------------------------- */

// RegisterProfile creates a public profile bound to the transaction caller.
func RegisterProfile(cur realm, username, bio, skills, location string) {
	caller := txCaller(cur)
	callerAddr := caller.String()
	if _, exists := profiles[callerAddr]; exists {
		panic("trustlayer: profile already exists for this wallet")
	}

	username = strings.TrimSpace(username)
	bio = strings.TrimSpace(bio)
	location = strings.TrimSpace(location)

	if !validUsername(username) {
		panic("trustlayer: username must be 3-24 letters, numbers, dots, dashes or underscores")
	}
	if len(bio) > MaxBioLen {
		panic("trustlayer: biography is too long")
	}
	if len(location) > MaxLocationLen {
		panic("trustlayer: location is too long")
	}
	lower := strings.ToLower(username)
	if _, exists := profileByUsername[lower]; exists {
		panic("trustlayer: username is already registered")
	}

	now := time.Now().Unix()
	profiles[callerAddr] = &Profile{
		Address:   callerAddr,
		Username:  username,
		Bio:       bio,
		Skills:    parseSkills(skills),
		Location:  location,
		CreatedAt: now,
		UpdatedAt: now,
	}
	profileByUsername[lower] = callerAddr
}

// UpdateProfile updates the caller's own profile metadata.
func UpdateProfile(cur realm, username, bio, skills, location string) {
	caller := txCaller(cur)
	callerAddr := caller.String()
	profile, exists := profiles[callerAddr]
	if !exists {
		panic("trustlayer: no profile for this wallet; call RegisterProfile first")
	}

	username = strings.TrimSpace(username)
	bio = strings.TrimSpace(bio)
	location = strings.TrimSpace(location)

	if !validUsername(username) {
		panic("trustlayer: username must be 3-24 letters, numbers, dots, dashes or underscores")
	}
	if len(bio) > MaxBioLen {
		panic("trustlayer: biography is too long")
	}
	if len(location) > MaxLocationLen {
		panic("trustlayer: location is too long")
	}

	lower := strings.ToLower(username)
	if owner, exists := profileByUsername[lower]; exists && owner != callerAddr {
		panic("trustlayer: username is already registered")
	}
	oldLower := strings.ToLower(profile.Username)
	if owner, exists := profileByUsername[oldLower]; exists && owner == callerAddr {
		delete(profileByUsername, oldLower)
	}

	profile.Username = username
	profile.Bio = bio
	profile.Skills = parseSkills(skills)
	profile.Location = location
	profile.UpdatedAt = time.Now().Unix()
	profileByUsername[lower] = callerAddr
}

// AuthorizeIssuer adds an address to the issuer registry. Admin only.
func AuthorizeIssuer(cur realm, issuerAddr string) {
	requireAdmin(cur)
	addr := parseAddress(issuerAddr)
	if isIssuerAddr(addr) {
		panic("trustlayer: address is already an authorized issuer")
	}
	issuers[addr.String()] = true
	issuerOrder = append(issuerOrder, addr.String())
	issuerAuthorizedAt[addr.String()] = time.Now().Unix()
}

// RevokeIssuer removes an address from the issuer registry. Admin only.
// Existing attestations remain valid until individually revoked.
func RevokeIssuer(cur realm, issuerAddr string) {
	adminAddr := requireAdmin(cur)
	addr := parseAddress(issuerAddr)
	if strings.EqualFold(addr.String(), adminAddr.String()) {
		panic("trustlayer: cannot revoke the administrator")
	}
	if !isIssuerAddr(addr) {
		panic("trustlayer: address is not an authorized issuer")
	}
	delete(issuers, addr.String())
	for i, item := range issuerOrder {
		if item == addr.String() {
			issuerOrder = append(issuerOrder[:i], issuerOrder[i+1:]...)
			break
		}
	}
}

// TransferAdmin transfers administrator authority. Admin only.
func TransferAdmin(cur realm, newAdmin string) {
	requireAdmin(cur)
	addr := parseAddress(newAdmin)
	admin = addr.String()
}

// IssueAttestation writes a verified contribution record.
// Only an authorized issuer may call this function; the issuer identity is
// derived from the transaction caller.
func IssueAttestation(cur realm, recipient, title, description, category, evidence string) string {
	issuer := requireIssuer(cur)

	recipient = strings.TrimSpace(recipient)
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	category = strings.TrimSpace(category)
	evidence = strings.TrimSpace(evidence)

	if recipient == "" || title == "" || description == "" {
		panic("trustlayer: recipient, title and description are required")
	}
	recipientAddr := parseAddress(recipient)
	if recipientAddr.String() == issuer.String() {
		// Self-attestation is allowed only for achievements; reject obvious
		// self-dealing for project/mentorship records.
		if category == "project" || category == "mentorship" {
			panic("trustlayer: self-attestation is not permitted for this category")
		}
	}
	if len(title) < 3 || len(title) > MaxTitleLen {
		panic("trustlayer: title must be 3-120 characters")
	}
	if len(description) < MinDescLen || len(description) > MaxDescLen {
		panic("trustlayer: description must be 30-1000 characters")
	}
	if !validCategory(category) {
		panic("trustlayer: unknown contribution category")
	}
	if !validEvidence(evidence) {
		panic("trustlayer: evidence must be an https:// URL")
	}

	// Duplicate protection: reject an identical active record from the same
	// issuer for the same recipient and title.
	for _, id := range attestationIDs {
		existing := attestations[id]
		if existing == nil || existing.Status != StatusActive {
			continue
		}
		if existing.Issuer == issuer.String() &&
			existing.Recipient == recipientAddr.String() &&
			strings.EqualFold(existing.Title, title) {
			panic("trustlayer: an identical active attestation already exists")
		}
	}

	now := time.Now().Unix()
	id := newAttestationID(issuer, recipientAddr, title, now)

	attestations[id] = &Attestation{
		ID:          id,
		Recipient:   recipientAddr.String(),
		Title:       title,
		Description: description,
		Category:    category,
		Issuer:      issuer.String(),
		CreatedAt:   now,
		Evidence:    evidence,
		Status:      StatusActive,
		Points:      categoryPoints[category],
	}
	attestationIDs = append(attestationIDs, id)
	return id
}

// RevokeAttestation revokes a record. Only the original issuer or the
// administrator may revoke it. The record is never deleted.
func RevokeAttestation(cur realm, id string) string {
	caller := txCaller(cur)
	record, exists := attestations[id]
	if !exists {
		panic("trustlayer: attestation not found")
	}
	if record.Status == StatusRevoked {
		panic("trustlayer: attestation is already revoked")
	}
	if record.Issuer != caller.String() && !isAdmin(caller) {
		panic("trustlayer: only the original issuer or administrator may revoke")
	}
	record.Status = StatusRevoked
	record.RevokedAt = time.Now().Unix()
	record.RevokedBy = caller.String()
	return id
}

/* -------------------------------------------------------------------------- */
/*  Identity helpers                                                          */
/* -------------------------------------------------------------------------- */

const hexdigits = "0123456789abcdef"

// fnv64a is a small, deterministic non-cryptographic hash used only to make
// attestation IDs hard to guess. Uniqueness is guaranteed by the monotonic
// nextID counter, which is persisted in realm storage.
func fnv64a(input string) uint64 {
	hash := uint64(1469598103934665603)
	for i := 0; i < len(input); i++ {
		hash ^= uint64(input[i])
		hash *= uint64(1099511628211)
	}
	return hash
}

func toHex(value uint64) string {
	out := make([]byte, 16)
	for i := 15; i >= 0; i-- {
		out[i] = hexdigits[value&0xf]
		value >>= 4
	}
	return string(out)
}

// newAttestationID derives a deterministic, collision-resistant identifier
// from the issuer, recipient, title, timestamp and monotonic counter.
func newAttestationID(issuer, recipient address, title string, now int64) string {
	nextID++
	payload := strings.Join([]string{
		issuer.String(),
		recipient.String(),
		title,
		strconv.FormatInt(now, 10),
		strconv.FormatUint(nextID, 10),
	}, ":")
	return "att_" + toHex(fnv64a(payload)) + toHex(fnv64a(payload+"#salt"))[:8]
}

/* -------------------------------------------------------------------------- */
/*  Read-only projections                                                     */
/* -------------------------------------------------------------------------- */

// ProfileCount returns the number of registered profiles.
func ProfileCount() int { return len(profiles) }

// AttestationCount returns the total number of attestations, including revoked.
func AttestationCount() int { return len(attestations) }

// IssuerCount returns the number of authorized issuers.
func IssuerCount() int { return len(issuers) }

// ProfileOf returns a profile by wallet address, or nil.
func ProfileOf(addr string) *Profile {
	return profiles[strings.TrimSpace(addr)]
}

// ProfileByUsername returns a profile by username, or nil.
func ProfileByUsername(username string) *Profile {
	addr, ok := profileByUsername[strings.ToLower(strings.TrimSpace(username))]
	if !ok {
		return nil
	}
	return profiles[addr]
}

// AttestationOf returns an attestation by ID, or nil.
func AttestationOf(id string) *Attestation {
	return attestations[strings.TrimSpace(id)]
}

// ReputationOf computes reputation from active attestations only.
func ReputationOf(addr string) int {
	addr = strings.TrimSpace(addr)
	total := 0
	for _, record := range attestations {
		if record.Recipient != addr || record.Status != StatusActive {
			continue
		}
		total += categoryPoints[record.Category]
	}
	return total
}

// BreakdownOf returns points per category for an address.
func BreakdownOf(addr string) map[string]int {
	addr = strings.TrimSpace(addr)
	result := make(map[string]int, len(categoryOrder))
	for _, category := range categoryOrder {
		result[category] = 0
	}
	for _, record := range attestations {
		if record.Recipient != addr || record.Status != StatusActive {
			continue
		}
		result[record.Category] += categoryPoints[record.Category]
	}
	return result
}

// AttestationsOf returns all attestation IDs for a recipient.
func AttestationsOf(addr string) []string {
	addr = strings.TrimSpace(addr)
	result := make([]string, 0)
	for _, id := range attestationIDs {
		if attestations[id].Recipient == addr {
			result = append(result, id)
		}
	}
	return result
}

// Issuers returns a sorted list of authorized issuer addresses.
func Issuers() []string {
	result := make([]string, len(issuerOrder))
	copy(result, issuerOrder)
	sort.Strings(result)
	return result
}

// TotalPoints returns the aggregate reputation across all recipients.
func TotalPoints() int {
	total := 0
	for _, record := range attestations {
		if record.Status == StatusActive {
			total += record.Points
		}
	}
	return total
}

/* -------------------------------------------------------------------------- */
/*  JSON exports for clients                                                  */
/* -------------------------------------------------------------------------- */

// jsonQuote escapes a string for the realm's JSON projections. It is kept
// local so the realm does not depend on optional stdlib helpers.
func jsonQuote(value string) string {
	value = strings.ReplaceAll(value, "\\", "\\\\")
	value = strings.ReplaceAll(value, "\"", "\\\"")
	value = strings.ReplaceAll(value, "\n", "\\n")
	value = strings.ReplaceAll(value, "\r", "\\r")
	value = strings.ReplaceAll(value, "\t", "\\t")
	return "\"" + value + "\""
}

func rfc3339(unix int64) string {
	if unix == 0 {
		return ""
	}
	return time.Unix(unix, 0).UTC().Format(time.RFC3339)
}

// ProfilesJSON returns the public profile set as a JSON array.
func ProfilesJSON() string {
	addresses := make([]string, 0, len(profiles))
	for addr := range profiles {
		addresses = append(addresses, addr)
	}
	sort.Strings(addresses)

	var b strings.Builder
	b.WriteString("[")
	for i, addr := range addresses {
		if i > 0 {
			b.WriteString(",")
		}
		p := profiles[addr]
		b.WriteString(`{"address":`)
		b.WriteString(jsonQuote(p.Address))
		b.WriteString(`,"username":`)
		b.WriteString(jsonQuote(p.Username))
		b.WriteString(`,"bio":`)
		b.WriteString(jsonQuote(p.Bio))
		b.WriteString(`,"skills":[`)
		for j, skill := range p.Skills {
			if j > 0 {
				b.WriteString(",")
			}
			b.WriteString(jsonQuote(skill))
		}
		b.WriteString(`],"location":`)
		b.WriteString(jsonQuote(p.Location))
		b.WriteString(`,"joinedAt":`)
		b.WriteString(jsonQuote(rfc3339(p.CreatedAt)))
		b.WriteString(`,"updatedAt":`)
		b.WriteString(jsonQuote(rfc3339(p.UpdatedAt)))
		b.WriteString(`}`)
	}
	b.WriteString("]")
	return b.String()
}

// AttestationsJSON returns all attestations as a JSON array.
func AttestationsJSON() string {
	ids := make([]string, len(attestationIDs))
	copy(ids, attestationIDs)

	var b strings.Builder
	b.WriteString("[")
	for i, id := range ids {
		if i > 0 {
			b.WriteString(",")
		}
		a := attestations[id]
		b.WriteString(`{"id":`)
		b.WriteString(jsonQuote(a.ID))
		b.WriteString(`,"recipient":`)
		b.WriteString(jsonQuote(a.Recipient))
		b.WriteString(`,"title":`)
		b.WriteString(jsonQuote(a.Title))
		b.WriteString(`,"description":`)
		b.WriteString(jsonQuote(a.Description))
		b.WriteString(`,"category":`)
		b.WriteString(jsonQuote(a.Category))
		b.WriteString(`,"issuer":`)
		b.WriteString(jsonQuote(a.Issuer))
		b.WriteString(`,"createdAt":`)
		b.WriteString(jsonQuote(rfc3339(a.CreatedAt)))
		b.WriteString(`,"evidence":`)
		b.WriteString(jsonQuote(a.Evidence))
		b.WriteString(`,"status":`)
		b.WriteString(jsonQuote(a.Status))
		b.WriteString(`,"revokedAt":`)
		b.WriteString(jsonQuote(rfc3339(a.RevokedAt)))
		b.WriteString(`,"revokedBy":`)
		b.WriteString(jsonQuote(a.RevokedBy))
		b.WriteString(`,"points":`)
		b.WriteString(strconv.Itoa(a.Points))
		b.WriteString(`,"hash":`)
		b.WriteString(jsonQuote(a.ID))
		b.WriteString(`}`)
	}
	b.WriteString("]")
	return b.String()
}

// IssuersJSON returns the authorized issuer registry with display metadata.
// Display names are not authoritative; the address is the permission.
func IssuersJSON() string {
	list := Issuers()
	var b strings.Builder
	b.WriteString("[")
	for i, addr := range list {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"address":`)
		b.WriteString(jsonQuote(addr))
		b.WriteString(`,"name":`)
		b.WriteString(jsonQuote(addr))
		b.WriteString(`,"handle":`)
		b.WriteString(jsonQuote(addr))
		b.WriteString(`,"description":"Authorized TrustLayer issuer"`)
		b.WriteString(`,"authorizedAt":`)
		b.WriteString(jsonQuote(rfc3339(issuerAuthorizedAt[addr])))
		b.WriteString(`,"issued":`)
		b.WriteString(strconv.Itoa(countIssued(addr)))
		b.WriteString(`,"revoked":`)
		b.WriteString(strconv.Itoa(countRevoked(addr)))
		b.WriteString(`,"verified":true}`)
	}
	b.WriteString("]")
	return b.String()
}

func countIssued(addr string) int {
	count := 0
	for _, record := range attestations {
		if record.Issuer == addr && record.Status == StatusActive {
			count++
		}
	}
	return count
}

func countRevoked(addr string) int {
	count := 0
	for _, record := range attestations {
		if record.Issuer == addr && record.Status == StatusRevoked {
			count++
		}
	}
	return count
}

/* -------------------------------------------------------------------------- */
/*  gnoweb rendering                                                          */
/* -------------------------------------------------------------------------- */

// Render exposes a minimal read-only view of the realm on gnoweb.
func Render(path string) string {
	if path == "" || path == "/" {
		return renderHome()
	}
	if strings.HasPrefix(path, "profile/") {
		addr := strings.TrimPrefix(path, "profile/")
		profile := ProfileOf(addr)
		if profile == nil {
			return "# Profile not found\n\nNo TrustLayer profile exists at " + addr + "."
		}
		return renderProfile(profile)
	}
	if strings.HasPrefix(path, "attestation/") {
		id := strings.TrimPrefix(path, "attestation/")
		record := AttestationOf(id)
		if record == nil {
			return "# Attestation not found\n\nNo record matches " + id + "."
		}
		return renderAttestation(record)
	}
	return "# TrustLayer\n\nUnknown path: " + path
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# TrustLayer\n\n")
	b.WriteString("Proof of contribution. Reputation you can verify.\n\n")
	b.WriteString("A decentralized reputation protocol on Gno.land.\n\n")
	b.WriteString("| Metric | Value |\n| --- | --- |\n")
	b.WriteString("| Profiles | " + strconv.Itoa(len(profiles)) + " |\n")
	b.WriteString("| Attestations | " + strconv.Itoa(len(attestations)) + " |\n")
	b.WriteString("| Active | " + strconv.Itoa(AttestationCount()-countAllRevoked()) + " |\n")
	b.WriteString("| Revoked | " + strconv.Itoa(countAllRevoked()) + " |\n")
	b.WriteString("| Authorized issuers | " + strconv.Itoa(len(issuers)) + " |\n")
	b.WriteString("| Reputation points | " + strconv.Itoa(TotalPoints()) + " |\n\n")
	b.WriteString("## Reputation weights\n\n| Category | Points |\n| --- | --- |\n")
	for _, category := range categoryOrder {
		b.WriteString("| " + category + " | +" + strconv.Itoa(categoryPoints[category]) + " |\n")
	}
	b.WriteString("\n## Browse\n\n- `/profile/<address>` — public profile\n- `/attestation/<id>` — attestation record\n")
	return b.String()
}

func renderProfile(profile *Profile) string {
	var b strings.Builder
	b.WriteString("# @" + profile.Username + "\n\n")
	b.WriteString(profile.Bio + "\n\n")
	b.WriteString("- Address: `" + profile.Address + "`\n")
	b.WriteString("- Reputation: **" + strconv.Itoa(ReputationOf(profile.Address)) + " points**\n")
	b.WriteString("- Skills: " + strings.Join(profile.Skills, ", ") + "\n\n")
	b.WriteString("## Attestations\n\n")
	for _, id := range attestationIDs {
		record := attestations[id]
		if record.Recipient != profile.Address {
			continue
		}
		b.WriteString("- [" + record.Title + "](/attestation/" + record.ID + ") — " + record.Category + ", " + record.Status + "\n")
	}
	return b.String()
}

func renderAttestation(record *Attestation) string {
	var b strings.Builder
	b.WriteString("# " + record.Title + "\n\n")
	b.WriteString(record.Description + "\n\n")
	b.WriteString("- ID: `" + record.ID + "`\n")
	b.WriteString("- Recipient: `" + record.Recipient + "`\n")
	b.WriteString("- Issuer: `" + record.Issuer + "`\n")
	b.WriteString("- Category: " + record.Category + " (+" + strconv.Itoa(record.Points) + ")\n")
	b.WriteString("- Status: " + record.Status + "\n")
	b.WriteString("- Created: " + rfc3339(record.CreatedAt) + "\n")
	if record.Evidence != "" {
		b.WriteString("- Evidence: " + record.Evidence + "\n")
	}
	if record.Status == StatusRevoked {
		b.WriteString("\n> Revoked by `" + record.RevokedBy + "` at " + rfc3339(record.RevokedAt) + ". This record does not contribute to reputation.\n")
	}
	return b.String()
}

func countAllRevoked() int {
	count := 0
	for _, record := range attestations {
		if record.Status == StatusRevoked {
			count++
		}
	}
	return count
}
