package notes

import (
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/g15fy6ukj6ywd5vgam05gcq94w7jw8az3lujsvvh/foresight/pagediff/v0"
)

// self is this realm's gnoweb path. A Render has no cur realm, so the path
// cannot be derived at runtime; it is pinned to the module path in
// gnomod.toml by internal/report's path test. If you deploy under another
// path (for example gno.land/r/<your-address>/foresight/notes/v1), change
// this constant and gnomod.toml together.
const self = "/r/g15fy6ukj6ywd5vgam05gcq94w7jw8az3lujsvvh/foresight/notes/v1"

const (
	homeLimit        = 30
	maxDAOScan       = 1000 // highest GovDAO proposal id probed when listing live proposals
	maxLiveRows      = 20  // live GovDAO rows shown on the home page
	diffContextLines = 2
	maxDiffRender    = 4     // max distinct publishers whose page diffs render on proposal/<id>
	maxComparePairs  = 6     // max disagreeing publisher pairs shown on compare/<id>
	maxCompareBytes  = 16000 // cap on secondary page-diff comparison text passed to pagediff
)

// Render serves:
//
//	""                  recent notes
//	"proposal/<id>"     latest note per publisher, agreement, and on-chain page diffs
//	"compare/<id>"      on-chain diff between disagreeing publishers' notes
//	"note/<id>"         latest version of one publisher's note (with on-chain page diffs)
//	"note/<id>/<n>"     one exact version, kept forever
//	"posters"           who may publish
func Render(path string) string {
	path = strings.TrimSuffix(path, "/")
	switch {
	case path == "":
		return home()
	case path == "posters":
		return postersPage()
	case strings.HasPrefix(path, "proposal/"):
		if id, ok := parseID(strings.TrimPrefix(path, "proposal/")); ok {
			return proposalPage(int64(id))
		}
	case strings.HasPrefix(path, "compare/"):
		if id, ok := parseID(strings.TrimPrefix(path, "compare/")); ok {
			return comparePage(int64(id))
		}
	case strings.HasPrefix(path, "note/"):
		rest := strings.TrimPrefix(path, "note/")
		idPart, verPart, hasVer := strings.Cut(rest, "/")
		if hasVer && strings.Contains(verPart, "/") {
			break
		}
		id, ok := parseID(idPart)
		if !ok || id <= 0 {
			break
		}
		ver := 0
		if hasVer {
			if ver, ok = parseID(verPart); !ok || ver <= 0 {
				break
			}
		}
		if n, ok := Get(id, ver); ok {
			return notePage(n)
		}
		if hasVer {
			return notFound("Note #" + idPart + " has no version " + verPart + ".")
		}
		return notFound("There is no note #" + idPart + ".")
	}
	return notFound("Unknown page.")
}

func home() string {
	var b strings.Builder
	b.WriteString("# Foresight notes\n\n")
	b.WriteString("What a GovDAO proposal would do if it executed now, simulated on a copy of the chain before anyone votes. " +
		"Every note is pinned to a fork and a height, so anyone can re-run the same preview and compare digests; " +
		"changed realm pages are diffed on chain with `pagediff`.\n\n")
	b.WriteString("Admin: `" + Admin().String() + "` · Posters: " + strconv.Itoa(PosterCount()) +
		" ([allowlist](" + self + ":posters)) · Proposals: " + strconv.Itoa(ProposalCount()) +
		" · Note versions: " + strconv.Itoa(NoteCount()) + "\n\n")
	if live := liveProposals(); len(live) > 0 {
		writeLiveProposals(&b, live)
	}
	if len(recent) == 0 {
		b.WriteString("_No notes yet._\n\n")
		b.WriteString("Run Foresight on a proposal, then `Publish` it: the realm keeps every version.\n")
		return b.String()
	}
	b.WriteString("## Recent versions\n\n")
	b.WriteString("| Proposal | Verdict | Flags | Sim height | Publisher | Note |\n|---|---|---|---|---|---|\n")
	shown := 0
	for i := len(recent) - 1; i >= 0 && shown < homeLimit; i-- {
		n, ok := Get(recent[i].ID, recent[i].Version)
		if !ok {
			continue
		}
		shown++
		pid := strconv.FormatInt(n.Proposal, 10)
		b.WriteString("| [#" + pid + " " + esc(n.Title) + "](" + self + ":proposal/" + pid + ") | " +
			badge(n.Verdict) + " | " + strconv.Itoa(len(n.Flags)) + " | " +
			strconv.FormatInt(n.SimHeight, 10) + " | " + addrLink(n.Publisher) + " | " +
			noteLink(n) + " |\n")
	}
	b.WriteString("\nEach row is one publisher's version. The proposal page shows the latest note from each publisher, whether they agree, and the on-chain page diffs.\n")
	return b.String()
}

