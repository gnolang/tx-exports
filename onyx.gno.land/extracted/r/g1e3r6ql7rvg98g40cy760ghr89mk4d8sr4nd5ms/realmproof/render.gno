package realmproof

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// selfPath is this realm's gnoweb path, e.g. "/r/g1.../realmproof".
var selfPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())

// Render serves the gnoweb UI.
//   - ""        -> index of all attested realms, most attested first
//   - "<path>"  -> detail page for one target, e.g. "gno.land/r/demo/foo"
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderIndex()
	}
	return renderTarget(normalizeTarget(path))
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# RealmProof\n\n")
	b.WriteString("*Signed, on-chain security attestations for gno.land realms and packages.*\n\n")

	if byTarget.Size() == 0 {
		b.WriteString(welcomeText())
		return b.String()
	}

	rows := collectRows()
	b.WriteString(strconv.Itoa(attestations.Size()) + " attestations across " +
		strconv.Itoa(len(rows)) + " realms and packages.\n\n")
	b.WriteString("| Realm / package | Attestations | ✅ Safe | ⛔ Unsafe | Score |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for _, r := range rows {
		b.WriteString("| [" + cell(r.target) + "](" + detailLink(r.target) + ") | " +
			strconv.Itoa(r.total) + " | " + strconv.Itoa(r.pos) + " | " + strconv.Itoa(r.neg) + " | " +
			scoreBadge(r.pos, r.neg) + " |\n")
	}
	b.WriteString("\nScore counts active attestations only: ✅ safe is +1, ⛔ unsafe is -1, ⚠️ warning and revoked ones count for neither.\n\n")
	b.WriteString(howToAttest(""))
	return b.String()
}

func renderTarget(target string) string {
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(target) + "\n\n")
	web := webPath(target)
	if web == "" {
		b.WriteString("This is not an attestable path. Targets look like `gno.land/r/...` or `gno.land/p/...`.\n\n")
		b.WriteString("[← All realms](" + selfPath + ")\n")
		return b.String()
	}
	b.WriteString("[← All realms](" + selfPath + ") · [Open " + sanitize.InlineText(target) + "](" + web + ")\n\n")

	list := GetAttestations(target)
	if len(list) == 0 {
		b.WriteString("No attestations yet for this path. Reviewed its code? Be the first to publish a verdict.\n\n")
		b.WriteString(howToAttest(target))
		return b.String()
	}

	pos, neg := Score(target)
	warn, revoked := 0, 0
	for _, a := range list {
		if a.Revoked {
			revoked++
		} else if a.Verdict == VerdictWarning {
			warn++
		}
	}
	b.WriteString("## Score: " + scoreBadge(pos, neg) + "\n\n")
	b.WriteString("✅ " + strconv.Itoa(pos) + " safe · ⚠️ " + strconv.Itoa(warn) + " warning · ⛔ " +
		strconv.Itoa(neg) + " unsafe · " + strconv.Itoa(revoked) + " revoked\n\n")

	b.WriteString("## Attestations\n\n")
	for i := len(list) - 1; i >= 0; i-- { // newest first
		a := list[i]
		title := "#" + strconv.FormatUint(a.ID, 10) + " " + verdictLabel(a.Verdict)
		if a.Revoked {
			b.WriteString("### ~~" + title + "~~ (revoked)\n\n")
		} else {
			b.WriteString("### " + title + "\n\n")
		}
		if a.Note != "" {
			b.WriteString("> " + sanitize.InlineText(a.Note) + "\n\n")
		}
		b.WriteString("- Attester: `" + a.Attester.String() + "`\n")
		b.WriteString("- Evidence (sha256): `" + a.EvidenceHash + "`\n")
		b.WriteString("- Deposit: " + strconv.FormatInt(a.Deposit, 10) + "ugnot\n")
		b.WriteString("- Date: " + time.Unix(a.CreatedAt, 0).UTC().Format("2006-01-02 15:04") + " UTC\n\n")
	}
	b.WriteString("\n" + howToAttest(target))
	return b.String()
}

