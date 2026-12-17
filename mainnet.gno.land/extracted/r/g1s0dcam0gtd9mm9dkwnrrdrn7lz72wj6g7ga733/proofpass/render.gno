package proofpass

import (
	"chain/markdown"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Render serves the native gnoweb view.
//
//	""                               registry overview
//	"u/<address>[?cursor=N]"         public passport
//	"a/<id>"                         single attestation
//	"issuers[?cursor=g1...]"         issuer registry
//	"i/<address>[?cursor=N]"         issuer page
//	"verify/<subject>/<issuer>/<kind>" verification result
//
// All user-supplied text is escaped; nothing is emitted as raw HTML.
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	parts := strings.Split(route, "/")
	switch {
	case route == "":
		return renderHome()
	case parts[0] == "u" && len(parts) == 2:
		return renderProfile(address(parts[1]), queryUint(query, "cursor"))
	case parts[0] == "a" && len(parts) == 2:
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return renderNotFound()
		}
		return renderAttestation(id)
	case parts[0] == "issuers" && len(parts) == 1:
		return renderIssuers(queryString(query, "cursor"))
	case parts[0] == "i" && len(parts) == 2:
		return renderIssuer(address(parts[1]), queryUint(query, "cursor"))
	case parts[0] == "verify" && len(parts) == 4:
		return renderVerify(address(parts[1]), address(parts[2]), parts[3])
	}
	return renderNotFound()
}