type liveRow struct {
	ID   int64
	Prop DAOProposal
}

// liveProposals probes from #0; two misses in a row end the scan.
func liveProposals() []liveRow {
	var out []liveRow
	misses := 0
	for id := int64(0); id < maxDAOScan; id++ {
		p := lookupDAOProposal(id)
		if !p.Exists {
			misses++
			if misses >= 2 {
				break
			}
			continue
		}
		misses = 0
		out = append(out, liveRow{ID: id, Prop: p})
	}
	return out
}

func writeLiveProposals(b *strings.Builder, live []liveRow) {
	b.WriteString("## Live GovDAO proposals\n\n")
	b.WriteString("Live on `gno.land/r/gov/dao` now, newest first. Each row links to this realm's page.\n\n")
	b.WriteString("| Proposal | Executor | Audit | Flags | Verifiers |\n|---|---|---|---|---|\n")
	shown := 0
	for i := len(live) - 1; i >= 0 && shown < maxLiveRows; i-- {
		shown++
		row := live[i]
		pid := strconv.FormatInt(row.ID, 10)
		label := "#" + pid
		if t := strings.TrimSpace(row.Prop.Title); t != "" {
			label += " " + esc(t)
		}
		exec := "—"
		if e := strings.TrimSpace(row.Prop.ExecutorRealm); e != "" {
			exec = "`" + esc(strings.TrimPrefix(e, "gno.land/r/")) + "`"
		}
		audit, flags, verifiers := auditCells(row.ID, row.Prop)
		b.WriteString("| [" + label + "](" + self + ":proposal/" + pid + ") | " + exec + " | " + audit + " | " +
			flags + " | " + verifiers + " |\n")
	}
	b.WriteString("\n")
	if len(live) > maxLiveRows {
		b.WriteString("_Showing the newest " + strconv.Itoa(maxLiveRows) + " of " + strconv.Itoa(len(live)) + " live proposals._\n\n")
	}
}

// auditCells summarises a live proposal: audit verdict, on-chain risk plus
// flag count, and attesters matching the newest digest.
func auditCells(id int64, live DAOProposal) (audit, flags, verifiers string) {
	audit, flags, verifiers = "_not audited_", "—", "—"
	risk := ""
	if sev, _ := onchainExecutorRisk(live.ExecutorRealm); sev != "" {
		risk = riskBadge(sev)
	}
	latest := ForProposal(id)
	if len(latest) == 0 {
		if risk != "" {
			flags = risk
		}
		return audit, flags, verifiers
	}
	n, results := Agreement(id)
	if results > 1 {
		audit = "⚠️ " + strconv.Itoa(n) + " notes, " + strconv.Itoa(results) + " results"
	} else {
		audit = badge(latest[0].Verdict)
	}
	flags = strconv.Itoa(len(latest[0].Flags)) + " note"
	if risk != "" {
		flags = risk + " · " + flags
	}
	if p, ok := primaryNote(latest); ok {
		verifiers = strconv.Itoa(AttestationCount(id, p.Digest)) + "/" + strconv.Itoa(AttesterCount(id))
	}
	return audit, flags, verifiers
}