func welcomeText() string {
	return "No attestations yet. This registry is empty and waiting for its first review.\n\n" +
		"## How it works\n\n" +
		"1. Pick a realm or package on gno.land and review its source code.\n" +
		"2. Save your review notes or tool output, and compute its sha256 (`shasum -a 256 review.md`).\n" +
		"3. Publish your verdict on-chain with `Attest`: ✅ 1 = safe, ⚠️ 2 = warning, ⛔ 3 = unsafe. " +
		"It requires a 1 GNOT deposit as a spam guard.\n" +
		"4. Changed your mind? `Revoke` your attestation, then attest again.\n\n" +
		howToAttest("")
}

func howToAttest(target string) string {
	link := txlink.NewLink("Attest")
	if target != "" {
		link = link.AddArgs("target", target)
	}
	url := link.SetSend("1000000ugnot").URL()
	t := target
	if t == "" {
		t = "gno.land/r/demo/foo"
	}
	return "### Publish an attestation\n\n" +
		"[➕ Attest in the browser](" + url + ") (sends the 1 GNOT deposit), or with gnokey:\n\n" +
		"```\ngnokey maketx call -pkgpath gno.land" + selfPath + " -func Attest \\\n" +
		"  -args \"" + t + "\" -args 1 -args <sha256-of-your-review> -args \"short note\" \\\n" +
		"  -send 1000000ugnot -gas-fee 1000000ugnot -gas-wanted 30000000 \\\n" +
		"  -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n```\n"
}

// --- small helpers ---

// cell escapes user text for use inside a markdown table cell. sanitize
// neutralises markdown syntax but leaves "|", which would split the cell.
func cell(s string) string {
	return strings.ReplaceAll(sanitize.InlineText(s), "|", "\\|")
}

type indexRow struct {
	target   string
	total    int
	pos, neg int
}

type byCount []indexRow

func (r byCount) Len() int      { return len(r) }
func (r byCount) Swap(i, j int) { r[i], r[j] = r[j], r[i] }
func (r byCount) Less(i, j int) bool {
	if r[i].total != r[j].total {
		return r[i].total > r[j].total
	}
	return r[i].target < r[j].target
}

func collectRows() []indexRow {
	rows := make([]indexRow, 0, byTarget.Size())
	byTarget.Iterate("", "", func(target string, v any) bool {
		p, n := Score(target)
		rows = append(rows, indexRow{target: target, total: len(v.([]uint64)), pos: p, neg: n})
		return false
	})
	sort.Sort(byCount(rows))
	return rows
}

// normalizeTarget accepts "gno.land/r/x", "/r/x" or "r/x".
func normalizeTarget(p string) string {
	if strings.HasPrefix(p, "gno.land/") {
		return p
	}
	return "gno.land/" + strings.TrimPrefix(p, "/")
}

func detailLink(target string) string {
	return selfPath + ":" + target
}

// webPath returns the gnoweb path of a target ("/r/demo/foo"), or "" if the
// target is not a valid attestable path.
func webPath(target string) string {
	if !strings.HasPrefix(target, "gno.land/r/") && !strings.HasPrefix(target, "gno.land/p/") {
		return ""
	}
	if strings.ContainsAny(target, " ()[]<>`|") {
		return ""
	}
	return strings.TrimPrefix(target, "gno.land")
}

func verdictLabel(v uint8) string {
	switch v {
	case VerdictSafe:
		return "✅ safe"
	case VerdictWarning:
		return "⚠️ warning"
	case VerdictUnsafe:
		return "⛔ unsafe"
	}
	return "?"
}

func scoreBadge(pos, neg int) string {
	net := pos - neg
	s := strconv.Itoa(net)
	if net > 0 {
		s = "+" + s
	}
	return "**" + s + "** (+" + strconv.Itoa(pos) + " / -" + strconv.Itoa(neg) + ")"
}
