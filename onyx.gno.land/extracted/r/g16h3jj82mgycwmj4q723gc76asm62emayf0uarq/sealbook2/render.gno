package sealbook2

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	sb "gno.land/p/g16h3jj82mgycwmj4q723gc76asm62emayf0uarq/sealbook2"
)

const (
	latestN  = 5  // entries per list on the home page
	pageSize = 20 // entries per list on h/ and i/ pages
	maxPage  = 100000
)

// Render serves gnoweb:
//
//	""                   home: intro, how to use, counts, latest entries
//	"h/<sha256>[?page=N]" everything about one fingerprint, 20 per list per page
//	"i/<g1...>[?page=N]"  an address: attestations issued and received, records
//	"a/<id>"              one attestation
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	page := pageParam(query)
	switch {
	case route == "":
		return renderHome()
	case strings.HasPrefix(route, "h/"):
		return renderHash(strings.TrimPrefix(route, "h/"), page)
	case strings.HasPrefix(route, "i/"):
		return renderIssuer(strings.TrimPrefix(route, "i/"), page)
	case strings.HasPrefix(route, "a/"):
		return renderAttestation(strings.TrimPrefix(route, "a/"))
	}
	return notFound("There is no page `" + sb.Inline(trim(route, 80)) + "`.")
}

// pageParam reads page=N from a query string; anything invalid means page 1.
func pageParam(q string) int {
	for _, kv := range strings.Split(q, "&") {
		if strings.HasPrefix(kv, "page=") {
			n, err := strconv.Atoi(strings.TrimPrefix(kv, "page="))
			if err == nil && n >= 1 && n <= maxPage {
				return n
			}
		}
	}
	return 1
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🔏 Sealbook\n\n")
	b.WriteString("**A public notary for Gno.land.** Seal a file's sha256 fingerprint on chain to prove it existed, unchanged, ")
	b.WriteString("at a given block height. Vouch for an address or a file with a short attestation, and withdraw it later if it stops being true. ")
	b.WriteString("Files never leave your machine: only the 64-character fingerprint is stored.\n\n")

	recs, atts, revoked := book.Counts()
	b.WriteString("**" + strconv.Itoa(recs) + "** records · **" + strconv.Itoa(atts) + "** attestations · **" +
		strconv.Itoa(revoked) + "** revoked\n\n")

	b.WriteString("## How to use\n\n")
	b.WriteString("1. Fingerprint a file locally: `sha256sum myfile.pdf` (or `shasum -a 256`).\n")
	b.WriteString("2. " + fnLink("Record it", "Record", "hash", "", "note", "") + ": `Record(hash, note)`. One record per address per fingerprint.\n")
	b.WriteString("3. Share the verification page: `" + base() + ":h/<hash>`. Anyone can re-hash the file and compare.\n")
	b.WriteString("4. " + fnLink("Attest", "Attest", "subject", "", "claim", "") + " a claim about a `g1…` address or a fingerprint: `Attest(subject, claim)`.\n")
	b.WriteString("5. Changed your mind? Only you can " + fnLink("Revoke", "Revoke", "id", "") + " your own attestation. It stays visible, marked REVOKED.\n\n")

	b.WriteString("## Latest records\n\n")
	if latest := book.LatestRecords(latestN); len(latest) == 0 {
		b.WriteString("_Nothing recorded yet._\n")
	} else {
		for _, r := range latest {
			b.WriteString("- 📄 " + hashLink(r.Hash) + " recorded by " + addrLink(r.By) + " at height " + height(r.Height) + noteSuffix(r.Note) + "\n")
		}
	}
	b.WriteString("\n## Latest attestations\n\n")
	if latest := book.LatestAttestations(latestN); len(latest) == 0 {
		b.WriteString("_No attestations yet._\n")
	} else {
		for _, a := range latest {
			b.WriteString("- " + attLine(a) + "\n")
		}
	}
	b.WriteString("\n---\n\nTestnet notary: entries prove *who* sealed *what* and *when* (block height), not that a claim is true. ")
	b.WriteString("Judge an attestation by its issuer.\n")
	return b.String()
}