func proposalPage(id int64) string {
	live := lookupDAOProposal(id)
	if !proposalSeen[id] && !live.Exists {
		return notFound("No notes for proposal #" + strconv.FormatInt(id, 10) + " yet.")
	}
	latest := ForProposal(id)
	notes, results := Agreement(id)
	pid := strconv.FormatInt(id, 10)
	var b strings.Builder
	b.WriteString(allNotesLink())
	if live.Exists {
		b.WriteString(" · [View on GovDAO](/r/gov/dao:" + pid + ")")
	}
	b.WriteString("\n\n")
	b.WriteString("# Proposal #" + pid + "\n\n")
	title := live.Title
	if len(latest) > 0 {
		title = latest[0].Title
	}
	if t := strings.TrimSpace(title); t != "" {
		b.WriteString("**" + esc(t) + "**\n\n")
	}
	if len(latest) == 0 {
		b.WriteString("_No Foresight note has audited this proposal yet._\n\n")
	} else if results == 1 {
		if notes == 1 {
			b.WriteString("1 publisher, 1 result so far: nothing to compare it with yet.\n\n")
		} else {
			b.WriteString(strconv.Itoa(notes) + " publishers, latest notes agree (1 distinct result).\n\n")
		}
	} else {
		b.WriteString(strconv.Itoa(notes) + " publishers, " + strconv.Itoa(results) +
			" different results: re-run before trusting any of them. " +
			"[Compare publishers](" + self + ":compare/" + pid + ").\n\n")
	}
	if live.Exists {
		writeOnchainMeta(&b, id, live)
	}
	writeRedFlags(&b, live, latest)
	writeFailureSummary(&b, latest)
	if len(latest) > 0 {
		b.WriteString("| Publisher | Verdict | Flags | Sim height | Fork | Latest | History |\n|---|---|---|---|---|---|---|\n")
		for _, n := range latest {
			b.WriteString("| " + addrLink(n.Publisher) + " | " + badge(n.Verdict) + " | " + strconv.Itoa(len(n.Flags)) +
				" | " + strconv.FormatInt(n.SimHeight, 10) + " | `" + short(n.ForkDigest) + "` | " +
				noteLink(n) + " | " + history(n) + " |\n")
		}
		b.WriteString("\n")
	}
	writeAttestations(&b, id, latest)
	b.WriteString("## Page diffs (computed on chain)\n\n")
	if len(latest) == 0 {
		b.WriteString("_No note yet, so no page diffs to compute._\n\n")
	} else if results == 1 {
		n := latest[0]
		if len(n.Pages) == 0 {
			b.WriteString("_No realm page changes recorded in the latest note._\n\n")
		} else {
			b.WriteString("Computed on chain with `pagediff` from " + noteLink(n) + " (" + shortAddr(n.Publisher) + ").\n\n")
			b.WriteString(renderPageDiffs(n.Pages))
		}
	} else if len(latest) > 0 {
		b.WriteString("Publishers disagree — showing on-chain page diffs for each distinct result. " +
			"[Compare publishers side by side](" + self + ":compare/" + pid + ").\n\n")
		seenDigest := map[string]bool{}
		shown := 0
		for _, n := range latest {
			if seenDigest[n.Digest] {
				continue
			}
			seenDigest[n.Digest] = true
			if shown >= maxDiffRender {
				b.WriteString("_Showing first " + strconv.Itoa(maxDiffRender) + " distinct results; see [compare](" + self + ":compare/" + pid + ") or individual notes for the rest._\n\n")
				break
			}
			shown++
			b.WriteString("### Result `" + short(n.Digest) + "` — " + shortAddr(n.Publisher) + " (" + noteLink(n) + ")\n\n")
			if len(n.Pages) == 0 {
				b.WriteString("_No realm page changes recorded._\n\n")
			} else {
				b.WriteString(renderPageDiffs(n.Pages))
			}
		}
	}
	if live.Exists {
		writeVoteBar(&b, id)
	}
	b.WriteString("Canonical link for this page: [`" + self + ":proposal/" + pid + "`](" + self + ":proposal/" + pid + ")\n\n")
	b.WriteString("_A note is a claim about a copy of the chain. `forkDigest` identifies the base state, `digest` the report; " +
		"re-running Foresight on the same fork must reproduce the same report digest._\n")
	return b.String()
}

