package glyphvault

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// realmURL is the gnoweb path of this realm. The same key deploys it on
	// testnet and mainnet, so the path is the same on both.
	realmURL = "/r/g1wf4lxcp0m69z2rqssqac09qkujypt02efwjem7/glyphvault"
	siteURL  = "https://glyph.mmix.biz"
	repoURL  = "https://github.com/ctmakc/glyph-vault"
	pageSize = 20
	homeSize = 10
)

// Render serves the gnoweb pages of the ledger:
//
//	""             home: what it is, how to seal, latest seals
//	"seal/<hash>"  one fingerprint: sealed or not, by whom, when
//	"by/<g1addr>"  all seals of one address
//	"page/<n>"     all seals, newest first, 20 per page
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "seal/"):
		return renderSeal(strings.TrimPrefix(path, "seal/"))
	case strings.HasPrefix(path, "by/"):
		return renderBy(strings.TrimPrefix(path, "by/"))
	case strings.HasPrefix(path, "page/"):
		n, err := strconv.Atoi(strings.TrimPrefix(path, "page/"))
		if err != nil || n < 1 {
			return "# Not found\n\n[Back to the ledger](" + realmURL + ")\n"
		}
		return renderPage(n)
	}
	return "# Not found\n\n[Back to the ledger](" + realmURL + ")\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Glyph Vault ledger\n\n")
	b.WriteString("Scribes in Babylon pressed contracts into clay and baked the date into the tablet. ")
	b.WriteString("[Glyph Vault](" + siteURL + ") presses a file and a password into a PNG of coloured triangles ")
	b.WriteString("(PBKDF2 + AES-256-GCM + Reed–Solomon, all in the browser). ")
	b.WriteString("This realm is the baked date: it keeps the SHA-256 fingerprint of a tablet, the block it was sealed in, and who sealed it first.\n\n")
	b.WriteString("Nothing secret goes on chain: no file, no password, no image. Only a 64-character fingerprint and an optional public note.\n\n")

	b.WriteString("## Seal a tablet\n\n")
	b.WriteString("1. Make a tablet at [glyph.mmix.biz](" + siteURL + "). The page shows its SHA-256 under the picture.\n")
	b.WriteString("2. Or compute it yourself: `sha256sum tablet.png`.\n")
	b.WriteString("3. Call [SealHash](" + realmURL + "$help&func=SealHash) with the fingerprint and a short note (up to 140 bytes, public).\n\n")

	b.WriteString("## Check a tablet\n\n")
	b.WriteString("Open `" + realmURL + ":seal/<sha256>` or call [Verify](" + realmURL + "$help&func=Verify). ")
	b.WriteString("Change one pixel of the PNG and the fingerprint no longer matches.\n\n")

	b.WriteString(ufmt.Sprintf("## Latest seals (%d in total)\n\n", byHash.Size()))
	b.WriteString(renderTable(latest(0, homeSize)))
	if byOrder.Size() > homeSize {
		b.WriteString("\n[All seals](" + realmURL + ":page/1)\n")
	}
	b.WriteString("\n---\n\nCode: [" + repoURL + "](" + repoURL + ") (Apache-2.0)\n")
	return b.String()
}

func renderSeal(hash string) string {
	h := normalizeHash(hash)
	if h == "" {
		return "# Not a fingerprint\n\nA SHA-256 fingerprint is 64 hex characters.\n\n[Back to the ledger](" + realmURL + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Tablet `" + short(h) + "`\n\n")
	s := lookup(h)
	if s == nil {
		b.WriteString("**Not sealed.** No one has sealed this fingerprint on this chain.\n\n")
		b.WriteString("Fingerprint: `" + h + "`\n\n")
		b.WriteString("[Seal it](" + realmURL + "$help&func=SealHash&hash=" + h + ")\n")
		return b.String()
	}
	b.WriteString("**Sealed.** This exact tablet existed at block " + strconv.FormatInt(s.height, 10) + ".\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Fingerprint | `" + s.hash + "` |\n")
	b.WriteString("| Seal number | " + strconv.Itoa(int(s.id)) + " |\n")
	b.WriteString("| Block | " + strconv.FormatInt(s.height, 10) + " |\n")
	b.WriteString("| Block time | " + s.at.UTC().Format("2006-01-02 15:04:05 UTC") + " |\n")
	b.WriteString("| Sealed by | [" + s.sealer.String() + "](" + realmURL + ":by/" + s.sealer.String() + ") |\n")
	b.WriteString("| Note | " + noteCell(s.note) + " |\n\n")
	b.WriteString("[Back to the ledger](" + realmURL + ")\n")
	return b.String()
}

func renderBy(addr string) string {
	a := address(addr)
	if !a.IsValid() {
		return "# Not an address\n\n[Back to the ledger](" + realmURL + ")\n"
	}
	var seals []*Seal
	prefix := a.String() + "/"
	bySeal.Iterate(prefix, prefix+"\xff", func(_ string, v any) bool {
		seals = append(seals, v.(*Seal))
		return false
	})
	var b strings.Builder
	b.WriteString("# Seals by `" + a.String() + "`\n\n")
	b.WriteString(renderTable(seals))
	b.WriteString("\n[Back to the ledger](" + realmURL + ")\n")
	return b.String()
}

func renderPage(n int) string {
	total := byOrder.Size()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# All seals, page %d\n\n", n))
	b.WriteString(renderTable(latest((n-1)*pageSize, pageSize)))
	b.WriteString("\n")
	if n > 1 {
		b.WriteString(ufmt.Sprintf("[Newer](%s:page/%d) ", realmURL, n-1))
	}
	if n*pageSize < total {
		b.WriteString(ufmt.Sprintf("[Older](%s:page/%d) ", realmURL, n+1))
	}
	b.WriteString("[Back to the ledger](" + realmURL + ")\n")
	return b.String()
}

// latest returns up to count seals, newest first, skipping offset.
func latest(offset, count int) []*Seal {
	var seals []*Seal
	byOrder.ReverseIterateByOffset(offset, count, func(_ string, v any) bool {
		seals = append(seals, v.(*Seal))
		return false
	})
	return seals
}

func renderTable(seals []*Seal) string {
	if len(seals) == 0 {
		return "No seals yet.\n"
	}
	var b strings.Builder
	b.WriteString("| # | Fingerprint | Note | Block | Time (UTC) |\n|---|---|---|---|---|\n")
	for _, s := range seals {
		b.WriteString(ufmt.Sprintf("| %d | [`%s`](%s:seal/%s) | %s | %d | %s |\n",
			int(s.id), short(s.hash), realmURL, s.hash, noteCell(s.note), s.height,
			s.at.UTC().Format("2006-01-02 15:04")))
	}
	return b.String()
}

func noteCell(note string) string {
	if note == "" {
		return "—"
	}
	return sanitize.TableCell(note)
}

func short(h string) string {
	return h[:8] + "…" + h[len(h)-8:]
}
