package sealbook

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	sb "gno.land/p/g16h3jj82mgycwmj4q723gc76asm62emayf0uarq/sealbook"
)

const latestN = 5

// Render serves gnoweb:
//
//	""           home: intro, how to use, counts, latest entries
//	"h/<sha256>" everything about one fingerprint
//	"i/<g1...>"  an address: attestations it issued, received, and its records
//	"a/<id>"     one attestation
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "h/"):
		return renderHash(strings.TrimPrefix(path, "h/"))
	case strings.HasPrefix(path, "i/"):
		return renderIssuer(strings.TrimPrefix(path, "i/"))
	case strings.HasPrefix(path, "a/"):
		return renderAttestation(strings.TrimPrefix(path, "a/"))
	}
	return notFound("There is no page `" + sb.EscapeMarkdown(trim(path, 80)) + "`.")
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

func renderHash(h string) string {
	if !sb.IsHash(h) {
		return notFound("`" + sb.EscapeMarkdown(trim(h, 80)) + "` is not a sha256 fingerprint (64 lowercase hex characters).")
	}
	var b strings.Builder
	b.WriteString("# 📄 Fingerprint\n\n`" + h + "`\n\n")
	recs := book.RecordsOf(h)
	atts := book.AttestationsAbout(h)
	if len(recs) == 0 && len(atts) == 0 {
		b.WriteString("> ❔ **Not in Sealbook.** No address has recorded or attested this fingerprint.\n\n")
		b.WriteString(back())
		return b.String()
	}
	b.WriteString("## Records (" + strconv.Itoa(len(recs)) + ")\n\n")
	if len(recs) == 0 {
		b.WriteString("_No one has recorded this fingerprint yet._\n")
	}
	for i, r := range recs {
		tag := ""
		if i == 0 {
			tag = " · 🥇 first seen"
		}
		b.WriteString("- ✅ Recorded by " + addrLink(r.By) + " at height " + height(r.Height) + tag + noteSuffix(r.Note) + "\n")
	}
	b.WriteString("\n## Attestations (" + strconv.Itoa(len(atts)) + ")\n\n")
	if len(atts) == 0 {
		b.WriteString("_No attestations about this fingerprint._\n")
	}
	for _, a := range atts {
		b.WriteString("- " + attLine(a) + "\n")
	}
	b.WriteString("\n### Verify it yourself\n\n")
	b.WriteString("Run `sha256sum <file>` and compare with the fingerprint above. If they match, the file is byte-for-byte ")
	b.WriteString("the one recorded at the heights listed.\n\n")
	b.WriteString(back())
	return b.String()
}

func renderIssuer(s string) string {
	a := address(s)
	if !strings.HasPrefix(s, "g1") || !a.IsValid() {
		return notFound("`" + sb.EscapeMarkdown(trim(s, 80)) + "` is not a valid g1 address.")
	}
	var b strings.Builder
	b.WriteString("# 👤 Address\n\n`" + s + "`\n\n")
	issued := book.AttestationsBy(a)
	b.WriteString("## Attestations issued (" + strconv.Itoa(len(issued)) + ")\n\n")
	if len(issued) == 0 {
		b.WriteString("_None._\n")
	}
	for i := len(issued) - 1; i >= 0; i-- {
		b.WriteString("- " + attLine(issued[i]) + "\n")
	}
	about := book.AttestationsAbout(s)
	b.WriteString("\n## Attestations about this address (" + strconv.Itoa(len(about)) + ")\n\n")
	if len(about) == 0 {
		b.WriteString("_None._\n")
	}
	for _, at := range about {
		b.WriteString("- " + attLine(at) + "\n")
	}
	recs := book.RecordsBy(a)
	b.WriteString("\n## Records made (" + strconv.Itoa(len(recs)) + ")\n\n")
	if len(recs) == 0 {
		b.WriteString("_None._\n")
	}
	for i := len(recs) - 1; i >= 0; i-- {
		r := recs[i]
		b.WriteString("- 📄 " + hashLink(r.Hash) + " at height " + height(r.Height) + noteSuffix(r.Note) + "\n")
	}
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
	b.WriteString("> " + sb.EscapeMarkdown(a.Claim) + "\n\n")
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
		addrLink(a.Issuer) + " → " + subjectLink(a) + ": \"" + sb.EscapeMarkdown(a.Claim) + "\" · height " + height(a.Height)
	if a.Revoked {
		s += " · revoked at " + height(a.RevokedHeight)
	}
	return s
}

func noteSuffix(n string) string {
	if n == "" {
		return ""
	}
	return " — _" + sb.EscapeMarkdown(n) + "_"
}

func trim(s string, n int) string {
	if len(s) > n {
		return s[:n]
	}
	return s
}

func back() string { return "[← Sealbook home](" + base() + ")\n" }

func notFound(msg string) string { return "# Not found\n\n" + msg + "\n\n" + back() }