func writeOnchainMeta(b *strings.Builder, id int64, live DAOProposal) {
	pid := strconv.FormatInt(id, 10)
	b.WriteString("## On-chain metadata\n\n")
	if t := strings.TrimSpace(live.Title); t != "" {
		b.WriteString("- On-chain title: " + esc(t) + "\n")
	}
	b.WriteString("- Author: " + addrLink(live.Author) + "\n")
	if e := strings.TrimSpace(live.ExecutorRealm); e != "" {
		b.WriteString("- Executor creation realm: `" + esc(e) + "`")
		if sev, why := onchainExecutorRisk(e); sev != "" {
			b.WriteString(" · " + riskBadge(sev) + " " + esc(why))
		}
		b.WriteString("\n")
	}
	b.WriteString("- GovDAO proposal: [/r/gov/dao:" + pid + "](/r/gov/dao:" + pid + ")\n\n")
}

// writeRedFlags shows on-chain executor risk plus every latest note flag.
func writeRedFlags(b *strings.Builder, live DAOProposal, latest []Note) {
	b.WriteString("## Red flags\n\n")
	found := false
	if live.Exists {
		if sev, why := onchainExecutorRisk(live.ExecutorRealm); sev != "" {
			found = true
			b.WriteString("- " + riskBadge(sev) + " on-chain executor `" + esc(live.ExecutorRealm) + "`: " + esc(why) + "\n")
		}
	}
	for _, n := range latest {
		for _, f := range n.Flags {
			found = true
			b.WriteString("- " + esc(f) + " (" + noteLink(n) + ")\n")
		}
	}
	if !found {
		b.WriteString("_No red flags found: no high-risk executor realm or note flag._\n")
	}
	b.WriteString("\n")
}

// writeFailureSummary makes a failed, page-less audit obvious.
func writeFailureSummary(b *strings.Builder, latest []Note) {
	for _, n := range latest {
		if n.Verdict != Fails || len(n.Pages) != 0 {
			continue
		}
		b.WriteString("**This proposal fails and changes no realm pages.** [Read full failure note →](" +
			self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(n.Version) + ")\n\n")
		return
	}
}

// writeAttestations lists independent re-runs and the attest action.
func writeAttestations(b *strings.Builder, id int64, latest []Note) {
	if len(latest) == 0 {
		return
	}
	pid := strconv.FormatInt(id, 10)
	b.WriteString("## Independent verifications\n\n")
	primary, ok := primaryNote(latest)
	all := Attestations(id)
	if ok {
		match := AttestationCount(id, primary.Digest)
		disagree := len(all) - match
		b.WriteString("Newest note digest `" + short(primary.Digest) + "`: **" + strconv.Itoa(match) +
			"** independent attester(s) reproduce it, **" + strconv.Itoa(disagree) + "** disagree. " +
			"Attesters are counted separately from the " + strconv.Itoa(len(latest)) + " publisher(s) above.\n\n")
	}
	if len(all) == 0 {
		b.WriteString("_No independent attestations yet._\n\n")
	} else {
		b.WriteString("| Attester | Fork | Digest | Result |\n|---|---|---|---|\n")
		for _, a := range all {
			result := "❌ differs"
			if ok && a.Digest == primary.Digest {
				result = "✅ matches"
			}
			b.WriteString("| " + addrLink(a.Attester) + " | `" + short(a.ForkDigest) + "` | `" + short(a.Digest) +
				"` | " + result + " |\n")
		}
		b.WriteString("\n")
	}
	if ok {
		b.WriteString("[Attest this digest](" + self + "$help&func=Attest&proposal=" + pid +
			"&forkDigest=" + primary.ForkDigest + "&digest=" + primary.Digest + ")\n\n")
		b.WriteString("_Anyone may attest: re-run Foresight on the same fork, and post your own digest even if it disagrees._\n\n")
	}
}

