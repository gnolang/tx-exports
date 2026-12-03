// Package registry is the Guildmark protocol realm: open-source guilds,
// their maintainers, contribution submissions, maintainer-issued
// attestations and append-only revocations.
//
// Trust model: maintainers are the trust anchor. Guildmark records who
// attested what and when; it does not by itself prove code quality, and a
// wallet address is not proof of a unique human. Repository, PR number and
// merge commit are evidence submitted by the contributor and checked by
// maintainers off-chain, not certified by this realm.
package registry

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	guilds = avl.NewTree() // guild id -> *guild

	contributions = avl.NewTree() // padID -> *contribution
	attestations  = avl.NewTree() // padID -> *attestation
	revocations   = avl.NewTree() // padID -> *revocation

	// revokedBy: attestation padID -> revocation id. One revocation per
	// attestation; revocation is terminal.
	revokedBy = avl.NewTree()

	// claims: guild|repo#pr -> contribution id of the live (pending or
	// attested) submission, preventing duplicate claims on the same PR.
	claims = avl.NewTree()

	lastContributionID int
	lastAttestationID  int
	lastRevocationID   int
)

// ---------------------------------------------------------------------------
// Guilds and ownership

// CreateGuild registers a new guild. The caller becomes its owner. The owner
// is NOT automatically a maintainer; call AddMaintainer to authorize
// reviewers (including the owner, if desired).
func CreateGuild(cur realm, id, name, description string) {
	caller := cur.Previous().Address()
	validateGuildID(id)
	name = validateText("name", name, 1, maxNameLen)
	description = validateText("description", description, 0, maxDescriptionLen)
	if guilds.Has(id) {
		panic("guild already exists: " + id)
	}
	now, h := time.Now(), runtime.ChainHeight()
	g := &guild{
		id:            id,
		name:          name,
		description:   description,
		owner:         caller,
		createdBy:     caller,
		createdAt:     now,
		createdH:      h,
		maintainers:   avl.NewTree(),
		contributions: avl.NewTree(),
		attests:       avl.NewTree(),
		byContributor: avl.NewTree(),
	}
	g.events = append(g.events, membershipEvent{EventGuildCreated, caller, caller, now, h})
	guilds.Set(id, g)
	chain.Emit("GuildCreated", "guild", id, "owner", caller.String())
}

// TransferOwnership hands guild ownership to a new address. Owner only.
func TransferOwnership(cur realm, guildID string, newOwner address) {
	caller := cur.Previous().Address()
	g := mustGuild(guildID)
	assertOwner(g, caller)
	validateAddress("new owner", newOwner)
	if newOwner == g.owner {
		panic("address is already the owner")
	}
	g.owner = newOwner
	g.events = append(g.events, membershipEvent{EventOwnerTransferred, newOwner, caller, time.Now(), runtime.ChainHeight()})
	chain.Emit("OwnershipTransferred", "guild", guildID, "from", caller.String(), "to", newOwner.String())
}

// AddMaintainer authorizes an address to review, attest and revoke within
// the guild. Owner only.
func AddMaintainer(cur realm, guildID string, addr address) {
	caller := cur.Previous().Address()
	g := mustGuild(guildID)
	assertOwner(g, caller)
	validateAddress("maintainer", addr)
	if g.maintainers.Has(addr.String()) {
		panic("address is already a maintainer")
	}
	now, h := time.Now(), runtime.ChainHeight()
	g.maintainers.Set(addr.String(), &maintainer{addr: addr, addedBy: caller, addedAt: now, addedH: h})
	g.events = append(g.events, membershipEvent{EventMaintainerAdded, addr, caller, now, h})
	chain.Emit("MaintainerAdded", "guild", guildID, "maintainer", addr.String())
}

// RemoveMaintainer revokes an address's maintainer authority with immediate
// effect for all subsequent operations. Attestations it already issued stay
// on record and stay valid unless a current maintainer revokes them.
// Owner only.
func RemoveMaintainer(cur realm, guildID string, addr address) {
	caller := cur.Previous().Address()
	g := mustGuild(guildID)
	assertOwner(g, caller)
	if _, removed := g.maintainers.Remove(addr.String()); !removed {
		panic("address is not a maintainer")
	}
	g.events = append(g.events, membershipEvent{EventMaintainerRemoved, addr, caller, time.Now(), runtime.ChainHeight()})
	chain.Emit("MaintainerRemoved", "guild", guildID, "maintainer", addr.String())
}

// ---------------------------------------------------------------------------
// Contributions

// SubmitContribution records a contribution claim for maintainer review and
// returns its ID. The caller is recorded as the contributor. The repository,
// PR number and merge commit are evidence, not proof: a maintainer must
// check them before attesting.
func SubmitContribution(cur realm, guildID, repo, repoURL string, prNumber int, mergeCommit string) int {
	caller := cur.Previous().Address()
	g := mustGuild(guildID)
	repo = validateRepo(repo)
	repoURL = validateRepoURL(repoURL)
	validatePRNumber(prNumber)
	mergeCommit = validateCommit(mergeCommit)

	key := claimKey(guildID, repo, prNumber)
	if v, ok := claims.Get(key).(int); ok {
		panic("pull request already has a live claim in this guild: contribution #" + strconv.Itoa(v))
	}

	lastContributionID++
	c := &contribution{
		id:          lastContributionID,
		guildID:     guildID,
		contributor: caller,
		repo:        repo,
		repoURL:     repoURL,
		prNumber:    prNumber,
		mergeCommit: mergeCommit,
		submittedAt: time.Now(),
		submittedH:  runtime.ChainHeight(),
		status:      ContributionPending,
	}
	contributions.Set(padID(c.id), c)
	g.contributions.Set(padID(c.id), true)
	claims.Set(key, c.id)
	chain.Emit("ContributionSubmitted", "guild", guildID, "id", strconv.Itoa(c.id), "contributor", caller.String())
	return c.id
}

