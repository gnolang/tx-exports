package suiteseal

import (
	"net/url"
	"strconv"
	"strings"
	"time"
)

const (
	MaxRenderRows     = 50
	HomeRows          = 10
	CheckCommandStart = "python3 tool/suiteseal.py check --pkgpath "
)

var markdownEscaper = strings.NewReplacer(
	"\\", "\\\\",
	"`", "\\`",
	"*", "\\*",
	"_", "\\_",
	"[", "\\[",
	"]", "\\]",
	"(", "\\(",
	")", "\\)",
	"<", "&lt;",
	">", "&gt;",
	"|", "\\|",
	"#", "\\#",
	"!", "\\!",
	"~", "\\~",
	"$", "\\$",
	"\r", " ",
	"\n", " ",
	"\t", " ",
)

// Render serves the gnoweb pages and their JSON twins.
//
//	""               registry home
//	"seals"          every seal, newest first
//	"requests"       packages waiting for verification
//	"verifiers"      everyone who sealed, confirmed or disputed
//	"seal/<id>"      one seal
//	"pkg/<pkgpath>"  one package
//	"json", "json/requests", "json/seal/<id>", "json/pkg/<pkgpath>"
func Render(path string) string {
	route := path
	if index := strings.Index(route, "?"); index >= 0 {
		route = route[:index]
	}
	switch {
	case route == "":
		return renderHome()
	case route == "seals":
		return renderSeals()
	case route == "requests":
		return renderRequests()
	case route == "verifiers":
		return renderVerifiers()
	case strings.HasPrefix(route, "seal/"):
		return renderSeal(strings.TrimPrefix(route, "seal/"))
	case strings.HasPrefix(route, "pkg/"):
		return renderPackage(strings.TrimPrefix(route, "pkg/"))
	case route == "json":
		return renderSummaryJSON()
	case route == "json/requests":
		return renderRequestsJSON()
	case strings.HasPrefix(route, "json/seal/"):
		return renderSealJSON(strings.TrimPrefix(route, "json/seal/"))
	case strings.HasPrefix(route, "json/pkg/"):
		return renderPackageJSON(strings.TrimPrefix(route, "json/pkg/"))
	default:
		return renderNotFound(route)
	}
}

func renderHome() string {
	var out strings.Builder
	out.WriteString("# SuiteSeal\n\n")
	out.WriteString("**Verified test seals for Gno.land packages.**\n\n")
	out.WriteString("Anyone can download a deployed package straight from the chain, re-run its tests against ")
	out.WriteString("that exact code, and seal the result here. Other people repeat the check and confirm the seal, ")
	out.WriteString("or dispute it. Realms can import this registry and refuse to depend on code nobody has verified.\n\n")
	writeHeroButtons(&out)

	out.WriteString("| Packages sealed | Seals | Confirmations | Disputes | Open requests |\n")
	out.WriteString("| :-: | :-: | :-: | :-: | :-: |\n")
	out.WriteString("| **" + strconv.Itoa(packages.Size()) + "** | **" + strconv.Itoa(seals.Size()) + "** | **")
	out.WriteString(strconv.Itoa(confirmationCount) + "** | **" + strconv.Itoa(disputeCount) + "** | **")
	out.WriteString(strconv.Itoa(requests.Size()) + "** |\n\n")

	out.WriteString("## How it works\n\n")
	out.WriteString("1. **Fetch.** The checker downloads every file of the package from the chain: the same files the VM runs, test files included.\n")
	out.WriteString("2. **Test.** It runs `gno test` on that copy and digests the source into one sha256 hash.\n")
	out.WriteString("3. **Seal.** The first verifier records a seal. Everyone else re-runs the check and confirms it, or disputes it.\n\n")
	out.WriteString("```\n" + CheckCommandStart + "gno.land/p/nt/avl/v0\n```\n\n")

	out.WriteString("## Recently sealed\n\n")
	writeSealTable(&out, latestSeals(HomeRows))
	if seals.Size() > HomeRows {
		out.WriteString("\n[All " + strconv.Itoa(seals.Size()) + " seals](" + pageLink("seals") + ")\n")
	}

	out.WriteString("\n## Waiting for verification\n\n")
	writeRequestTable(&out, HomeRows)
	if requests.Size() > HomeRows {
		out.WriteString("\n[All " + strconv.Itoa(requests.Size()) + " requests](" + pageLink("requests") + ")\n")
	}

	out.WriteString("\n## Top verifiers\n\n")
	writeVerifierTable(&out, HomeRows)
	if verifiers.Size() > HomeRows {
		out.WriteString("\n[All " + strconv.Itoa(verifiers.Size()) + " verifiers](" + pageLink("verifiers") + ")\n")
	}

	out.WriteString("\n## Gate your realm on verified code\n\n")
	out.WriteString("```go\nimport suiteseal \"" + realmPath + "\"\n\n")
	out.WriteString("func init() {\n\tif !suiteseal.IsConfirmed(\"gno.land/p/nt/avl/v0\", 1) {\n")
	out.WriteString("\t\tpanic(\"avl is not independently verified\")\n\t}\n}\n```\n\n")
	out.WriteString("`Status`, `IsSealed`, `IsConfirmed`, `BestSeal` and `GetSeal` are plain read functions, ")
	out.WriteString("so any realm can call them without a transaction.\n\n")

	out.WriteString("## Data\n\n")
	out.WriteString("[Summary JSON](" + pageLink("json") + ") · [Requests JSON](" + pageLink("json/requests") + ") · ")
	out.WriteString("`" + realmPath + ":json/pkg/<pkgpath>` · `" + realmPath + ":json/seal/<id>`\n")
	return out.String()
}