// primaryNote is the newest note by posted height.
func primaryNote(latest []Note) (Note, bool) {
	if len(latest) == 0 {
		return Note{}, false
	}
	best := latest[0]
	for _, n := range latest[1:] {
		if n.PostedAt > best.PostedAt {
			best = n
		}
	}
	return best, true
}

func writeVoteBar(b *strings.Builder, id int64) {
	pid := strconv.FormatInt(id, 10)
	base := "/r/gov/dao$help&func=MustVoteOnProposalSimple&pid=" + pid + "&option="
	b.WriteString("## Vote on GovDAO\n\n")
	b.WriteString("[Vote YES](" + base + "YES) | [Vote NO](" + base + "NO) | [Vote ABSTAIN](" + base + "ABSTAIN)\n\n")
	b.WriteString("_Opens gno.land/r/gov/dao's vote function; nothing here votes for you. A note simulates a copy of the chain, not a vote recommendation._\n\n")
}

func comparePage(id int64) string {
	if !proposalSeen[id] {
		return notFound("No notes for proposal #" + strconv.FormatInt(id, 10) + " yet.")
	}
	latest := ForProposal(id)
	notes, results := Agreement(id)
	pid := strconv.FormatInt(id, 10)
	var b strings.Builder
	b.WriteString(allNotesLink() + " · [Back to proposal #" + pid + "](" + self + ":proposal/" + pid + ")\n\n")
	b.WriteString("# Compare proposal #" + pid + "\n\n")
	if len(latest) > 0 {
		b.WriteString("**" + esc(latest[0].Title) + "**\n\n")
	}
	if notes < 2 {
		b.WriteString("Only 1 publisher has posted a note for proposal #" + pid + " so far; at least 2 publishers are needed to compare.\n\n")
		b.WriteString("[Back to proposal #" + pid + "](" + self + ":proposal/" + pid + ")\n")
		return b.String()
	}
	if results == 1 {
		b.WriteString("All " + strconv.Itoa(notes) + " publishers agree (1 distinct report digest: `" + latest[0].Digest + "`).\n\n")
		writeCompareTable(&b, latest)
		b.WriteString("\n[Back to proposal #" + pid + "](" + self + ":proposal/" + pid + ")\n")
		return b.String()
	}

	b.WriteString(strconv.Itoa(notes) + " publishers, " + strconv.Itoa(results) +
		" distinct report digests. Diffs below are computed on chain with `pagediff`.\n\n")
	writeCompareTable(&b, latest)
	b.WriteString("\n")

	pairs := 0
	truncated := false
	for i := 0; i < len(latest); i++ {
		for j := i + 1; j < len(latest); j++ {
			a, c := latest[i], latest[j]
			if a.Digest == c.Digest {
				continue
			}
			if pairs >= maxComparePairs {
				truncated = true
				break
			}
			pairs++
			b.WriteString("## " + a.Publisher.String() + " (" + noteLink(a) + ", `" + short(a.Digest) + "`) vs " +
				c.Publisher.String() + " (" + noteLink(c) + ", `" + short(c.Digest) + "`)\n\n")
			if a.Verdict != c.Verdict {
				b.WriteString("- Verdict differs: " + badge(a.Verdict) + " vs " + badge(c.Verdict) + "\n")
			}
			if a.ForkDigest != c.ForkDigest {
				b.WriteString("- Fork digest differs: `" + short(a.ForkDigest) + "` vs `" + short(c.ForkDigest) + "`\n")
			}
			bodyDiff := pagediff.Diff(reportBody(a.Body), reportBody(c.Body))
			add, rem := pagediff.Counts(bodyDiff)
			bodyMD := pagediff.Markdown(bodyDiff, diffContextLines)
			if bodyMD == "" {
				b.WriteString("\n_Note bodies are identical._\n\n")
			} else {
				b.WriteString("\n### Body diff (+" + strconv.Itoa(add) + " −" + strconv.Itoa(rem) + ")\n\n")
				b.WriteString(bodyMD)
				b.WriteString("\n")
			}
			if len(a.Pages) > 0 || len(c.Pages) > 0 {
				pa := clipCompareText(renderPageDiffs(a.Pages))
				pc := clipCompareText(renderPageDiffs(c.Pages))
				pageDiff := pagediff.Diff(pa, pc)
				pAdd, pRem := pagediff.Counts(pageDiff)
				pageMD := pagediff.Markdown(pageDiff, diffContextLines)
				if pageMD != "" {
					b.WriteString("### Page diffs comparison (+" + strconv.Itoa(pAdd) + " −" + strconv.Itoa(pRem) + ")\n\n")
					b.WriteString(pageMD)
					b.WriteString("\n")
				}
			}
		}
		if truncated {
			break
		}
	}
	if truncated {
		b.WriteString("_Showing first " + strconv.Itoa(maxComparePairs) + " disagreeing pairs._\n\n")
	}
	b.WriteString("[Back to proposal #" + pid + "](" + self + ":proposal/" + pid + ")\n")
	return b.String()
}

