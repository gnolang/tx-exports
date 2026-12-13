package promisebond

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the zero-frontend gnoweb UI.
// Paths: "" home, "pact/<id>", "profile/<address>".
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 2 && parts[0] == "pact" {
		id, err := strconv.Atoi(parts[1])
		if err == nil && id > 0 {
			if v := pacts.Get(pactKey(id)); v != nil {
				return renderPact(v.(*Pact))
			}
		}
		return "# Pact not found\n\n[Back home](" + home() + ")"
	}
	if len(parts) == 2 && parts[0] == "profile" {
		return renderProfile(address(parts[1]))
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Bond Your Promise, Build Your Name\n\n")
	sb.WriteString("**Lock GNOT behind a commitment. Keep it and build public standing; break it and compensate the person who relied on you.**\n\n")
	sb.WriteString("Testnet realm. The maker funds the bond, a distinct verifier checks proof, and a distinct counterparty receives the bond if the promise breaks. The realm takes no fee.\n\n")
	sb.WriteString("[Create a pact](" + call("CreatePact") + ")\n\n")
	sb.WriteString("Pacts created: **" + strconv.Itoa(pactSeq) + "** · Currently locked: **" + gnot(totalLocked) + "**\n\n")

	if pactSeq == 0 {
		sb.WriteString("_No pacts yet._\n")
		return sb.String()
	}

	sb.WriteString("## Latest pacts\n\n")
	sb.WriteString("| ID | Promise | Maker | Bond | Status |\n|---|---|---|---|---|\n")
	shown := 0
	pacts.ReverseIterate("", "", func(_ string, v any) bool {
		if shown >= 20 {
			return true
		}
		p := v.(*Pact)
		sb.WriteString("| [" + strconv.Itoa(p.ID) + "](" + page("pact/"+strconv.Itoa(p.ID)) + ") | " +
			sanitize.TableCell(p.Title) + " | `" + short(p.Maker) + "` | " + gnot(p.BondUgnot) + " | " + p.Status.String() + " |\n")
		shown++
		return false
	})
	return sb.String()
}

func renderPact(p *Pact) string {
	var sb strings.Builder
	id := strconv.Itoa(p.ID)
	sb.WriteString("[← All pacts](" + home() + ")\n\n")
	sb.WriteString("# " + sanitize.InlineText(p.Title) + "\n\n")
	sb.WriteString("**Status: " + p.Status.String() + "**\n\n")
	sb.WriteString("| Field | Value |\n|---|---|\n")
	sb.WriteString("| Maker | `" + p.Maker.String() + "` |\n")
	sb.WriteString("| Verifier | `" + p.Verifier.String() + "` |\n")
	sb.WriteString("| Counterparty | `" + p.Counterparty.String() + "` |\n")
	sb.WriteString("| Bond | " + gnot(p.BondUgnot) + " |\n")
	sb.WriteString("| Deadline | " + time.Unix(p.DeadlineUnix, 0).UTC().Format(time.RFC822) + " |\n")
	sb.WriteString("| Terms | " + sanitize.TableCell(p.Terms) + " |\n")
	if p.ProofHash != "" {
		sb.WriteString("| Proof hash | " + sanitize.InlineCode(p.ProofHash) + " |\n")
		sb.WriteString("| Proof URI | " + sanitize.TableCell(p.ProofURI) + " |\n")
	}
	if p.ClosedUnix != 0 {
		sb.WriteString("| Payout to | `" + p.PayoutTo.String() + "` |\n")
	}
	sb.WriteString("\n[Makers public record](" + page("profile/"+p.Maker.String()) + ")\n\n")

	switch p.Status {
	case StatusOpen:
		sb.WriteString("### Actions\n\n")
		sb.WriteString("- Maker: [Submit proof](" + call("SubmitProof", "id", id) + ")\n")
		sb.WriteString("- Maker or verifier: [Approve cancellation](" + call("ApproveCancel", "id", id) + ")\n")
		sb.WriteString("- After deadline with no proof: [Claim timeout](" + call("ClaimTimeout", "id", id) + ")\n")
	case StatusProofSubmitted:
		sb.WriteString("### Actions\n\n")
		sb.WriteString("- Verifier: [Fulfil and return bond](" + call("Fulfil", "id", id) + ")\n")
		sb.WriteString("- Verifier: [Declare breach](" + call("Breach", "id", id) + ")\n")
		sb.WriteString("- Maker or verifier: [Approve cancellation](" + call("ApproveCancel", "id", id) + ")\n")
	}
	return sb.String()
}

func renderProfile(who address) string {
	kept, broken, cancelled, timedOut, bonded, returned, forfeited := GetProfile(who)
	var sb strings.Builder
	sb.WriteString("[← All pacts](" + home() + ")\n\n")
	sb.WriteString("# Public promise record\n\n")
	sb.WriteString(sanitize.InlineCode(who.String()) + "\n\n")
	sb.WriteString("| Kept | Broken | Cancelled | Timed out |\n|---|---|---|---|\n")
	sb.WriteString("| " + strconv.Itoa(kept) + " | " + strconv.Itoa(broken) + " | " +
		strconv.Itoa(cancelled) + " | " + strconv.Itoa(timedOut) + " |\n\n")
	sb.WriteString("Bonded: **" + gnot(bonded) + "** · Returned: **" + gnot(returned) +
		"** · Forfeited: **" + gnot(forfeited) + "**\n")
	return sb.String()
}

func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		for len(f) < 6 {
			f = "0" + f
		}
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func prefix() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

func home() string { return prefix() }

func page(sub string) string { return prefix() + ":" + sub }

func call(fn string, kv ...string) string {
	q := url.Values{}
	for i := 0; i+1 < len(kv); i += 2 {
		q.Add(kv[i], kv[i+1])
	}
	link := prefix() + "$help&func=" + fn
	if enc := q.Encode(); enc != "" {
		link += "&" + enc
	}
	return link
}