func writeHeroButtons(out *strings.Builder) {
	if homepage != "" {
		out.WriteString("<gno-button href=\"" + homepage + "\" label=\"Check a package\" />\n")
	}
	out.WriteString("<gno-button href=\"" + txLink("Request") + "\" label=\"Request a seal\" variant=\"outline\" />\n")
	out.WriteString("<gno-button href=\"" + pageLink("requests") + "\" label=\"Verify a request\" variant=\"outline\" />\n\n")
}

func renderSeals() string {
	var out strings.Builder
	out.WriteString("# All seals\n\n")
	out.WriteString("[Back to SuiteSeal](" + homeLink() + ")\n\n")
	writeSealTable(&out, latestSeals(MaxRenderRows))
	if seals.Size() > MaxRenderRows {
		out.WriteString("\nShowing the newest " + strconv.Itoa(MaxRenderRows) + " of " + strconv.Itoa(seals.Size()) + ".\n")
	}
	return out.String()
}

func renderRequests() string {
	var out strings.Builder
	out.WriteString("# Waiting for verification\n\n")
	out.WriteString("[Back to SuiteSeal](" + homeLink() + ")\n\n")
	out.WriteString("These packages were requested by people who depend on them. A request closes once the ")
	out.WriteString("package has a confirmed seal. Pick one, run the check, and seal or confirm it.\n\n")
	writeRequestTable(&out, MaxRenderRows)
	out.WriteString("\n<gno-button href=\"" + txLink("Request") + "\" label=\"Request a seal\" />\n")
	return out.String()
}

func renderVerifiers() string {
	var out strings.Builder
	out.WriteString("# Verifiers\n\n")
	out.WriteString("[Back to SuiteSeal](" + homeLink() + ")\n\n")
	writeVerifierTable(&out, MaxRenderRows)
	return out.String()
}

