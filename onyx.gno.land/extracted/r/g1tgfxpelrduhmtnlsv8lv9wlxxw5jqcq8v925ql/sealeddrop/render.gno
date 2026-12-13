package sealeddrop

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
)

const helperURL = "https://sealed-drop.vercel.app"

// Render serves the gnoweb pages:
//
//	""             home: stats, desks, open bounties, latest drops
//	"desk/<h>"     a desk, its key and its track record
//	"drop/<id>"    a drop and its receipt
//	"bounty/<id>"  a bounty
//	"receipt/<fp>" look up a drop by receipt fingerprint
//	"how"          how it works and the threat model
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "" || path == "/":
		return renderHome()
	case parts[0] == "how":
		return renderHow()
	case len(parts) == 2 && parts[0] == "desk":
		return renderDesk(parts[1])
	case len(parts) == 2 && parts[0] == "drop":
		return renderDrop(parts[1])
	case len(parts) == 2 && parts[0] == "bounty":
		return renderBounty(parts[1])
	case len(parts) == 2 && parts[0] == "receipt":
		id := FindByFingerprint(parts[1])
		if id == 0 {
			return "# Receipt not found\n\nNo drop has fingerprint `" + safe(parts[1]) + "`.\n\n[Home](" + base() + ")\n"
		}
		return renderDrop(strconv.Itoa(id))
	}
	return "# 404\n\n[Home](" + base() + ")\n"
}

func base() string {
	return "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")
}

