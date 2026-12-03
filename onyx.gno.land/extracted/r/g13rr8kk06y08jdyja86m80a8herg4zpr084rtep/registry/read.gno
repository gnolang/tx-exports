package registry

// Public read interface.
//
// These functions are non-crossing: any realm can import this package and
// call them directly, and so can gnokey (vm/qeval) and gnoweb. They never
// return pointers into internal state; every result is a freshly built value
// (struct, string, slice) that callers may keep or modify without touching
// Guildmark's storage.
//
// Stable interface for consumers:
//
//	IsVerified(guildID string, contributor address) bool
//	GetAttestation(id int) (AttestationView, bool)
//	AttestationStatus(id int) string  // "valid", "revoked" or "" if unknown

import "gno.land/p/nt/avl/v0"

// AttestationView is a copied, read-only snapshot of an attestation plus its
// current revocation status.
type AttestationView struct {
	ID             int
	GuildID        string
	ContributionID int
	Contributor    address
	Issuer         address
	Repo           string
	RepoURL        string
	PRNumber       int
	MergeCommit    string
	Note           string
	IssuedAtUnix   int64
	IssuedHeight   int64

	Status  string // StatusValid or StatusRevoked
	Revoked bool

	// Populated only when Revoked is true.
	RevocationID     int
	RevokedBy        address
	RevocationReason string
	RevokedAtUnix    int64
	RevokedHeight    int64
}

// ContributionView is a copied snapshot of a contribution submission.
type ContributionView struct {
	ID              int
	GuildID         string
	Contributor     address
	Repo            string
	RepoURL         string
	PRNumber        int
	MergeCommit     string
	SubmittedAtUnix int64
	SubmittedHeight int64
	Status          string // pending, attested or rejected
	ReviewedBy      address
	RejectReason    string
	AttestationID   int
}

// GuildView is a copied snapshot of a guild's public metadata.
type GuildView struct {
	ID                string
	Name              string
	Description       string
	Owner             address
	CreatedBy         address
	CreatedAtUnix     int64
	CreatedHeight     int64
	MaintainerCount   int
	ContributionCount int
	AttestationCount  int
}

// IsVerified reports whether contributor currently holds at least one
// non-revoked attestation in the guild. Unknown guilds return false.
func IsVerified(guildID string, contributor address) bool {
	return len(ValidAttestationIDs(guildID, contributor)) > 0
}

// ValidAttestationIDs returns the IDs of the contributor's non-revoked
// attestations in the guild, oldest first.
func ValidAttestationIDs(guildID string, contributor address) []int {
	out := []int{}
	for _, id := range AttestationIDsOf(guildID, contributor) {
		if !revokedBy.Has(padID(id)) {
			out = append(out, id)
		}
	}
	return out
}

// AttestationIDsOf returns every attestation ID (valid or revoked) issued to
// the contributor in the guild, oldest first.
func AttestationIDsOf(guildID string, contributor address) []int {
	g, ok := guilds.Get(guildID).(*guild)
	if !ok {
		return []int{}
	}
	ids, _ := g.byContributor.Get(contributor.String()).([]int)
	out := make([]int, len(ids))
	copy(out, ids)
	return out
}

// GetAttestation returns a snapshot of the attestation with its current
// status. ok is false if no such attestation exists.
func GetAttestation(id int) (AttestationView, bool) {
	a, ok := attestations.Get(padID(id)).(*attestation)
	if !ok {
		return AttestationView{}, false
	}
	return attestationView(a), true
}

// AttestationStatus returns StatusValid, StatusRevoked, or "" if the
// attestation does not exist.
func AttestationStatus(id int) string {
	if !attestations.Has(padID(id)) {
		return ""
	}
	if revokedBy.Has(padID(id)) {
		return StatusRevoked
	}
	return StatusValid
}

// GetContribution returns a snapshot of a contribution submission.
func GetContribution(id int) (ContributionView, bool) {
	c, ok := contributions.Get(padID(id)).(*contribution)
	if !ok {
		return ContributionView{}, false
	}
	return contributionView(c), true
}

// GetGuild returns a snapshot of a guild's public metadata.
func GetGuild(id string) (GuildView, bool) {
	g, ok := guilds.Get(id).(*guild)
	if !ok {
		return GuildView{}, false
	}
	return guildView(g), true
}

// IsMaintainer reports whether addr is currently a maintainer of the guild.
func IsMaintainer(guildID string, addr address) bool {
	g, ok := guilds.Get(guildID).(*guild)
	return ok && g.maintainers.Has(addr.String())
}

// Maintainers returns the guild's current maintainer addresses.
func Maintainers(guildID string) []address {
	out := []address{}
	g, ok := guilds.Get(guildID).(*guild)
	if !ok {
		return out
	}
	g.maintainers.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*maintainer).addr)
		return false
	})
	return out
}

// GuildOwner returns the guild's current owner, or "" for unknown guilds.
func GuildOwner(guildID string) address {
	g, ok := guilds.Get(guildID).(*guild)
	if !ok {
		return ""
	}
	return g.owner
}

// RealmPath returns this realm's package path (e.g. "gno.land/r/<ns>/registry").
func RealmPath() string {
	return "gno.land" + webPath
}

// Totals returns global record counts.
func Totals() (guildCount, contributionCount, attestationCount, revocationCount int) {
	return guilds.Size(), contributions.Size(), attestations.Size(), revocations.Size()
}

// ---------------------------------------------------------------------------

func attestationView(a *attestation) AttestationView {
	v := AttestationView{
		ID:             a.id,
		GuildID:        a.guildID,
		ContributionID: a.contributionID,
		Contributor:    a.contributor,
		Issuer:         a.issuer,
		Repo:           a.repo,
		RepoURL:        a.repoURL,
		PRNumber:       a.prNumber,
		MergeCommit:    a.mergeCommit,
		Note:           a.note,
		IssuedAtUnix:   a.issuedAt.Unix(),
		IssuedHeight:   a.issuedH,
		Status:         StatusValid,
	}
	if r, ok := revocationFor(a.id); ok {
		v.Status = StatusRevoked
		v.Revoked = true
		v.RevocationID = r.id
		v.RevokedBy = r.revoker
		v.RevocationReason = r.reason
		v.RevokedAtUnix = r.revokedAt.Unix()
		v.RevokedHeight = r.revokedH
	}
	return v
}

func contributionView(c *contribution) ContributionView {
	return ContributionView{
		ID:              c.id,
		GuildID:         c.guildID,
		Contributor:     c.contributor,
		Repo:            c.repo,
		RepoURL:         c.repoURL,
		PRNumber:        c.prNumber,
		MergeCommit:     c.mergeCommit,
		SubmittedAtUnix: c.submittedAt.Unix(),
		SubmittedHeight: c.submittedH,
		Status:          c.status,
		ReviewedBy:      c.reviewedBy,
		RejectReason:    c.rejectReason,
		AttestationID:   c.attestationID,
	}
}

func guildView(g *guild) GuildView {
	return GuildView{
		ID:                g.id,
		Name:              g.name,
		Description:       g.description,
		Owner:             g.owner,
		CreatedBy:         g.createdBy,
		CreatedAtUnix:     g.createdAt.Unix(),
		CreatedHeight:     g.createdH,
		MaintainerCount:   g.maintainers.Size(),
		ContributionCount: g.contributions.Size(),
		AttestationCount:  g.attests.Size(),
	}
}

// keysDesc returns up to limit padID keys from t, newest first.
func keysDesc(t *avl.Tree, limit int) []string {
	out := []string{}
	t.ReverseIterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return len(out) >= limit
	})
	return out
}