func renderSeal(idText string) string {
	id, err := strconv.Atoi(idText)
	if err != nil || id < 1 {
		return renderNotFound("seal/" + idText)
	}
	raw := seals.Get(sealKey(id))
	if raw == nil {
		return renderNotFound("seal/" + idText)
	}
	seal := raw.(*SealRecord)
	status := seal.status()

	var out strings.Builder
	out.WriteString("# Seal #" + strconv.Itoa(seal.ID) + "\n\n")
	out.WriteString("[Back to SuiteSeal](" + homeLink() + ") · [Package page](" + pageLink("pkg/"+seal.PkgPath) + ")\n\n")
	out.WriteString("**" + statusLabel(status) + "** · `" + seal.PkgPath + "`\n\n")

	out.WriteString("| Field | Value |\n| --- | --- |\n")
	out.WriteString("| Package | " + packageCell(seal.PkgPath) + " |\n")
	out.WriteString("| Source hash | `" + seal.SourceHash + "` |\n")
	out.WriteString("| Tests passed | " + strconv.Itoa(seal.TestCount) + " |\n")
	out.WriteString("| Files | " + strconv.Itoa(seal.FileCount) + " |\n")
	out.WriteString("| Toolchain | " + escape(seal.Toolchain) + " |\n")
	out.WriteString("| Sealed by | `" + seal.Sealer.String() + "` |\n")
	out.WriteString("| Block | " + strconv.FormatInt(seal.Height, 10) + " |\n")
	out.WriteString("| Time | " + formatTime(seal.Time) + " |\n")
	out.WriteString("| Note | " + noteCell(seal.Note) + " |\n\n")

	out.WriteString("## Confirmations (" + strconv.Itoa(len(seal.Confirmations)) + ")\n\n")
	writeVoteTable(&out, seal.Confirmations, true)
	out.WriteString("\n## Disputes (" + strconv.Itoa(len(seal.Disputes)) + ")\n\n")
	writeVoteTable(&out, seal.Disputes, false)

	if !seal.Withdrawn {
		out.WriteString("\n## Check it yourself\n\n")
		out.WriteString("```\n" + CheckCommandStart + seal.PkgPath + " --seal " + strconv.Itoa(seal.ID) + "\n```\n\n")
		out.WriteString("The checker prints a confirmation link filled in with your own results. ")
		out.WriteString("A confirmation is accepted only when its source hash and test count match this seal.\n\n")
		out.WriteString("<gno-button href=\"" + txLink("Confirm", "id", strconv.Itoa(seal.ID)) + "\" label=\"Confirm\" />\n")
		out.WriteString("<gno-button href=\"" + txLink("Dispute", "id", strconv.Itoa(seal.ID)) + "\" label=\"Dispute\" variant=\"caution\" />\n\n")
		out.WriteString("> [!NOTE] What a seal proves\n")
		out.WriteString("> SuiteSeal checks that every confirmation reports the same source hash and test count. ")
		out.WriteString("It cannot see whether the tests really ran, so trust grows with the number of independent confirmations.\n")
	}
	out.WriteString("\n[JSON](" + pageLink("json/seal/"+strconv.Itoa(seal.ID)) + ")\n")
	return out.String()
}

func renderPackage(pkgPath string) string {
	if !isPkgPath(pkgPath) {
		return renderNotFound("pkg/" + pkgPath)
	}
	best := bestSeal(pkgPath)
	status := StatusUnsealed
	if best != nil {
		status = best.status()
	}

	var out strings.Builder
	out.WriteString("# " + escape(pkgPath) + "\n\n")
	out.WriteString("[Back to SuiteSeal](" + homeLink() + ")")
	if link := packageWebLink(pkgPath); link != "" {
		out.WriteString(" · [Browse the source](" + link + ")")
	}
	out.WriteString("\n\n")
	out.WriteString("**" + statusLabel(status) + "**")
	if best != nil {
		out.WriteString(" · " + strconv.Itoa(best.TestCount) + " tests · " + plural(len(best.Confirmations), "confirmation"))
		out.WriteString(" · " + plural(len(best.Disputes), "dispute") + " · [seal #" + strconv.Itoa(best.ID) + "](" + pageLink("seal/"+strconv.Itoa(best.ID)) + ")")
	}
	out.WriteString("\n\n")

	if raw := requests.Get(pkgPath); raw != nil {
		request := raw.(*RequestRecord)
		out.WriteString("> [!TIP] Requested by " + plural(request.Count, "person"))
		out.WriteString("\n> " + noteCell(request.Note) + "\n\n")
	}

	out.WriteString("## Check it yourself\n\n")
	out.WriteString("```\n" + CheckCommandStart + pkgPath + "\n```\n\n")
	out.WriteString("The checker downloads the package from the chain, runs its tests and prints a link that ")
	out.WriteString("seals or confirms it with your own results.\n\n")
	if status != StatusConfirmed {
		out.WriteString("<gno-button href=\"" + txLink("Request", "pkgPath", pkgPath) + "\" label=\"Request verification\" variant=\"outline\" />\n\n")
	}

	out.WriteString("## Seals\n\n")
	index := indexOf(pkgPath)
	if index == nil {
		out.WriteString("No one has sealed this package yet.\n")
	} else {
		list := make([]*SealRecord, 0, len(index.IDs))
		for position := len(index.IDs) - 1; position >= 0; position-- {
			list = append(list, mustSeal(index.IDs[position]))
		}
		writeSealTable(&out, list)
	}
	out.WriteString("\n[JSON](" + pageLink("json/pkg/"+pkgPath) + ")\n")
	return out.String()
}

