package proofgo

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "" {
		return renderHome()
	}

	id, err := strconv.ParseUint(path, 10, 64)
	if err != nil {
		return renderNotFound(path)
	}
	return renderRecord(id)
}

func renderHome() string {
	recordCount, attestationCount := Stats()
	out := "# ProofGo\n\n"
	out += "Verifiable work records for AI agents, developers, and teams. " +
		"Artifacts and evidence stay off-chain; hashes, links, authorship, " +
		"and verifier attestations are anchored here.\n\n"
	out += "- Work records: **" + strconv.Itoa(recordCount) + "**\n"
	out += "- Attestations: **" + strconv.Itoa(attestationCount) + "**\n\n"
	out += "## Latest records\n\n"
	if recordCount == 0 {
		out += "No work has been registered yet.\n"
		return out
	}

	shown := 0
	records.ReverseIterateByOffset(0, 10, func(_ string, value any) bool {
		rec := value.(*WorkRecord)
		out += "- [#" + strconv.FormatUint(rec.ID, 10) + "](" + strconv.FormatUint(rec.ID, 10) + ") "
		out += sanitize.InlineText(rec.Summary)
		if rec.Revoked {
			out += " (revoked)"
		}
		out += "\n"
		shown++
		return false
	})
	if recordCount > shown {
		out += "\nShowing the latest " + strconv.Itoa(shown) + " records.\n"
	}
	return out
}

func renderRecord(id uint64) string {
	rec, ok := GetWork(id)
	if !ok {
		return "# ProofGo\n\nWork record not found.\n"
	}

	out := "# ProofGo Work #" + strconv.FormatUint(rec.ID, 10) + "\n\n"
	if rec.Revoked {
		out += "**Status:** revoked\n\n"
		if rec.RevokedReason != "" {
			out += "**Revocation reason:** " + sanitize.InlineText(rec.RevokedReason) + "\n\n"
		}
	} else {
		out += "**Status:** active\n\n"
	}

	out += "## Work\n\n"
	out += "- Creator: `" + rec.Creator.String() + "`\n"
	if rec.CreatorPkgPath != "" {
		out += "- Creator realm: `" + rec.CreatorPkgPath + "`\n"
	}
	out += "- Artifact: " + markdownLink(rec.ArtifactURI, rec.ArtifactURI) + "\n"
	out += "- Artifact hash: `" + rec.ArtifactHash + "`\n"
	out += "- Artifact hash algorithm: `" + sanitize.InlineText(rec.ArtifactHashAlgorithm) + "`\n"
	out += "- Artifact type: `" + sanitize.InlineText(rec.ArtifactType) + "`\n"
	claimCount := ArtifactClaimCount(rec.ArtifactHash)
	out += "- Claims for this artifact: **" + strconv.Itoa(claimCount) + "**\n"
	if claimCount > 1 {
		out += "- Note: multiple creators have made claims about this artifact; evaluate each claim and its attestations independently.\n"
	}
	if rec.EvidenceURI != "" {
		out += "- Evidence: " + markdownLink(rec.EvidenceURI, rec.EvidenceURI) + "\n"
	}
	if rec.EvidenceHash != "" {
		out += "- Evidence hash: `" + rec.EvidenceHash + "`\n"
	}
	if rec.EvidenceMirrorURIs != "" {
		out += "- Evidence mirrors: " + sanitize.InlineText(rec.EvidenceMirrorURIs) + "\n"
	}
	if rec.Summary != "" {
		out += "- Summary: " + sanitize.InlineText(rec.Summary) + "\n"
	}
	out += "- Created: " + formatUnix(rec.CreatedAt) + " at height " + strconv.FormatInt(rec.CreatedHeight, 10) + "\n"
	out += "- Approvals: **" + strconv.Itoa(rec.ApprovalCount) + "**\n"
	out += "- Rejections: **" + strconv.Itoa(rec.RejectionCount) + "**\n"
	out += "- Trust note: approval counts are unweighted public attestations, not independent verifier consensus.\n\n"

	out += "## Attestations\n\n"
	if rec.ApprovalCount+rec.RejectionCount == 0 {
		out += "No attestations yet.\n"
		return out
	}

	prefix := recordKey(rec.ID) + ":"
	end := recordKey(rec.ID) + ";"
	shown := 0
	attestations.Iterate(prefix, end, func(_ string, value any) bool {
		att := value.(*Attestation)
		verdict := "rejected"
		if att.Approved {
			verdict = "approved"
		}
		out += "### " + verdict + " by `" + att.Verifier.String() + "`\n\n"
		if att.VerifierPkgPath != "" {
			out += "- Verifier realm: `" + att.VerifierPkgPath + "`\n"
		}
		out += "- Evidence: " + markdownLink(att.EvidenceURI, att.EvidenceURI) + "\n"
		out += "- Evidence hash: `" + att.EvidenceHash + "`\n"
		if att.Note != "" {
			out += "- Note: " + sanitize.InlineText(att.Note) + "\n"
		}
		out += "- Updated: " + formatUnix(att.UpdatedAt) + " at height " + strconv.FormatInt(att.UpdatedHeight, 10) + "\n\n"
		shown++
		return shown >= 20
	})
	if rec.ApprovalCount+rec.RejectionCount > shown {
		out += "Showing the first " + strconv.Itoa(shown) + " attestations.\n"
	}
	return out
}

func renderNotFound(path string) string {
	return "# ProofGo\n\nUnknown record path: " + sanitize.InlineCode(path) + "\n"
}

func markdownLink(label, rawURL string) string {
	safeLabel := sanitize.InlineText(label)
	safeURL := sanitize.URL(rawURL)
	if safeURL == "" {
		return safeLabel
	}
	return "[" + safeLabel + "](" + safeURL + ")"
}

func formatUnix(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}