func renderHash(h string, page int) string {
	if !sb.IsHash(h) {
		return notFound("`" + sb.Inline(trim(h, 80)) + "` is not a sha256 fingerprint (64 lowercase hex characters).")
	}
	var b strings.Builder
	b.WriteString("# 📄 Fingerprint\n\n`" + h + "`\n\n")
	nRec, nAtt := book.CountRecordsOf(h), book.CountAttestationsAbout(h)
	if nRec == 0 && nAtt == 0 {
		b.WriteString("> ❔ **Not in Sealbook.** No address has recorded or attested this fingerprint.\n\n")
		b.WriteString(back())
		return b.String()
	}
	off := (page - 1) * pageSize
	b.WriteString("## Records (" + strconv.Itoa(nRec) + ")\n\n")
	recs := book.RecordsOf(h, off, pageSize)
	if len(recs) == 0 {
		b.WriteString(emptyList(nRec, "No one has recorded this fingerprint yet."))
	}
	for i, r := range recs {
		tag := ""
		if off == 0 && i == 0 {
			tag = " · 🥇 first seen"
		}
		b.WriteString("- ✅ Recorded by " + addrLink(r.By) + " at height " + height(r.Height) + tag + noteSuffix(r.Note) + "\n")
	}
	b.WriteString("\n## Attestations (" + strconv.Itoa(nAtt) + ")\n\n")
	atts := book.AttestationsAbout(h, off, pageSize)
	if len(atts) == 0 {
		b.WriteString(emptyList(nAtt, "No attestations about this fingerprint."))
	}
	for _, a := range atts {
		b.WriteString("- " + attLine(a) + "\n")
	}
	b.WriteString(pager(":h/"+h, page, nRec, nAtt))
	b.WriteString("\n### Verify it yourself\n\n")
	b.WriteString("Run `sha256sum <file>` and compare with the fingerprint above. If they match, the file is byte-for-byte ")
	b.WriteString("the one recorded at the heights listed.\n\n")
	b.WriteString(back())
	return b.String()
}

func renderIssuer(s string, page int) string {
	a := address(s)
	if !strings.HasPrefix(s, "g1") || !a.IsValid() {
		return notFound("`" + sb.Inline(trim(s, 80)) + "` is not a valid g1 address.")
	}
	var b strings.Builder
	b.WriteString("# 👤 Address\n\n`" + s + "`\n\n")
	off := (page - 1) * pageSize
	nIss, nAbout, nRec := book.CountAttestationsBy(a), book.CountAttestationsAbout(s), book.CountRecordsBy(a)

	b.WriteString("## Attestations issued (" + strconv.Itoa(nIss) + ")\n\n")
	issued := book.AttestationsBy(a, off, pageSize)
	if len(issued) == 0 {
		b.WriteString(emptyList(nIss, "None."))
	}
	for _, at := range issued {
		b.WriteString("- " + attLine(at) + "\n")
	}
	b.WriteString("\n## Attestations about this address (" + strconv.Itoa(nAbout) + ")\n\n")
	about := book.AttestationsAbout(s, off, pageSize)
	if len(about) == 0 {
		b.WriteString(emptyList(nAbout, "None."))
	}
	for _, at := range about {
		b.WriteString("- " + attLine(at) + "\n")
	}
	b.WriteString("\n## Records made (" + strconv.Itoa(nRec) + ")\n\n")
	recs := book.RecordsBy(a, off, pageSize)
	if len(recs) == 0 {
		b.WriteString(emptyList(nRec, "None."))
	}
	for _, r := range recs {
		b.WriteString("- 📄 " + hashLink(r.Hash) + " at height " + height(r.Height) + noteSuffix(r.Note) + "\n")
	}
	b.WriteString(pager(":i/"+s, page, nIss, nAbout, nRec))
	b.WriteString("\n" + back())
	return b.String()
}