func renderNotFound(path string) string {
	return "# Not found\n\nNothing lives at `" + strings.ReplaceAll(path, "`", "'") + "`.\n\n[Back to SuiteSeal](" + homeLink() + ")\n"
}

func writeSealTable(out *strings.Builder, list []*SealRecord) {
	if len(list) == 0 {
		out.WriteString("No seals yet. Be the first: pick a package and run the checker.\n")
		return
	}
	out.WriteString("| Seal | Package | Status | Tests | Confirmations | Disputes | Sealed by | Time |\n")
	out.WriteString("| --- | --- | --- | --: | --: | --: | --- | --- |\n")
	for _, seal := range list {
		id := strconv.Itoa(seal.ID)
		out.WriteString("| [#" + id + "](" + pageLink("seal/"+id) + ") | ")
		out.WriteString("[" + escape(seal.PkgPath) + "](" + pageLink("pkg/"+seal.PkgPath) + ") | ")
		out.WriteString(statusLabel(seal.status()) + " | ")
		out.WriteString(strconv.Itoa(seal.TestCount) + " | ")
		out.WriteString(strconv.Itoa(len(seal.Confirmations)) + " | ")
		out.WriteString(strconv.Itoa(len(seal.Disputes)) + " | ")
		out.WriteString("`" + shortAddress(seal.Sealer) + "` | ")
		out.WriteString(formatTime(seal.Time) + " |\n")
	}
}

func writeRequestTable(out *strings.Builder, limit int) {
	if requests.Size() == 0 {
		out.WriteString("No open requests. Depend on a package nobody has verified? Request a seal for it.\n")
		return
	}
	out.WriteString("| Package | Status | Requests | Note |\n")
	out.WriteString("| --- | --- | --: | --- |\n")
	for _, request := range rankedRequests(limit) {
		out.WriteString("| [" + escape(request.PkgPath) + "](" + pageLink("pkg/"+request.PkgPath) + ") | ")
		out.WriteString(statusLabel(Status(request.PkgPath)) + " | ")
		out.WriteString(strconv.Itoa(request.Count) + " | ")
		out.WriteString(noteCell(request.Note) + " |\n")
	}
}

func rankedRequests(limit int) []*RequestRecord {
	ranked := make([]*RequestRecord, 0, limit+1)
	requests.Iterate("", "", func(key string, value any) bool {
		candidate := value.(*RequestRecord)
		if len(ranked) == limit && !requestRanksBefore(candidate, ranked[limit-1]) {
			return false
		}
		position := len(ranked)
		ranked = append(ranked, candidate)
		for position > 0 && requestRanksBefore(candidate, ranked[position-1]) {
			ranked[position] = ranked[position-1]
			position--
		}
		ranked[position] = candidate
		if len(ranked) > limit {
			ranked = ranked[:limit]
		}
		return false
	})
	return ranked
}

func requestRanksBefore(left *RequestRecord, right *RequestRecord) bool {
	if left.Count != right.Count {
		return left.Count > right.Count
	}
	return left.Height > right.Height
}

func writeVerifierTable(out *strings.Builder, limit int) {
	ranked := rankedVerifiers(limit)
	if len(ranked) == 0 {
		out.WriteString("Nobody yet. Seal or confirm a package to appear here.\n")
		return
	}
	out.WriteString("| Rank | Verifier | Seals | Confirmations | Disputes | Requests |\n")
	out.WriteString("| --: | --- | --: | --: | --: | --: |\n")
	for position, verifier := range ranked {
		out.WriteString("| " + strconv.Itoa(position+1) + " | `" + verifier.Address.String() + "` | ")
		out.WriteString(strconv.Itoa(verifier.Seals) + " | " + strconv.Itoa(verifier.Confirmations) + " | ")
		out.WriteString(strconv.Itoa(verifier.Disputes) + " | " + strconv.Itoa(verifier.Requests) + " |\n")
	}
}