func writeCompareTable(b *strings.Builder, latest []Note) {
	b.WriteString("| Publisher | Verdict | Flags | Sim height | Fork | Report digest | Note |\n|---|---|---|---|---|---|---|\n")
	for _, n := range latest {
		b.WriteString("| " + addrLink(n.Publisher) + " | " + badge(n.Verdict) + " | " + strconv.Itoa(len(n.Flags)) +
			" | " + strconv.FormatInt(n.SimHeight, 10) + " | `" + short(n.ForkDigest) + "` | `" +
			short(n.Digest) + "` | " + noteLink(n) + " |\n")
	}
}

func notePage(n Note) string {
	latest := Versions(n.ID)
	var b strings.Builder
	b.WriteString(allNotesLink() + "\n\n")
	b.WriteString("# Foresight note #" + strconv.Itoa(n.ID) + " v" + strconv.Itoa(n.Version) + " — " + esc(n.Title) + "\n\n")
	if n.Version < latest {
		b.WriteString("_Superseded by [v" + strconv.Itoa(latest) + "](" + self + ":note/" +
			strconv.Itoa(n.ID) + "/" + strconv.Itoa(latest) + ") (latest)._\n\n")
	} else if latest > 1 {
		b.WriteString("_Latest of " + strconv.Itoa(latest) + " versions._\n\n")
	}
	pid := strconv.FormatInt(n.Proposal, 10)
	b.WriteString("- Proposal: [#" + pid + "](" + self + ":proposal/" + pid + ")")
	if _, results := Agreement(n.Proposal); results > 1 {
		b.WriteString(" · [compare disagreeing notes](" + self + ":compare/" + pid + ")")
	}
	b.WriteString("\n")
	b.WriteString("- Verdict: " + badge(n.Verdict) + "\n")
	b.WriteString("- Simulated on: `" + esc(n.Network) + "` at height " + strconv.FormatInt(n.SimHeight, 10) + "\n")
	b.WriteString("- Fork digest: `" + n.ForkDigest + "`\n")
	b.WriteString("- Report digest: `" + n.Digest + "`\n")
	b.WriteString("- Published by: " + n.Publisher.String() + " at height " + strconv.FormatInt(n.PostedAt, 10) + "\n")
	b.WriteString("- Link: [`" + self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(n.Version) + "`](" +
		self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(n.Version) + ")\n")
	if len(n.Flags) > 0 {
		b.WriteString("- Red flags: ")
		for i, f := range n.Flags {
			if i > 0 {
				b.WriteString("; ")
			}
			b.WriteString(esc(f))
		}
		b.WriteString("\n")
	}
	b.WriteString("\n---\n\n")
	body := reportBody(n.Body)
	b.WriteString(body)
	if !strings.HasSuffix(body, "\n") {
		b.WriteString("\n")
	}
	if len(n.Pages) > 0 {
		b.WriteString("\n## Page diffs (computed on chain)\n\n")
		b.WriteString(renderPageDiffs(n.Pages))
	}
	return b.String()
}