// Attest approves a pending contribution and creates a permanent
// attestation, returning its ID. Caller must be a current maintainer of the
// contribution's guild and must not be the contributor.
func Attest(cur realm, contributionID int, note string) int {
	caller := cur.Previous().Address()
	c := mustContribution(contributionID)
	g := mustGuild(c.guildID)
	assertMaintainer(g, caller)
	if c.status != ContributionPending {
		panic("contribution is not pending (status: " + c.status + ")")
	}
	if caller == c.contributor {
		panic("maintainers cannot attest their own contributions")
	}
	note = validateText("note", note, 0, maxNoteLen)

	now, h := time.Now(), runtime.ChainHeight()
	lastAttestationID++
	a := &attestation{
		id:             lastAttestationID,
		guildID:        c.guildID,
		contributionID: c.id,
		contributor:    c.contributor,
		issuer:         caller,
		repo:           c.repo,
		repoURL:        c.repoURL,
		prNumber:       c.prNumber,
		mergeCommit:    c.mergeCommit,
		note:           note,
		issuedAt:       now,
		issuedH:        h,
	}
	attestations.Set(padID(a.id), a)
	g.attests.Set(padID(a.id), true)

	key := c.contributor.String()
	var ids []int
	if v, ok := g.byContributor.Get(key).([]int); ok {
		ids = v
	}
	g.byContributor.Set(key, append(ids, a.id))

	c.status = ContributionAttested
	c.reviewedBy = caller
	c.reviewedAt = now
	c.reviewedH = h
	c.attestationID = a.id
	chain.Emit("AttestationIssued", "guild", c.guildID, "id", strconv.Itoa(a.id),
		"contribution", strconv.Itoa(c.id), "contributor", c.contributor.String(), "issuer", caller.String())
	return a.id
}

// RejectContribution closes a pending contribution without attesting it.
// Caller must be a current maintainer. The PR may be resubmitted later.
func RejectContribution(cur realm, contributionID int, reason string) {
	caller := cur.Previous().Address()
	c := mustContribution(contributionID)
	g := mustGuild(c.guildID)
	assertMaintainer(g, caller)
	if c.status != ContributionPending {
		panic("contribution is not pending (status: " + c.status + ")")
	}
	reason = validateText("reason", reason, 1, maxReasonLen)
	c.status = ContributionRejected
	c.reviewedBy = caller
	c.reviewedAt = time.Now()
	c.reviewedH = runtime.ChainHeight()
	c.rejectReason = reason
	claims.Remove(claimKey(c.guildID, c.repo, c.prNumber))
	chain.Emit("ContributionRejected", "guild", c.guildID, "id", strconv.Itoa(c.id))
}

// ---------------------------------------------------------------------------
// Revocation

// Revoke marks an attestation as no longer valid by appending a revocation
// record. The original attestation is preserved unchanged. Caller must be a
// current maintainer of the attestation's guild. Revocation is terminal and
// the revoked PR cannot be re-claimed in the same guild. Returns the
// revocation ID.
func Revoke(cur realm, attestationID int, reason string) int {
	caller := cur.Previous().Address()
	a := mustAttestation(attestationID)
	g := mustGuild(a.guildID)
	assertMaintainer(g, caller)
	if revokedBy.Has(padID(a.id)) {
		panic("attestation is already revoked")
	}
	reason = validateText("reason", reason, 1, maxReasonLen)

	lastRevocationID++
	r := &revocation{
		id:            lastRevocationID,
		attestationID: a.id,
		guildID:       a.guildID,
		revoker:       caller,
		reason:        reason,
		revokedAt:     time.Now(),
		revokedH:      runtime.ChainHeight(),
	}
	revocations.Set(padID(r.id), r)
	revokedBy.Set(padID(a.id), r.id)
	chain.Emit("AttestationRevoked", "guild", a.guildID, "id", strconv.Itoa(a.id),
		"revocation", strconv.Itoa(r.id), "revoker", caller.String())
	return r.id
}

// ---------------------------------------------------------------------------
// Authorization and lookup helpers (unexported)

func assertOwner(g *guild, caller address) {
	if caller != g.owner {
		panic("unauthorized: only the guild owner can do this")
	}
}

// assertMaintainer reads the live maintainer set on every call; there is no
// cached permission state.
func assertMaintainer(g *guild, caller address) {
	if !g.maintainers.Has(caller.String()) {
		panic("unauthorized: caller is not a maintainer of guild " + g.id)
	}
}

func mustGuild(id string) *guild {
	v, ok := guilds.Get(id).(*guild)
	if !ok {
		panic("guild not found: " + id)
	}
	return v
}

func mustContribution(id int) *contribution {
	v, ok := contributions.Get(padID(id)).(*contribution)
	if !ok {
		panic("contribution not found: " + strconv.Itoa(id))
	}
	return v
}

func mustAttestation(id int) *attestation {
	v, ok := attestations.Get(padID(id)).(*attestation)
	if !ok {
		panic("attestation not found: " + strconv.Itoa(id))
	}
	return v
}

func revocationFor(attestationID int) (*revocation, bool) {
	rid, ok := revokedBy.Get(padID(attestationID)).(int)
	if !ok {
		return nil, false
	}
	r, ok := revocations.Get(padID(rid)).(*revocation)
	return r, ok
}

func claimKey(guildID, repo string, pr int) string {
	return guildID + "|" + strings.ToLower(repo) + "#" + strconv.Itoa(pr)
}

// padID gives fixed-width keys so AVL iteration is in numeric order.
func padID(id int) string {
	return ufmt.Sprintf("%010d", id)
}