func renderHome() string {
	p, i, a, acc, rev := Stats()
	var b strings.Builder
	b.WriteString("# ProofPass\n\n")
	b.WriteString("A composable on-chain credential protocol. Admitted issuers offer non-transferable attestations, holders accept them into a public passport, and any realm can verify them with `HasValidCredential`.\n\n")
	b.WriteString("| Profiles | Issuers | Records | Accepted | Revoked |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(p) + " | " + strconv.Itoa(i) + " | " + strconv.Itoa(a) + " | " + strconv.Itoa(acc) + " | " + strconv.Itoa(rev) + " |\n\n")
	b.WriteString("Registry admin: `" + admin.String() + "`\n\n")
	b.WriteString("- [Issuer registry](" + link("issuers") + ")\n")
	b.WriteString("- Passport: `" + link("u/<address>") + "`\n")
	b.WriteString("- Verify: `" + link("verify/<subject>/<issuer>/<kind>") + "`\n\n")
	b.WriteString("> ProofPass proves that a specific address issued an attestation under the rules of this realm. It does not prove the truth of external events, a real-world identity, or an academic qualification. Issuers are admitted by a registry admin.\n")
	return b.String()
}

func renderProfile(addr address, cursor uint64) string {
	p, ok := GetProfile(addr)
	if !ok {
		return "# Passport not found\n\nNo profile exists for `" + esc(addr.String()) + "`.\n\n[Back](" + link("") + ")\n"
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# " + esc(p.DisplayName) + "\n\n")
	if p.Bio != "" {
		b.WriteString(esc(p.Bio) + "\n\n")
	}
	b.WriteString("`" + p.Owner.String() + "` · member since " + fmtDate(p.CreatedAt) + "\n\n")
	items, next := ListAttestations(addr, cursor, DefaultPageSize)
	if len(items) == 0 {
		b.WriteString("_No credentials yet._\n")
		return b.String()
	}
	b.WriteString("## Credentials\n\n")
	for i := range items {
		writeCard(&b, &items[i], now, true)
	}
	if next != 0 {
		b.WriteString("[Older records →](" + link("u/"+addr.String()+"?cursor="+strconv.FormatUint(next, 10)) + ")\n")
	}
	return b.String()
}

func renderAttestation(id uint64) string {
	a, v, ok := GetAttestation(id)
	if !ok {
		return renderNotFound()
	}
	var b strings.Builder
	b.WriteString("# " + esc(a.Title) + "\n\n")
	b.WriteString("**" + statusLabel(&a, v) + "** · `" + a.Kind + "` · record #" + strconv.FormatUint(a.ID, 10) + "\n\n")
	b.WriteString(esc(a.Description) + "\n\n")
	b.WriteString("- Holder: [" + subjectName(a.Subject) + "](" + link("u/"+a.Subject.String()) + ")\n")
	b.WriteString("- Issuer: [" + issuerName(a.Issuer) + "](" + link("i/"+a.Issuer.String()) + ")\n")
	b.WriteString("- Offered: " + fmtTime(a.OfferedAt) + "\n")
	if a.AcceptedAt != 0 {
		b.WriteString("- Accepted: " + fmtTime(a.AcceptedAt) + "\n")
	}
	if a.ExpiresAt != 0 {
		b.WriteString("- Expires: " + fmtTime(a.ExpiresAt) + "\n")
	}
	if a.ClosedAt != 0 {
		b.WriteString("- Closed: " + fmtTime(a.ClosedAt) + "\n")
	}
	if a.RevokedAt != 0 {
		b.WriteString("- Revoked: " + fmtTime(a.RevokedAt) + "\n")
	}
	if a.EvidenceHash != "" {
		b.WriteString("- Evidence SHA-256: `" + a.EvidenceHash + "` (a hash does not prove the evidence is true)\n")
	}
	b.WriteString("- Verification: `" + v.Reason + "`\n")
	return b.String()
}

func renderIssuers(cursor string) string {
	items, next := ListIssuers(cursor, DefaultPageSize)
	var b strings.Builder
	b.WriteString("# Issuer registry\n\n")
	if len(items) == 0 {
		b.WriteString("_No issuers registered._\n")
		return b.String()
	}
	for _, iss := range items {
		state := "active"
		if !iss.Active {
			state = "suspended"
		}
		b.WriteString("- [" + esc(iss.Name) + "](" + link("i/"+iss.Address.String()) + ") · " + state + " · " + strconv.Itoa(iss.Issued) + " offers · `" + iss.Address.String() + "`\n")
	}
	if next != "" {
		b.WriteString("\n[Next →](" + link("issuers?cursor="+next) + ")\n")
	}
	return b.String()
}

func renderIssuer(addr address, cursor uint64) string {
	iss, ok := GetIssuer(addr)
	if !ok {
		return renderNotFound()
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# " + esc(iss.Name) + "\n\n")
	if iss.Active {
		b.WriteString("**Admitted issuer**")
	} else {
		b.WriteString("**Suspended issuer** — its credentials currently fail verification")
	}
	b.WriteString(" · `" + iss.Address.String() + "` · registered " + fmtDate(iss.RegisteredAt) + "\n\n")
	if iss.Website != "" {
		// Website is validated to an https URL with a link-safe charset.
		b.WriteString("Website: [" + esc(iss.Website) + "](" + iss.Website + ")\n\n")
	}
	items, next := ListIssued(addr, cursor, DefaultPageSize)
	if len(items) == 0 {
		b.WriteString("_No offers yet._\n")
		return b.String()
	}
	b.WriteString("## Issued\n\n")
	for i := range items {
		writeCard(&b, &items[i], now, false)
	}
	if next != 0 {
		b.WriteString("[Older records →](" + link("i/"+addr.String()+"?cursor="+strconv.FormatUint(next, 10)) + ")\n")
	}
	return b.String()
}

func renderVerify(subject, issuer address, kind string) string {
	valid, reason, id := CheckCredential(subject, issuer, kind)
	var b strings.Builder
	b.WriteString("# Verification\n\n")
	if valid {
		b.WriteString("## ✅ Valid\n\n")
	} else {
		b.WriteString("## ❌ Invalid\n\n")
	}
	b.WriteString("- Subject: `" + esc(subject.String()) + "`\n")
	b.WriteString("- Trusted issuer: `" + esc(issuer.String()) + "`\n")
	b.WriteString("- Kind: `" + esc(kind) + "`\n")
	b.WriteString("- Reason: `" + reason + "`\n")
	if id != 0 {
		b.WriteString("- Record: [#" + strconv.FormatUint(id, 10) + "](" + link("a/"+strconv.FormatUint(id, 10)) + ")\n")
	}
	return b.String()
}

func renderNotFound() string {
	return "# Not found\n\n[Back to ProofPass](" + link("") + ")\n"
}

func writeCard(b *strings.Builder, a *Attestation, now int64, showIssuer bool) {
	v := validityOf(a, now)
	b.WriteString("### [" + esc(a.Title) + "](" + link("a/"+strconv.FormatUint(a.ID, 10)) + ")\n\n")
	b.WriteString("**" + statusLabel(a, v) + "** · `" + a.Kind + "`")
	if showIssuer {
		b.WriteString(" · by [" + issuerName(a.Issuer) + "](" + link("i/"+a.Issuer.String()) + ")")
	} else {
		b.WriteString(" · to [" + subjectName(a.Subject) + "](" + link("u/"+a.Subject.String()) + ")")
	}
	b.WriteString(" · " + fmtDate(a.OfferedAt) + "\n\n")
}

// statusLabel combines the stored status with read-time conditions.
func statusLabel(a *Attestation, v Validity) string {
	switch v.Reason {
	case ReasonValid:
		return "Active · valid"
	case ReasonExpired:
		if a.Status == StatusPending {
			return "Offer expired"
		}
		return "Expired"
	case ReasonIssuerSuspended:
		return "Active · issuer suspended"
	}
	return a.Status.String()
}

func issuerName(addr address) string {
	if iss, ok := GetIssuer(addr); ok {
		return esc(iss.Name)
	}
	return shortAddr(addr)
}

func subjectName(addr address) string {
	if p, ok := GetProfile(addr); ok {
		return esc(p.DisplayName)
	}
	return shortAddr(addr)
}

func shortAddr(addr address) string {
	s := esc(addr.String())
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

// esc makes untrusted text inert inside Markdown: bidi/zero-width controls are
// stripped, inline-active punctuation is backslash-escaped (which also stops
// raw HTML), and table pipes and line breaks are neutralized.
func esc(s string) string {
	s = markdown.EscapeInline(markdown.StripBidiAndZeroWidth(s))
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\r", " ")
	return strings.ReplaceAll(s, "\n", " ")
}

// realmLinkBase is this realm's path without the chain domain, e.g. "/r/ns/proofpass".
var realmLinkBase = func() string {
	base := unsafe.CurrentRealm().PkgPath()
	if i := strings.IndexByte(base, '/'); i >= 0 {
		return base[i:]
	}
	return base
}()

// link builds a gnoweb-relative link into this realm.
func link(p string) string {
	base := realmLinkBase
	if p == "" {
		return base
	}
	return base + ":" + p
}

func fmtDate(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("Jan 2, 2006")
}

func fmtTime(ts int64) string {
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func queryString(q, key string) string {
	for _, kv := range strings.Split(q, "&") {
		if strings.HasPrefix(kv, key+"=") {
			return kv[len(key)+1:]
		}
	}
	return ""
}

func queryUint(q, key string) uint64 {
	n, err := strconv.ParseUint(queryString(q, key), 10, 64)
	if err != nil {
		return 0
	}
	return n
}
