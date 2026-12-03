package registry

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// webPath is this realm's gnoweb path (e.g. "/r/<ns>/registry"), derived at
// deploy time so links stay correct under any namespace.
var webPath string

func init() {
	webPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

const listLimit = 50

// Render serves the public Gno Web interface. Every page is built from live
// realm state; nothing is hardcoded.
//
// Routes:
//
//	""                          overview and guild list
//	"guild/{id}"                guild, maintainers, history, records
//	"contribution/{n}"          a contribution submission
//	"attestation/{n}"           an attestation and its revocation status
//	"contributor/{address}"     a contributor's passport across guilds
//	"verify/{guild}/{address}"  a single verification check
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "" || path == "/":
		return renderHome()
	case parts[0] == "guild" && len(parts) == 2:
		return renderGuild(parts[1])
	case parts[0] == "contribution" && len(parts) == 2:
		return renderContribution(parts[1])
	case parts[0] == "attestation" && len(parts) == 2:
		return renderAttestation(parts[1])
	case parts[0] == "contributor" && len(parts) == 2:
		return renderContributor(parts[1])
	case parts[0] == "verify" && len(parts) == 3:
		return renderVerify(parts[1], parts[2])
	}
	return "# Not found\n\nUnknown page. [Back to Guildmark](" + webPath + ")\n"
}