func writeVoteTable(out *strings.Builder, votes []Vote, confirmations bool) {
	if len(votes) == 0 {
		if confirmations {
			out.WriteString("None yet. A seal becomes confirmed once someone else reproduces it.\n")
		} else {
			out.WriteString("None.\n")
		}
		return
	}
	if confirmations {
		out.WriteString("| Verifier | Toolchain | Tests | Block | Note |\n| --- | --- | --: | --: | --- |\n")
	} else {
		out.WriteString("| Verifier | Block | Reason |\n| --- | --: | --- |\n")
	}
	for _, vote := range votes {
		out.WriteString("| `" + vote.Voter.String() + "` | ")
		if confirmations {
			out.WriteString(escape(vote.Toolchain) + " | " + strconv.Itoa(vote.TestCount) + " | ")
		}
		out.WriteString(strconv.FormatInt(vote.Height, 10) + " | " + noteCell(vote.Note) + " |\n")
	}
}

func latestSeals(limit int) []*SealRecord {
	list := make([]*SealRecord, 0, limit)
	seals.ReverseIterate("", "", func(key string, value any) bool {
		list = append(list, value.(*SealRecord))
		return len(list) >= limit
	})
	return list
}

func rankedVerifiers(limit int) []*Verifier {
	ranked := make([]*Verifier, 0, limit+1)
	verifiers.Iterate("", "", func(key string, value any) bool {
		candidate := value.(*Verifier)
		if len(ranked) == limit && verifierScore(candidate) <= verifierScore(ranked[limit-1]) {
			return false
		}
		position := len(ranked)
		ranked = append(ranked, candidate)
		for position > 0 && verifierScore(ranked[position-1]) < verifierScore(candidate) {
			ranked[position] = ranked[position-1]
			position--
		}
		ranked[position] = candidate
		if len(ranked) > limit {
			ranked = ranked[:limit]
		}
		return false
	})
	return ranked
}

func verifierScore(verifier *Verifier) int {
	return verifier.Seals*3 + verifier.Confirmations*2 + verifier.Disputes*2 + verifier.Requests
}

func statusLabel(status string) string {
	switch status {
	case StatusConfirmed:
		return "✅ Confirmed"
	case StatusSealed:
		return "🔏 Sealed"
	case StatusDisputed:
		return "⚠️ Disputed"
	case StatusWithdrawn:
		return "↩️ Withdrawn"
	default:
		return "⬜ Unsealed"
	}
}

func packageCell(pkgPath string) string {
	if link := packageWebLink(pkgPath); link != "" {
		return "[`" + pkgPath + "`](" + link + ")"
	}
	return "`" + pkgPath + "`"
}

func packageWebLink(pkgPath string) string {
	domain := realmDomain()
	if domain == "" || !strings.HasPrefix(pkgPath, domain+"/") {
		return ""
	}
	return "/" + strings.TrimPrefix(pkgPath, domain+"/")
}

func realmDomain() string {
	if index := strings.Index(realmPath, "/"); index > 0 {
		return realmPath[:index]
	}
	return ""
}

func homeLink() string {
	domain := realmDomain()
	if domain == "" {
		return "/"
	}
	return "/" + strings.TrimPrefix(realmPath, domain+"/")
}

func pageLink(sub string) string {
	return homeLink() + ":" + sub
}

func txLink(function string, pairs ...string) string {
	link := homeLink() + "$help&func=" + function
	for index := 0; index+1 < len(pairs); index += 2 {
		link += "&" + pairs[index] + "=" + url.QueryEscape(pairs[index+1])
	}
	return link
}

func noteCell(note string) string {
	if strings.TrimSpace(note) == "" {
		return "–"
	}
	return escape(note)
}

func escape(text string) string {
	return markdownEscaper.Replace(text)
}

func shortAddress(addr address) string {
	text := addr.String()
	if len(text) <= 14 {
		return text
	}
	return text[:8] + "…" + text[len(text)-4:]
}

func plural(count int, noun string) string {
	if count == 1 {
		return "1 " + noun
	}
	if noun == "person" {
		return strconv.Itoa(count) + " people"
	}
	return strconv.Itoa(count) + " " + noun + "s"
}

func formatTime(unix int64) string {
	if unix <= 0 {
		return "–"
	}
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}