func fn(name string) string {
	return base() + "$help&func=" + name
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Sealed Drop\n\n")
	sb.WriteString("**Anonymous whistleblower drops with on-chain bounties.**\n\n")
	sb.WriteString("*Whistleblowers encrypt evidence on their phone, the chain timestamps a hash of it, and journalists publicly verify or reject what they receive. Submit from a fresh account: the submitting address is public ([limits](" + base() + ":how)).*\n\n")
	sb.WriteString(ufmt.Sprintf("**%d** desks | **%d** drops | **%d** bounties | **%s** escrowed | **%s** paid to sources\n\n",
		desks.Size(), dropCount, bountyCount, gnot(escrowed), gnot(paidOut)))
	sb.WriteString("[How it works](" + base() + ":how) | [Encrypt a drop](" + helperURL + ") | [Open a desk](" + fn("RegisterDesk") + ") | [File a drop](" + fn("SubmitDrop") + ")\n\n")

	sb.WriteString("## Desks\n\n")
	if desks.Size() == 0 {
		sb.WriteString("No desks yet.\n\n")
	} else {
		sb.WriteString("| Desk | Drops | Verified | Rejected | Pending |\n|---|---|---|---|---|\n")
		desks.Iterate("", "", func(_ string, v any) bool {
			d := v.(*Desk)
			sb.WriteString(ufmt.Sprintf("| [%s](%s:desk/%s) | %d | %d | %d | %d |\n",
				d.Handle, base(), d.Handle, d.Drops, d.Verified, d.Rejected, d.Drops-d.Verified-d.Rejected))
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## Open bounties\n\n")
	open := 0
	now := time.Now()
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		if b.Escrow.AcceptsDrops(now) {
			open++
			sb.WriteString(ufmt.Sprintf("- [#%d %s](%s:bounty/%d) by **%s**, %s, closes %s\n",
				b.ID, b.Title, base(), b.ID, b.Desk, gnot(b.Escrow.Amount), b.Escrow.Deadline.UTC().Format("2006-01-02 15:04 UTC")))
		}
		return open >= 10
	})
	if open == 0 {
		sb.WriteString("None right now.\n")
	}

	sb.WriteString("\n## Latest drops\n\n")
	if dropCount == 0 {
		sb.WriteString("No drops yet.\n")
	} else {
		n := 0
		drops.ReverseIterate("", "", func(_ string, v any) bool {
			dr := v.(*Drop)
			sb.WriteString(ufmt.Sprintf("- [#%d %s](%s:drop/%d) to **%s** %s\n", dr.ID, dr.Title, base(), dr.ID, dr.Desk, badge(dr.Status)))
			n++
			return n >= 15
		})
	}
	return sb.String()
}

func renderDesk(handle string) string {
	v := desks.Get(handle)
	if v == nil {
		return "# Unknown desk\n\n[Home](" + base() + ")\n"
	}
	d := v.(*Desk)
	var sb strings.Builder
	sb.WriteString("# Desk: " + d.Handle + "\n\n")
	if d.Bio != "" {
		sb.WriteString("> " + d.Bio + "\n\n")
	}
	sb.WriteString("- owner: `" + d.Owner.String() + "`\n")
	sb.WriteString("- opened: " + d.Created.UTC().Format("2006-01-02") + "\n")
	sb.WriteString(ufmt.Sprintf("- track record: %d drops, %d verified, %d rejected, %d pending\n\n", d.Drops, d.Verified, d.Rejected, d.Drops-d.Verified-d.Rejected))
	sb.WriteString("### Encryption key\n\nEncrypt to this key on the [helper page](" + helperURL + "/#desk=" + d.Handle + "):\n\n```\n" + d.PubKey + "\n```\n\n")
	sb.WriteString("### Drops\n\n")
	n := 0
	drops.ReverseIterate("", "", func(_ string, v any) bool {
		dr := v.(*Drop)
		if dr.Desk == handle {
			sb.WriteString(ufmt.Sprintf("- [#%d %s](%s:drop/%d) %s\n", dr.ID, dr.Title, base(), dr.ID, badge(dr.Status)))
			n++
		}
		return n >= 50
	})
	if n == 0 {
		sb.WriteString("No drops yet.\n")
	}
	sb.WriteString("\n### Bounties\n\n")
	m := 0
	bounties.ReverseIterate("", "", func(_ string, v any) bool {
		b := v.(*Bounty)
		if b.Desk == handle {
			sb.WriteString(ufmt.Sprintf("- [#%d %s](%s:bounty/%d) %s, %s\n", b.ID, b.Title, base(), b.ID, gnot(b.Escrow.Amount), b.Escrow.State.String()))
			m++
		}
		return m >= 20
	})
	if m == 0 {
		sb.WriteString("None.\n")
	}
	return sb.String()
}

func renderDrop(idStr string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil {
		return "# Bad drop id\n"
	}
	v := drops.Get(pad(id))
	if v == nil {
		return "# Unknown drop\n\n[Home](" + base() + ")\n"
	}
	dr := v.(*Drop)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Drop #%d: %s\n\n", dr.ID, dr.Title))
	sb.WriteString("- desk: [" + dr.Desk + "](" + base() + ":desk/" + dr.Desk + ")\n")
	sb.WriteString("- status: " + badge(dr.Status) + "\n")
	if dr.Status != StatusPending {
		sb.WriteString("- desk note: " + dr.Note + " (" + dr.ReviewedAt.UTC().Format("2006-01-02 15:04 UTC") + ")\n")
	}
	if dr.BountyID != 0 {
		sb.WriteString(ufmt.Sprintf("- filed for: [bounty #%d](%s:bounty/%d)\n", dr.BountyID, base(), dr.BountyID))
	}
	sb.WriteString("- encrypted file: " + dr.Link + "\n")
	sb.WriteString("- submitted by: `" + dr.Submitter.String() + "` (a throwaway account is recommended)\n")
	if dr.Proven {
		sb.WriteString("- source proven: yes, by payout address `" + dr.ProvenBy.String() + "`\n")
	} else {
		sb.WriteString("- source proven: not yet\n")
	}
	sb.WriteString("\n## Receipt\n\n" + dr.Receipt.Markdown())
	sb.WriteString("\nCheck it: download the file, sha256 it on the [helper page](" + helperURL + "/#verify), and compare with `content` above. The fingerprint is sha256 of `" + safe(dr.Receipt.Canonical()) + "`.\n")
	return sb.String()
}

func renderBounty(idStr string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil {
		return "# Bad bounty id\n"
	}
	v := bounties.Get(pad(id))
	if v == nil {
		return "# Unknown bounty\n\n[Home](" + base() + ")\n"
	}
	b := v.(*Bounty)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Bounty #%d: %s\n\n", b.ID, b.Title))
	if b.Brief != "" {
		sb.WriteString("> " + b.Brief + "\n\n")
	}
	sb.WriteString("- desk: [" + b.Desk + "](" + base() + ":desk/" + b.Desk + ")\n")
	sb.WriteString("- reward: " + gnot(b.Escrow.Amount) + " (held by this realm)\n")
	sb.WriteString("- state: **" + b.Escrow.State.String() + "**\n")
	sb.WriteString("- drops accepted until: " + b.Escrow.Deadline.UTC().Format("2006-01-02 15:04 UTC") + "\n")
	if b.Escrow.Winner != "" {
		sb.WriteString("- winning drop: [#" + b.Escrow.Winner + "](" + base() + ":drop/" + b.Escrow.Winner + ")\n")
	}
	sb.WriteString(ufmt.Sprintf("\n### Drops filed (%d)\n\n", len(b.Drops)))
	for _, did := range b.Drops {
		dv := drops.Get(pad(did))
		if dv == nil {
			continue
		}
		dr := dv.(*Drop)
		sb.WriteString(ufmt.Sprintf("- [#%d %s](%s:drop/%d) %s\n", dr.ID, dr.Title, base(), dr.ID, badge(dr.Status)))
	}
	sb.WriteString("\nFile against this bounty with [SubmitDrop](" + fn("SubmitDrop") + ") and `bountyID` = " + strconv.Itoa(b.ID) + ".\n")
	return sb.String()
}

func renderHow() string {
	return "# How Sealed Drop works\n\n" +
		"1. **A desk opens.** A journalist generates an encryption keypair on the [helper page](" + helperURL + "). The private key stays on their phone. They call `RegisterDesk` with the public key.\n" +
		"2. **A source encrypts.** On the helper page the source picks the desk, encrypts the file in the browser (X25519 + XSalsa20-Poly1305 sealed box), and gets three things: the ciphertext file, its sha256, and a commitment to a fresh random secret bound to a payout address.\n" +
		"3. **The source uploads the ciphertext** anywhere (IPFS, Arweave, any https host) and calls `SubmitDrop` from a throwaway account. The chain stores the hash, the link and the commitment, and issues a receipt fingerprint.\n" +
		"4. **The desk reviews.** It downloads, checks the hash, decrypts locally, and calls `VerifyDrop` or `RejectDrop` with a public note. Every desk's track record is public.\n" +
		"5. **Bounties.** A desk can escrow ugnot with `PostBounty`. It awards a verified drop with `AwardBounty`, and the source collects with `ClaimReward` by revealing the secret from the payout address. Unawarded bounties can be refunded 72h after the deadline.\n\n" +
		"## What is and is not private\n\n" +
		"- Private: the file contents (only the desk key can decrypt), the secret, and the payout address until a claim.\n" +
		"- Public: the submitting address, the hash, the link, timing. Use a fresh account; do not fund it from an exchange account in your name.\n" +
		"- Not provided: zero-knowledge anonymity. This is integrity and accountability, not a mixer.\n"
}

func badge(status string) string {
	switch status {
	case StatusVerified:
		return "**[verified]**"
	case StatusRejected:
		return "*[rejected]*"
	}
	return "[pending]"
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func safe(s string) string {
	return strings.NewReplacer("`", "'", "\n", " ", "|", "/").Replace(s)
}
