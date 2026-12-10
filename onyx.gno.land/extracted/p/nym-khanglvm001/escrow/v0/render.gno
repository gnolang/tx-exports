package escrow

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// FormatGNOT renders ugnot as an exact decimal amount, e.g. 1500000 ->
// "1.5 GNOT". Integer math only.
func FormatGNOT(ugnot int64) string {
	sign := ""
	if ugnot < 0 {
		sign = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	s := groupThousands(strconv.FormatInt(whole, 10))
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		s += "." + strings.TrimRight(f, "0")
	}
	return sign + s + " GNOT"
}

func groupThousands(s string) string {
	if len(s) <= 3 {
		return s
	}
	var b strings.Builder
	lead := len(s) % 3
	if lead > 0 {
		b.WriteString(s[:lead])
	}
	for i := lead; i < len(s); i += 3 {
		if b.Len() > 0 {
			b.WriteString(",")
		}
		b.WriteString(s[i : i+3])
	}
	return b.String()
}

// Percent returns floor(part/total*100), clamped to 0..100, without
// overflowing for amounts near the int64 limit.
func Percent(part, total int64) int {
	if total <= 0 || part <= 0 {
		return 0
	}
	if part >= total {
		return 100
	}
	var p int64
	if total > maxInt64/100 {
		p = part / (total / 100)
	} else {
		p = part * 100 / total
	}
	if p > 99 {
		p = 99 // part < total, so never claim 100%
	}
	return int(p)
}

// ProgressBar renders "██████░░░░ 60%".
func ProgressBar(part, total int64, width int) string {
	if width < 1 {
		width = 10
	}
	pct := Percent(part, total)
	filled := pct * width / 100
	return strings.Repeat("█", filled) + strings.Repeat("░", width-filled) + " " + strconv.Itoa(pct) + "%"
}

// IconName is the gnoweb icon for a milestone state.
func (s MilestoneStatus) IconName() string {
	switch s {
	case MilestonePending:
		return "circle"
	case MilestoneSubmitted:
		return "clock"
	case MilestoneDisputed:
		return "warning-circle"
	case MilestoneReleased:
		return "check-circle"
	case MilestoneRefunded:
		return "undo"
	}
	return "info-circle"
}

// IconName is the gnoweb icon for a vault state.
func (s VaultStatus) IconName() string {
	switch s {
	case VaultOpen:
		return "unlock"
	case VaultActive:
		return "loader"
	case VaultCompleted:
		return "check-circle"
	case VaultCancelled:
		return "close-circle"
	case VaultClawedBack:
		return "undo"
	}
	return "info-circle"
}

// Icon renders a gnoweb icon tag. Pass a label when the icon stands alone,
// so screen readers announce it; pass "" when text next to it names the state.
func Icon(name, label string) string {
	if label == "" {
		return `<gno-icon name="` + name + `" />`
	}
	return `<gno-icon name="` + name + `" label="` + label + `" />`
}

// Badge is the icon plus the bold state name.
func (s VaultStatus) Badge() string { return Icon(s.IconName(), "") + " **" + s.String() + "**" }

// Badge is the icon plus the state name.
func (s MilestoneStatus) Badge() string { return Icon(s.IconName(), "") + " " + s.String() }

// Track renders the milestone path as a row of state icons joined by
// chevrons, each labelled for screen readers.
func Track(v *Vault) string {
	parts := make([]string, len(v.Milestones))
	for i, m := range v.Milestones {
		parts[i] = Icon(m.Status.IconName(), "Milestone "+strconv.Itoa(i+1)+" "+m.Status.String())
	}
	return strings.Join(parts, " "+Icon("chevron-right", "")+" ")
}

// QuorumMeter renders approvals against the quorum, e.g. "▰▰▱ 2/3".
func QuorumMeter(approvals, quorum int) string {
	if approvals > quorum {
		approvals = quorum
	}
	return strings.Repeat("▰", approvals) + strings.Repeat("▱", quorum-approvals) +
		" " + strconv.Itoa(approvals) + "/" + strconv.Itoa(quorum)
}

// Waterfall renders the payout schedule as a Markdown table. The cumulative
// column shows how much of the vault has been paid once each milestone is
// released.
func Waterfall(v *Vault) string {
	var b strings.Builder
	b.WriteString("| # | Milestone | Payout | Cumulative | Status |\n")
	b.WriteString("|---|---|---:|---|---|\n")
	var cum int64
	for i, m := range v.Milestones {
		if m.Amount > 0 && cum <= maxInt64-m.Amount {
			cum += m.Amount
		} else {
			cum = maxInt64
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + sanitize.TableCell(m.Title) + " | " +
			FormatGNOT(m.Amount) + " | `" + ProgressBar(cum, v.Total, 10) + "` | " + m.Status.Badge() + " |\n")
	}
	return b.String()
}

// ShortAddr shortens an address for tables: "g1abcdef…wxyz".
func ShortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// FormatRemaining renders the time left until deadline, e.g. "3d 4h left".
func FormatRemaining(deadline, now time.Time) string {
	if !now.Before(deadline) {
		return "deadline passed"
	}
	d := deadline.Sub(now)
	days := int64(d / (24 * time.Hour))
	hours := int64((d % (24 * time.Hour)) / time.Hour)
	mins := int64((d % time.Hour) / time.Minute)
	switch {
	case days > 0:
		return strconv.FormatInt(days, 10) + "d " + strconv.FormatInt(hours, 10) + "h left"
	case hours > 0:
		return strconv.FormatInt(hours, 10) + "h " + strconv.FormatInt(mins, 10) + "m left"
	}
	return strconv.FormatInt(mins, 10) + "m left"
}

// SafeText escapes user text for inline Markdown.
func SafeText(s string) string { return sanitize.InlineText(s) }

// SafeCell escapes user text for a Markdown table cell.
func SafeCell(s string) string { return sanitize.TableCell(s) }

// ProofLink renders an http(s) proof as a link and anything else as text.
func ProofLink(proof string) string {
	if proof == "" {
		return "—"
	}
	if strings.HasPrefix(proof, "https://") || strings.HasPrefix(proof, "http://") {
		if u := sanitize.URL(proof); u != "" {
			label := proof
			if len(label) > 60 {
				label = label[:57] + "..."
			}
			return "[" + sanitize.InlineText(label) + "](" + u + ")"
		}
	}
	return sanitize.InlineText(proof)
}