func renderPageDiffs(pages []Page) string {
	var b strings.Builder
	for _, p := range pages {
		d := pagediff.Diff(p.Before, p.After)
		add, rem := pagediff.Counts(d)
		b.WriteString("### " + esc(p.Key) + " (" + pageKind(p) + ", +" + strconv.Itoa(add) + " −" + strconv.Itoa(rem) + ")\n\n")
		md := pagediff.Markdown(d, diffContextLines)
		if md == "" {
			b.WriteString("_No line differences._\n\n")
		} else {
			b.WriteString(md)
			b.WriteString("\n")
		}
	}
	return b.String()
}

func pageKind(p Page) string {
	switch {
	case p.Before == "":
		return "appeared"
	case p.After == "":
		return "disappeared"
	default:
		return "changed"
	}
}

func clipCompareText(s string) string {
	if len(s) <= maxCompareBytes {
		return s
	}
	cut := maxCompareBytes
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return s[:cut] + "\n… (truncated)\n"
}

// reportBody drops a leading "# Foresight: ..." heading, which repeats the
// page title. Flags still get a heading inside the report itself; the realm
// prints them once more, compactly, above it.
func reportBody(body string) string {
	if !strings.HasPrefix(body, "# Foresight: ") {
		return body
	}
	if i := strings.IndexByte(body, '\n'); i >= 0 {
		return strings.TrimLeft(body[i+1:], "\n")
	}
	return ""
}

func postersPage() string {
	var b strings.Builder
	b.WriteString(allNotesLink() + "\n\n")
	b.WriteString("# Poster allowlist\n\n")
	b.WriteString("Only the admin and these addresses may publish a note. The admin transfers the realm with `AdminTransfer` " +
		"and changes this list with `AdminAddPoster` / `AdminRemovePoster`.\n\n")
	b.WriteString("- Admin: `" + Admin().String() + "`\n")
	b.WriteString("- Posters: " + strconv.Itoa(PosterCount()) + "\n\n")
	list := Posters()
	if len(list) == 0 {
		b.WriteString("_The allowlist is empty; only the admin can publish._\n")
		return b.String()
	}
	b.WriteString("| Poster |\n|---|\n")
	for _, a := range list {
		b.WriteString("| " + a.String() + " |\n")
	}
	return b.String()
}

func notFound(why string) string {
	return "# Not found\n\n" + why + "\n\n[All notes](" + self + ")\n"
}

func noteLink(n Note) string {
	return "[v" + strconv.Itoa(n.Version) + "](" + self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(n.Version) + ")"
}

func allNotesLink() string {
	return "[← All notes](" + self + ")"
}

// shortAddr abbreviates a g1 address for table cells, e.g. g15fy6…svvh.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// addrLink renders a short address link to its user page.
func addrLink(a address) string {
	s := a.String()
	if s == "" {
		return "—"
	}
	return "[`" + shortAddr(a) + "`](/u/" + s + ")"
}

func riskBadge(severity string) string {
	switch severity {
	case RiskHigh:
		return "🔴 HIGH risk"
	case RiskMed:
		return "🟠 MED risk"
	default:
		return ""
	}
}

// history links every version of one series, oldest first.
func history(n Note) string {
	var b strings.Builder
	for v := 1; v <= Versions(n.ID); v++ {
		if v > 1 {
			b.WriteString(" ")
		}
		b.WriteString("[v" + strconv.Itoa(v) + "](" + self + ":note/" + strconv.Itoa(n.ID) + "/" + strconv.Itoa(v) + ")")
	}
	return b.String()
}

func badge(v Verdict) string {
	if v == Fails {
		return "❌ fails"
	}
	return "✅ succeeds"
}

// parseID accepts 0 so live GovDAO proposal #0 (mainnet starts there) is
// viewable; note/0 still finds no note. Negative ids and non-digits fail.
func parseID(s string) (int, bool) {
	if s == "" {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	n, err := strconv.Atoi(s)
	if err != nil {
		return 0, false
	}
	return n, true
}

// short is the first 12 hex chars of a digest, for table cells.
func short(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:12]
}

// esc keeps untrusted text from breaking headings, tables or links.
func esc(s string) string {
	r := strings.NewReplacer("|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "\n", " ", "\r", " ")
	return r.Replace(s)
}
