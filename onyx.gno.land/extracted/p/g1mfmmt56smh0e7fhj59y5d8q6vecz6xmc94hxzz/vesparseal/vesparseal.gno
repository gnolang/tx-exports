// Package vesparseal provides embeddable Markdown security trust marks
// for Gno.land realms protected by a Vespar bug bounty escrow.
package vesparseal

import (
	"strconv"
	"strings"
)

const (
	// UGNOTPerGNOT is the number of micro-GNOT in 1 GNOT.
	UGNOTPerGNOT = 1_000_000
	// DefaultEscrowPath is the canonical Vespar escrow realm path on Onyx Testnet.
	DefaultEscrowPath = "/r/g1mfmmt56smh0e7fhj59y5d8q6vecz6xmc94hxzz/vespar"
)

// Badge describes a protocol's live Vespar escrow status for Markdown rendering.
type Badge struct {
	ProtocolName    string
	BountyID        uint64
	LockedUGNOT     int64
	PaidOnTime      uint64
	Active          bool
	EscrowRealmPath string
}

// StatusLabel returns a concise human-readable trust status for a bounty escrow.
func StatusLabel(lockedUGNOT int64, active bool) string {
	if !active || lockedUGNOT <= 0 {
		return "UNFUNDED"
	}
	return "ESCROW VERIFIED"
}

// FormatGNOT formats micro-GNOT as a clean decimal GNOT string (e.g. 2500000 -> "2.5 GNOT").
func FormatGNOT(ugnot int64) string {
	whole := ugnot / UGNOTPerGNOT
	frac := ugnot % UGNOTPerGNOT
	if frac < 0 {
		frac = -frac
	}
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}

	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// BountyLink builds the gnoweb path to a specific bounty on the Vespar escrow realm.
func BountyLink(escrowRealmPath string, bountyID uint64) string {
	base := strings.TrimSpace(escrowRealmPath)
	if base == "" {
		base = DefaultEscrowPath
	}
	return base + ":bounty/" + strconv.FormatUint(bountyID, 10)
}

// RenderInlineBadge renders a compact one-line Markdown trust badge suitable for tables or headers.
func RenderInlineBadge(b Badge) string {
	status := StatusLabel(b.LockedUGNOT, b.Active)
	link := BountyLink(b.EscrowRealmPath, b.BountyID)
	return "[**Vespar · " + status + "** · " + FormatGNOT(b.LockedUGNOT) + " locked](" + link + ")"
}

// RenderSeal renders a full embeddable Markdown security card that any Gno.land realm
// can include inside its own Render() output.
func RenderSeal(b Badge) string {
	status := StatusLabel(b.LockedUGNOT, b.Active)
	link := BountyLink(b.EscrowRealmPath, b.BountyID)
	name := strings.TrimSpace(b.ProtocolName)
	if name == "" {
		name = "Protected Protocol"
	}

	var sb strings.Builder
	sb.WriteString("> **Vespar Security Seal — " + status + "**\n")
	sb.WriteString(">\n")
	sb.WriteString("> - **Program:** " + name + " (Bounty #" + strconv.FormatUint(b.BountyID, 10) + ")\n")
	sb.WriteString("> - **Locked Escrow:** **" + FormatGNOT(b.LockedUGNOT) + "** (7-day anti-rug timelock)\n")
	sb.WriteString("> - **Paid On Time:** " + strconv.FormatUint(b.PaidOnTime, 10) + " verified payout(s)\n")
	sb.WriteString("> - **Submit Private SHA-256 Proof:** [Open on Vespar](" + link + ")\n")
	return sb.String()
}
