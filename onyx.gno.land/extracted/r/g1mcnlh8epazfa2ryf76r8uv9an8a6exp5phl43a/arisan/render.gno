package arisan

import "strconv"

// Render renders the realm for gnoweb.
//   - ""     : list all circles
//   - "<id>" : detail of one circle
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 {
		return "# Arisan\n\n404 — unknown circle.\n"
	}
	c, ok := circles[uint64(id)]
	if !ok {
		return "# Arisan\n\n404 — unknown circle.\n"
	}
	return renderCircle(c)
}

func renderHome() string {
	out := "# Arisan — rotating savings circles in GNOT\n\n"
	out += "Every round each member contributes a fixed amount; the whole pot goes to one member, rotating in join order, until everyone has received the pot once.\n\n"
	if len(circles) == 0 {
		return out + "No circles yet.\n"
	}
	out += "## Circles\n\n"
	for _, id := range circleIDs() {
		c := circles[id]
		out += "- [" + c.Name + "](/" + strconv.FormatUint(id, 10) + ") — " + c.Status.String() +
			" — " + formatGnot(c.Contribution) + "/round — " +
			strconv.Itoa(len(c.Members)) + "/" + strconv.Itoa(c.MaxMembers) + " members\n"
	}
	return out
}

func renderCircle(c *Circle) string {
	out := "# " + c.Name + "\n\n"
	out += "- Status: " + c.Status.String() + "\n"
	out += "- Contribution: " + formatGnot(c.Contribution) + " per round\n"
	out += "- Round duration: " + c.RoundDuration.String() + "\n"
	out += "- Current round: " + strconv.Itoa(c.CurrentRound) + " of " + strconv.Itoa(len(c.Members)) + "\n"
	out += "- Current pot: " + formatGnot(c.RoundPot) + "\n"
	out += "- Total paid out: " + formatGnot(c.TotalPaidOut) + "\n\n"
	out += "## Members\n\n"
	for i, m := range c.Members {
		mark := ""
		if c.Status == StatusActive && c.Contributed[m] {
			mark = " (contributed this round)"
		}
		out += strconv.Itoa(i) + ". " + m.String() + mark + " — missed " + strconv.Itoa(c.Missed[m]) + " round(s)\n"
	}
	out += "\n## Rounds\n\n"
	for r := 1; r < c.CurrentRound; r++ {
		recipient := c.Recipients[r]
		if recipient == address("") {
			out += strconv.Itoa(r) + ". no payout (nobody contributed)\n"
		} else {
			out += strconv.Itoa(r) + ". " + formatGnot(c.Payouts[r]) + " → " + recipient.String() + "\n"
		}
	}
	return out
}

// formatGnot renders an amount in ugnot as GNOT (1 GNOT = 1_000_000 ugnot).
func formatGnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
