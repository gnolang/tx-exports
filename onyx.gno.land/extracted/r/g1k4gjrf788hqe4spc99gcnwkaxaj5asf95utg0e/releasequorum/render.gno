package releasequorum

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"

	"gno.land/p/nt/ufmt/v0"
)

const pageSize = 10

var renderBase = "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")

// Render serves the project directory, a project's versions, or a release receipt.
func Render(path string) string {
	base := renderBase
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderDirectory(base, 1)
	case len(parts) == 2 && parts[0] == "page":
		if page, err := strconv.Atoi(parts[1]); err == nil && page >= 1 && page <= (len(projectIDs)+pageSize-1)/pageSize {
			return renderDirectory(base, page)
		}
	case len(parts) >= 2 && len(parts) <= 4:
		id := parts[0] + "/" + parts[1]
		if p := projects[id]; p != nil {
			if len(parts) == 2 {
				return renderProject(base, id, p, 1)
			}
			if len(parts) == 3 {
				if r := p.releases[parts[2]]; r != nil {
					return renderReceipt(base, id, p, parts[2], r)
				}
			}
			if len(parts) == 4 && parts[2] == "page" {
				if page, err := strconv.Atoi(parts[3]); err == nil && page >= 1 && page <= (len(p.versions)+pageSize-1)/pageSize {
					return renderProject(base, id, p, page)
				}
			}
		}
	}
	return "# Receipt not found\n\n[Back to Release Quorum](" + base + ")\n"
}

func renderDirectory(base string, page int) string {
	var out strings.Builder
	ufmt.Fprintf(&out, "# Release Quorum\n\n> A quorum clears the release. One SHA-256 identifies the exact build.\n\n")
	ufmt.Fprintf(&out, "Maintainers pin an artifact. Reviewers sign its fingerprint. Downstream realms check the live result before rollout.\n\n")
	ufmt.Fprintf(&out, "[Register a project](%s$help&func=RegisterProject) · [Read the check API](%s$source&file=registry.gno)\n\n", base, base)
	ufmt.Fprint(&out, "## Projects\n\n")
	if len(projectIDs) == 0 {
		ufmt.Fprint(&out, "Register a project to set its reviewer roster and quorum.\n")
	}
	end := len(projectIDs) - (page-1)*pageSize
	for i := end - 1; i >= 0 && i >= end-pageSize; i-- {
		id := projectIDs[i]
		p := projects[id]
		ufmt.Fprintf(&out, "- [%s](%s:%s) · %d of %d reviews required · %d release(s)\n", p.slug, base, id, p.quorum, len(p.reviewers), len(p.versions))
	}
	pager(&out, base+":page/", page, end > pageSize)
	return out.String()
}

func renderProject(base, id string, p *project, page int) string {
	var out strings.Builder
	ufmt.Fprintf(&out, "[Release Quorum](%s) / %s\n\n# %s\n\n", base, p.slug, p.slug)
	ufmt.Fprintf(&out, "**Policy** · %d of %d reviewers\n\n**Maintainer** · `%s`\n\n", p.quorum, len(p.reviewers), string(p.maintainer))
	ufmt.Fprintf(&out, "[Propose a release](%s$help&func=Propose&slug=%s)\n\n## Releases\n\n", base, p.slug)
	if len(p.versions) == 0 {
		ufmt.Fprint(&out, "The maintainer can pin the first artifact with its release version and SHA-256.\n")
	}
	end := len(p.versions) - (page-1)*pageSize
	for i := end - 1; i >= 0 && i >= end-pageSize; i-- {
		version := p.versions[i]
		r := p.releases[version]
		n := p.activeCount(r)
		ufmt.Fprintf(&out, "- [%s](%s:%s/%s) · **%s** · %d of %d approvals\n", version, base, id, version, decision(p, r, n), n, p.quorum)
	}
	pager(&out, base+":"+id+"/page/", page, end > pageSize)

	ufmt.Fprint(&out, "\n## Reviewer roster\n\n")
	for _, member := range p.reviewers {
		ufmt.Fprintf(&out, "- `%s`\n", string(member))
	}
	return out.String()
}

func renderReceipt(base, id string, p *project, version string, r *release) string {
	var out strings.Builder
	ufmt.Fprintf(&out, "[Release Quorum](%s) / [%s](%s:%s)\n\n# %s · %s\n\n", base, p.slug, base, id, p.slug, version)
	n := p.activeCount(r)
	ufmt.Fprintf(&out, "> **%s** · %d of %d required approvals\n\n", decision(p, r, n), n, p.quorum)
	if r.revokeReason != "" {
		ufmt.Fprintf(&out, "%s at block %d. A replacement needs a new version and fresh approvals.\n\n", revokeLabel(r.revokeReason), r.revokedAt)
	}
	ufmt.Fprintf(&out, "## Artifact fingerprint\n\nSHA-256 · proposed at block %d\n\n```text\n%s\n```\n\n", r.proposedAt, r.digest)
	ufmt.Fprint(&out, "## Review evidence\n\n")
	for _, member := range p.reviewers {
		status := "Awaiting review"
		if vote := r.reviews[member]; vote.evidence != "" {
			status = "Withdrawn"
			if vote.active {
				status = "Approved"
			}
			ufmt.Fprintf(&out, "- **%s** · `%s` · block %d\n\n  Evidence SHA-256 · `%s`\n\n", status, string(member), vote.updatedAt, vote.evidence)
		} else {
			ufmt.Fprintf(&out, "- %s · `%s`\n\n", status, string(member))
		}
	}
	if r.revokeReason == "" {
		ufmt.Fprintf(&out, "[Approve this fingerprint](%s$help&func=Approve&maintainer=%s&slug=%s&version=%s&digest=%s) · ", base, string(p.maintainer), p.slug, version, r.digest)
		ufmt.Fprintf(&out, "[Withdraw approval](%s$help&func=Withdraw&maintainer=%s&slug=%s&version=%s) · ", base, string(p.maintainer), p.slug, version)
		ufmt.Fprintf(&out, "[Revoke release](%s$help&func=Revoke&slug=%s&version=%s)\n", base, p.slug, version)
	}
	return out.String()
}

func decision(p *project, r *release, n int) string {
	switch {
	case r.revokeReason != "":
		return "Revoked"
	case n >= p.quorum:
		return "Ready for rollout"
	default:
		return "Waiting for reviews"
	}
}

func pager(out *strings.Builder, prefix string, page int, older bool) {
	if page > 1 {
		ufmt.Fprintf(out, "\n[Newer](%s%d)\n", prefix, page-1)
	}
	if older {
		ufmt.Fprintf(out, "\n[Older](%s%d)\n", prefix, page+1)
	}
}
