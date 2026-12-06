package releasequorum

import (
	"chain"
	"chain/runtime"
	"crypto/bech32"
	"strings"
)

const maxReviewers = 8

type project struct {
	maintainer address
	slug       string
	quorum     int
	reviewers  []address
	releases   map[string]*release
	versions   []string
}

type release struct {
	digest       string
	proposedAt   int64
	reviews      map[address]review
	revokedAt    int64
	revokeReason string
}

type review struct {
	evidence  string
	active    bool
	updatedAt int64
}

var (
	projects   = make(map[string]*project)
	projectIDs []string
)

// RegisterProject creates a project under the caller's address. Reviewers is a
// comma-separated list of distinct g1 addresses. The policy is fixed at creation.
func RegisterProject(cur realm, slug string, quorum int, reviewers string) string {
	maintainer := signer(cur)
	if !validLabel(slug, 32) {
		panic("use a project slug of up to 32 lowercase letters, digits, dots or hyphens")
	}
	id := projectID(maintainer, slug)
	if projects[id] != nil {
		panic("project already exists")
	}
	roster := parseReviewers(maintainer, quorum, reviewers)
	projects[id] = &project{maintainer, slug, quorum, roster, make(map[string]*release), nil}
	projectIDs = append(projectIDs, id)
	chain.Emit("ProjectRegistered", "project", id)
	return id
}

// Propose pins the SHA-256 of an artifact under an unused version label.
func Propose(cur realm, slug, version, digest string) {
	p := requireProject(signer(cur), slug)
	if !validLabel(version, 32) {
		panic("use a version of up to 32 lowercase letters, digits, dots or hyphens")
	}
	if !validDigest(digest) {
		panic("use a 64-character lowercase SHA-256 digest")
	}
	if p.releases[version] != nil {
		panic("version already exists")
	}
	p.releases[version] = &release{
		digest: digest, proposedAt: runtime.ChainHeight(), reviews: make(map[address]review),
	}
	p.versions = append(p.versions, version)
	chain.Emit("ReleaseProposed", "project", projectID(p.maintainer, slug), "version", version, "digest", digest)
}

// Approve records the signer's review of the exact artifact and the SHA-256 of
// their review evidence. An active approval cannot be overwritten.
func Approve(cur realm, maintainer address, slug, version, digest, evidence string) {
	reviewer := signer(cur)
	p := requireProject(maintainer, slug)
	r := p.openRelease(version, reviewer)
	if digest != r.digest {
		panic("artifact digest differs from proposal")
	}
	if !validDigest(evidence) {
		panic("use a 64-character lowercase SHA-256 of the review evidence")
	}
	if r.reviews[reviewer].active {
		panic("reviewer already approved this release")
	}
	r.reviews[reviewer] = review{evidence: evidence, active: true, updatedAt: runtime.ChainHeight()}
	chain.Emit("ReleaseApproved", "project", projectID(maintainer, slug), "version", version,
		"digest", digest, "reviewer", string(reviewer), "evidence", evidence)
}

// Withdraw clears the caller's approval. A new approval requires a new transaction.
func Withdraw(cur realm, maintainer address, slug, version string) {
	reviewer := signer(cur)
	p := requireProject(maintainer, slug)
	r := p.openRelease(version, reviewer)
	last := r.reviews[reviewer]
	if !last.active {
		panic("reviewer has no active approval")
	}
	last.active = false
	last.updatedAt = runtime.ChainHeight()
	r.reviews[reviewer] = last
	chain.Emit("ApprovalWithdrawn", "project", projectID(maintainer, slug), "version", version, "reviewer", string(reviewer))
}

// Revoke permanently closes the version. A replacement needs a new proposal and reviews.
func Revoke(cur realm, slug, version, reason string) {
	p := requireProject(signer(cur), slug)
	r := p.requireRelease(version)
	if r.revokeReason != "" {
		panic("release is already revoked")
	}
	if revokeLabel(reason) == "" {
		panic("reason must be build-mismatch, failed-check, superseded or other")
	}
	r.revokedAt = runtime.ChainHeight()
	r.revokeReason = reason
	chain.Emit("ReleaseRevoked", "project", projectID(p.maintainer, slug), "version", version, "reason", reason)
}

// Check answers whether the exact artifact meets the project's live release policy.
// Call this at the point of use. Missing projects and unknown versions fail closed.
func Check(maintainer address, slug, version, digest string) bool {
	p := projects[projectID(maintainer, slug)]
	if p == nil {
		return false
	}
	r := p.releases[version]
	return r != nil && r.digest == digest && r.revokeReason == "" && p.activeCount(r) >= p.quorum
}

func signer(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("submit a direct wallet call")
	}
	return caller.Address()
}

func projectID(maintainer address, slug string) string {
	return string(maintainer) + "/" + slug
}

func requireProject(maintainer address, slug string) *project {
	p := projects[projectID(maintainer, slug)]
	if p == nil {
		panic("project not found for this maintainer")
	}
	return p
}

func (p *project) requireRelease(version string) *release {
	r := p.releases[version]
	if r == nil {
		panic("release version not found")
	}
	return r
}

func (p *project) openRelease(version string, reviewer address) *release {
	for _, member := range p.reviewers {
		if member == reviewer {
			r := p.requireRelease(version)
			if r.revokeReason != "" {
				panic("release is revoked")
			}
			return r
		}
	}
	panic("caller is not a reviewer for this project")
}

func (p *project) activeCount(r *release) int {
	count := 0
	for _, member := range p.reviewers {
		if r.reviews[member].active {
			count++
		}
	}
	return count
}

func parseReviewers(maintainer address, quorum int, reviewers string) []address {
	if len(reviewers) > 384 {
		panic("use a comma-separated list of at most eight reviewer addresses")
	}
	fields := strings.Split(reviewers, ",")
	if quorum < 2 || quorum > len(fields) || len(fields) > maxReviewers {
		panic("choose a quorum of at least two within a roster of at most eight")
	}
	seen := map[address]bool{maintainer: true}
	roster := make([]address, 0, len(fields))
	for _, field := range fields {
		field = strings.TrimSpace(field)
		hrp, data, err := bech32.Decode(field)
		if err != nil || hrp != "g" || len(data) != 32 || field != strings.ToLower(field) {
			panic("reviewers must be lowercase g1 wallet addresses")
		}
		member := address(field)
		if seen[member] {
			panic("reviewers must be distinct and exclude the maintainer")
		}
		seen[member] = true
		roster = append(roster, member)
	}
	return roster
}

func validLabel(value string, maxLength int) bool {
	if len(value) == 0 || len(value) > maxLength {
		return false
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		alphanumeric := c >= 'a' && c <= 'z' || c >= '0' && c <= '9'
		if !alphanumeric && ((c != '-' && c != '.') || i == 0 || i == len(value)-1) {
			return false
		}
	}
	return true
}

func validDigest(value string) bool {
	if len(value) != 64 {
		return false
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

func revokeLabel(reason string) string {
	switch reason {
	case "build-mismatch":
		return "Build fingerprint mismatch"
	case "failed-check":
		return "Release check failed"
	case "superseded":
		return "Superseded by a new version"
	case "other":
		return "Withdrawn by the maintainer"
	}
	return ""
}