func renderAttestation(s string) string {
	id, err := strconv.Atoi(s)
	if err != nil {
		return notFound("Attestation ids are numbers, like `a/1`.")
	}
	a, ok := book.Attestation(id)
	if !ok {
		return notFound("There is no attestation #" + strconv.Itoa(id) + ".")
	}
	var b strings.Builder
	b.WriteString("# 🔏 Attestation #" + strconv.Itoa(a.ID) + "\n\n")
	b.WriteString("## " + badge(a) + "\n\n")
	// Claims are validated as a single line, so an inline-escaped quote line
	// is enough (sanitize.Blockquote would keep inline links, which we don't want).
	b.WriteString("> “" + sb.Inline(a.Claim) + "”\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Issuer | " + addrLink(a.Issuer) + " |\n")
	b.WriteString("| Subject (" + a.Kind.String() + ") | " + subjectLink(a) + " |\n")
	b.WriteString("| Issued at height | " + height(a.Height) + " |\n")
	if a.Revoked {
		b.WriteString("| Revoked at height | " + height(a.RevokedHeight) + " |\n")
	}
	b.WriteString("\n")
	if !a.Revoked {
		b.WriteString("Only the issuer can " + fnLink("revoke this attestation", "Revoke", "id", strconv.Itoa(a.ID)) + ".\n\n")
	}
	b.WriteString(back())
	return b.String()
}

// --- helpers ---

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

func fnLink(title, fn string, kv ...string) string {
	u := base() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		u += "&" + kv[i] + "=" + kv[i+1]
	}
	return "[" + title + "](" + u + ")"
}

// pager renders "Page N of M" with prev/next links when any list is longer
// than one page.
func pager(sub string, page int, totals ...int) string {
	max := 0
	for _, t := range totals {
		if t > max {
			max = t
		}
	}
	pages := (max + pageSize - 1) / pageSize
	if pages <= 1 && page == 1 {
		return ""
	}
	s := "\n**Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + "** (" + strconv.Itoa(pageSize) + " per list, oldest first)"
	if page > 1 {
		s += " · [← previous](" + base() + sub + "?page=" + strconv.Itoa(page-1) + ")"
	}
	if page < pages {
		s += " · [next →](" + base() + sub + "?page=" + strconv.Itoa(page+1) + ")"
	}
	return s + "\n"
}

func emptyList(total int, msg string) string {
	if total > 0 {
		return "_Nothing on this page._\n"
	}
	return "_" + msg + "_\n"
}

func short(s string) string {
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func hashLink(h string) string {
	return "[`" + short(h) + "`](" + base() + ":h/" + h + ")"
}

func addrLink(a address) string {
	return "[`" + short(string(a)) + "`](" + base() + ":i/" + string(a) + ")"
}

func height(h int64) string {
	return "**" + strconv.FormatInt(h, 10) + "**"
}

func subjectLink(a *sb.Attestation) string {
	if a.Kind == sb.SubjectHash {
		return hashLink(a.Subject)
	}
	return addrLink(address(a.Subject))
}

func badge(a *sb.Attestation) string {
	if a.Revoked {
		return "⛔ REVOKED"
	}
	return "✅ VALID"
}

func attLine(a *sb.Attestation) string {
	s := "**" + badge(a) + "** [#" + strconv.Itoa(a.ID) + "](" + base() + ":a/" + strconv.Itoa(a.ID) + ") " +
		addrLink(a.Issuer) + " → " + subjectLink(a) + ": “" + sb.Inline(a.Claim) + "” · height " + height(a.Height)
	if a.Revoked {
		s += " · revoked at " + height(a.RevokedHeight)
	}
	return s
}

func noteSuffix(n string) string {
	if n == "" {
		return ""
	}
	return " — _" + sb.Inline(n) + "_"
}

// trim cuts s to at most n bytes without splitting a UTF-8 sequence.
func trim(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && s[n]&0xC0 == 0x80 {
		n--
	}
	return s[:n]
}

func back() string { return "[← Sealbook home](" + base() + ")\n" }

func notFound(msg string) string { return "# Not found\n\n" + msg + "\n\n" + back() }