func renderHome() string {
	var b strings.Builder
	gc, cc, ac, rc := Totals()
	b.WriteString("# Guildmark\n\n")
	b.WriteString("Portable, on-chain contribution attestations for open-source communities.\n\n")
	b.WriteString("Guild maintainers review contribution claims (repository, pull request, merge commit) ")
	b.WriteString("and issue attestations. Attestations are append-only; revocations are separate append-only ")
	b.WriteString("records. Any realm can read the current status through `IsVerified` and `GetAttestation`.\n\n")
	b.WriteString("> **Trust model.** Maintainers are the trust anchor. An attestation records that a guild maintainer ")
	b.WriteString("vouched for a contribution; it does not prove code quality, and a wallet address is not proof of a unique human. ")
	b.WriteString("Repository details are evidence supplied by the contributor, not certified by Guildmark.\n\n")
	b.WriteString("| Guilds | Contributions | Attestations | Revocations |\n|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(gc) + " | " + strconv.Itoa(cc) + " | " + strconv.Itoa(ac) + " | " + strconv.Itoa(rc) + " |\n\n")

	b.WriteString("## Guilds\n\n")
	if guilds.Size() == 0 {
		b.WriteString("_No guilds yet._\n\n")
	} else {
		b.WriteString("| Guild | Name | Owner | Maintainers | Attestations |\n|---|---|---|---|---|\n")
		n := 0
		guilds.Iterate("", "", func(_ string, v any) bool {
			g := v.(*guild)
			b.WriteString("| " + guildLink(g.id) + " | " + esc(g.name) + " | " + addrLink(g.owner) +
				" | " + strconv.Itoa(g.maintainers.Size()) + " | " + strconv.Itoa(g.attests.Size()) + " |\n")
			n++
			return n >= listLimit
		})
		b.WriteString("\n")
	}

	b.WriteString("## Recent attestations\n\n")
	writeAttestationTable(&b, attestations, listLimit, true)

	b.WriteString("## Use it\n\n")
	b.WriteString("- Create a guild: `CreateGuild(id, name, description)`\n")
	b.WriteString("- Authorize a maintainer (owner): `AddMaintainer(guildID, address)`\n")
	b.WriteString("- Submit a contribution: `SubmitContribution(guildID, repo, repoURL, prNumber, mergeCommit)`\n")
	b.WriteString("- Attest (maintainer): `Attest(contributionID, note)`; revoke: `Revoke(attestationID, reason)`\n")
	b.WriteString("- Look up: `" + webPath + ":contributor/<address>` or `" + webPath + ":verify/<guild>/<address>`\n")
	return b.String()
}

func renderGuild(id string) string {
	g, ok := guilds.Get(id).(*guild)
	if !ok {
		return "# Guild not found\n\nNo guild with id `" + esc(id) + "`. [Back](" + webPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# " + esc(g.name) + "\n\n")
	b.WriteString("[Guildmark](" + webPath + ") / guild `" + g.id + "`\n\n")
	if g.description != "" {
		b.WriteString(escLine(g.description) + "\n\n")
	}
	b.WriteString("- **Owner:** " + addrLink(g.owner) + "\n")
	b.WriteString("- **Created:** " + fmtTime(g.createdAt) + " (block " + strconv.FormatInt(g.createdH, 10) + ") by " + addrLink(g.createdBy) + "\n")
	b.WriteString("- **Contributions:** " + strconv.Itoa(g.contributions.Size()) + " · **Attestations:** " + strconv.Itoa(g.attests.Size()) + "\n\n")

	b.WriteString("## Current maintainers\n\n")
	if g.maintainers.Size() == 0 {
		b.WriteString("_None. The owner must call `AddMaintainer` before contributions can be attested._\n\n")
	} else {
		b.WriteString("| Maintainer | Added by | Added |\n|---|---|---|\n")
		g.maintainers.Iterate("", "", func(_ string, v any) bool {
			m := v.(*maintainer)
			b.WriteString("| " + addrLink(m.addr) + " | " + addrLink(m.addedBy) + " | " + fmtTime(m.addedAt) + " |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Attestations\n\n")
	writeAttestationTable(&b, g.attests, listLimit, false)

	b.WriteString("## Contributions\n\n")
	keys := keysDesc(g.contributions, listLimit)
	if len(keys) == 0 {
		b.WriteString("_No contributions submitted yet._\n\n")
	} else {
		b.WriteString("| # | Contributor | Pull request | Status |\n|---|---|---|---|\n")
		for _, k := range keys {
			c := contributions.Get(k).(*contribution)
			b.WriteString("| " + contributionLink(c.id) + " | " + addrLink(c.contributor) + " | " + prRef(c.repo, c.repoURL, c.prNumber) + " | " + c.status + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Membership history (append-only)\n\n")
	b.WriteString("| Block | Time | Event | Subject | By |\n|---|---|---|---|---|\n")
	start := 0
	if len(g.events) > listLimit {
		start = len(g.events) - listLimit
	}
	for i := len(g.events) - 1; i >= start; i-- {
		e := g.events[i]
		b.WriteString("| " + strconv.FormatInt(e.height, 10) + " | " + fmtTime(e.at) + " | " + e.action + " | " + addrLink(e.subject) + " | " + addrLink(e.actor) + " |\n")
	}
	return b.String()
}

func renderContribution(idStr string) string {
	id, err := strconv.Atoi(idStr)
	c, ok := contributions.Get(padID(id)).(*contribution)
	if err != nil || !ok {
		return "# Contribution not found\n\n[Back](" + webPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Contribution #" + strconv.Itoa(c.id) + "\n\n")
	b.WriteString("[Guildmark](" + webPath + ") / " + guildLink(c.guildID) + "\n\n")
	b.WriteString("- **Status:** " + c.status + "\n")
	b.WriteString("- **Contributor:** " + addrLink(c.contributor) + "\n")
	b.WriteString("- **Repository:** " + repoRef(c.repo, c.repoURL) + "\n")
	b.WriteString("- **Pull request:** " + prRef(c.repo, c.repoURL, c.prNumber) + "\n")
	b.WriteString("- **Merge commit:** `" + c.mergeCommit + "`\n")
	b.WriteString("- **Submitted:** " + fmtTime(c.submittedAt) + " (block " + strconv.FormatInt(c.submittedH, 10) + ")\n")
	switch c.status {
	case ContributionAttested:
		b.WriteString("- **Attested by:** " + addrLink(c.reviewedBy) + " → " + attestationLink(c.attestationID) +
			" (current status: **" + AttestationStatus(c.attestationID) + "**)\n")
	case ContributionRejected:
		b.WriteString("- **Rejected by:** " + addrLink(c.reviewedBy) + " at " + fmtTime(c.reviewedAt) + ": " + esc(c.rejectReason) + "\n")
	default:
		b.WriteString("- **Awaiting review** by a maintainer of " + guildLink(c.guildID) + ".\n")
	}
	b.WriteString("\n_The repository, PR number and merge commit were submitted by the contributor as evidence. They are not independently certified by Guildmark._\n")
	return b.String()
}

func renderAttestation(idStr string) string {
	id, err := strconv.Atoi(idStr)
	v, ok := GetAttestation(id)
	if err != nil || !ok {
		return "# Attestation not found\n\n[Back](" + webPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Attestation #" + strconv.Itoa(v.ID) + "\n\n")
	b.WriteString("[Guildmark](" + webPath + ") / " + guildLink(v.GuildID) + "\n\n")
	if v.Revoked {
		b.WriteString("**Current status: REVOKED** — this attestation no longer counts as verified.\n\n")
	} else {
		b.WriteString("**Current status: VALID**\n\n")
	}
	b.WriteString("## Original attestation (preserved unchanged)\n\n")
	b.WriteString("- **Contributor:** " + addrLink(v.Contributor) + "\n")
	b.WriteString("- **Issued by maintainer:** " + addrLink(v.Issuer) + "\n")
	b.WriteString("- **Guild:** " + guildLink(v.GuildID) + "\n")
	b.WriteString("- **Repository:** " + repoRef(v.Repo, v.RepoURL) + "\n")
	b.WriteString("- **Pull request:** " + prRef(v.Repo, v.RepoURL, v.PRNumber) + "\n")
	b.WriteString("- **Merge commit:** `" + v.MergeCommit + "`\n")
	b.WriteString("- **Contribution record:** " + contributionLink(v.ContributionID) + "\n")
	b.WriteString("- **Issued:** " + fmtUnix(v.IssuedAtUnix) + " (block " + strconv.FormatInt(v.IssuedHeight, 10) + ")\n")
	if v.Note != "" {
		b.WriteString("- **Maintainer note:** " + esc(v.Note) + "\n")
	}
	if v.Revoked {
		b.WriteString("\n## Revocation record #" + strconv.Itoa(v.RevocationID) + "\n\n")
		b.WriteString("- **Revoked by maintainer:** " + addrLink(v.RevokedBy) + "\n")
		b.WriteString("- **Revoked:** " + fmtUnix(v.RevokedAtUnix) + " (block " + strconv.FormatInt(v.RevokedHeight, 10) + ")\n")
		b.WriteString("- **Reason:** " + esc(v.RevocationReason) + "\n")
	}
	b.WriteString("\n_Consumers: `GetAttestation(" + strconv.Itoa(v.ID) + ")` returns this record with its current `Status`._\n")
	return b.String()
}

func renderContributor(addrStr string) string {
	addr := address(addrStr)
	if !addr.IsValid() {
		return "# Invalid address\n\n[Back](" + webPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Contributor passport\n\n")
	b.WriteString("[Guildmark](" + webPath + ") / `" + addr.String() + "`\n\n")
	found := false
	guilds.Iterate("", "", func(_ string, v any) bool {
		g := v.(*guild)
		ids := AttestationIDsOf(g.id, addr)
		if len(ids) == 0 {
			return false
		}
		found = true
		status := "not currently verified (all attestations revoked)"
		if IsVerified(g.id, addr) {
			status = "**verified**"
		}
		b.WriteString("## " + guildLink(g.id) + " — " + status + "\n\n")
		b.WriteString("| Attestation | Pull request | Issuer | Issued | Status |\n|---|---|---|---|---|\n")
		for _, id := range ids {
			a := attestations.Get(padID(id)).(*attestation)
			b.WriteString("| " + attestationLink(a.id) + " | " + prRef(a.repo, a.repoURL, a.prNumber) + " | " + addrLink(a.issuer) +
				" | " + fmtTime(a.issuedAt) + " | " + AttestationStatus(a.id) + " |\n")
		}
		b.WriteString("\n")
		return false
	})
	if !found {
		b.WriteString("_No attestations recorded for this address._\n")
	}
	return b.String()
}

func renderVerify(guildID, addrStr string) string {
	addr := address(addrStr)
	var b strings.Builder
	b.WriteString("# Verification check\n\n")
	b.WriteString("- **Guild:** " + guildLink(guildID) + "\n")
	b.WriteString("- **Contributor:** `" + esc(addrStr) + "`\n\n")
	if !guilds.Has(guildID) || !addr.IsValid() {
		b.WriteString("**Result: NOT VERIFIED** (unknown guild or invalid address)\n")
		return b.String()
	}
	ids := ValidAttestationIDs(guildID, addr)
	if len(ids) == 0 {
		b.WriteString("**Result: NOT VERIFIED**\n")
	} else {
		b.WriteString("**Result: VERIFIED** by " + strconv.Itoa(len(ids)) + " valid attestation(s):")
		for _, id := range ids {
			b.WriteString(" " + attestationLink(id))
		}
		b.WriteString("\n")
	}
	all := AttestationIDsOf(guildID, addr)
	if revoked := len(all) - len(ids); revoked > 0 {
		b.WriteString("\n" + strconv.Itoa(revoked) + " revoked attestation(s) remain on record and do not count. See " + contributorLink(addr) + ".\n")
	}
	return b.String()
}

func writeAttestationTable(b *strings.Builder, index *avl.Tree, limit int, showGuild bool) {
	keys := keysDesc(index, limit)
	if len(keys) == 0 {
		b.WriteString("_No attestations yet._\n\n")
		return
	}
	if showGuild {
		b.WriteString("| # | Guild | Contributor | Pull request | Issuer | Status |\n|---|---|---|---|---|---|\n")
	} else {
		b.WriteString("| # | Contributor | Pull request | Issuer | Status |\n|---|---|---|---|---|\n")
	}
	for _, k := range keys {
		a := attestations.Get(k).(*attestation)
		row := "| " + attestationLink(a.id) + " | "
		if showGuild {
			row += guildLink(a.guildID) + " | "
		}
		b.WriteString(row + addrLink(a.contributor) + " | " + prRef(a.repo, a.repoURL, a.prNumber) + " | " +
			addrLink(a.issuer) + " | " + AttestationStatus(a.id) + " |\n")
	}
	b.WriteString("\n")
}

// ---------------------------------------------------------------------------
// Formatting helpers. All user-controlled text goes through esc(); IDs,
// addresses, repos and URLs are already restricted by validation.

func guildLink(id string) string {
	return "[" + esc(id) + "](" + webPath + ":guild/" + id + ")"
}

func contributionLink(id int) string {
	return "[#" + strconv.Itoa(id) + "](" + webPath + ":contribution/" + strconv.Itoa(id) + ")"
}

func attestationLink(id int) string {
	return "[#" + strconv.Itoa(id) + "](" + webPath + ":attestation/" + strconv.Itoa(id) + ")"
}

func contributorLink(a address) string {
	return "[passport](" + webPath + ":contributor/" + a.String() + ")"
}

func addrLink(a address) string {
	if a == "" {
		return "—"
	}
	s := a.String()
	short := s
	if len(s) > 14 {
		short = s[:8] + "…" + s[len(s)-4:]
	}
	return "[`" + short + "`](" + webPath + ":contributor/" + s + ")"
}

func repoRef(repo, url string) string {
	if url == "" {
		return "`" + repo + "`"
	}
	return "[" + esc(repo) + "](" + url + ")"
}

func prRef(repo, url string, pr int) string {
	label := esc(repo) + "#" + strconv.Itoa(pr)
	if url == "" {
		return label
	}
	return "[" + label + "](" + strings.TrimSuffix(url, "/") + "/pull/" + strconv.Itoa(pr) + ")"
}

func fmtTime(t time.Time) string {
	return t.UTC().Format("2006-01-02 15:04 UTC")
}

func fmtUnix(sec int64) string {
	return fmtTime(time.Unix(sec, 0))
}

// esc escapes Markdown/HTML-significant characters in free text. Inputs are
// single-line (validated) and always rendered mid-line, so line-start-only
// syntax (#, -, +) needs no escaping.
func esc(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '|', '>', '~':
			b.WriteRune('\\')
			b.WriteRune(r)
		case '<':
			b.WriteString("&lt;")
		case '&':
			b.WriteString("&amp;")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// escLine is esc for text placed at the start of a line: it also neutralizes
// a leading block-level marker (heading, list, quote, rule).
func escLine(s string) string {
	out := esc(s)
	if len(out) > 0 && strings.IndexByte("#-+=", out[0]) >= 0 {
		return "\\" + out
	}
	return out
}
