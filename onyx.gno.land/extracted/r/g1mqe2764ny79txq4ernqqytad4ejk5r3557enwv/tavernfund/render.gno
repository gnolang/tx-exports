package tavernfund

// Render serves the gnoweb pages for TavernFund.

import (
	"strconv"
	"strings"
)

// fmtGnot renders ugnot as a GNOT amount with up to 6 decimals.
func fmtGnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	for len(fs) > 0 && fs[len(fs)-1] == '0' {
		fs = fs[:len(fs)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

// fmtTime renders a unix timestamp as a plain number (seconds since epoch).
func fmtTime(unix int64) string {
	return strconv.FormatInt(unix, 10)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# TavernFund\n\n")
	b.WriteString("Crowdfunding for the tavern. Creators open a campaign with a goal and a deadline; backers pledge test GNOT.\n\n")
	b.WriteString("- Goal reached by the deadline → `Release` pays everything to the creator.\n")
	b.WriteString("- Goal missed → every backer can `ClaimRefund` and get their pledges back.\n")
	b.WriteString("- A campaign with no pledges can be cancelled by its creator.\n\n")
	b.WriteString("All amounts are in **ugnot** on the Onyx testnet (1 GNOT = 1,000,000 ugnot). No real money is involved.\n\n")
	b.WriteString("## How to use\n\n")
	b.WriteString("```\n")
	b.WriteString("# Create a campaign (goal 10 GNOT, deadline as unix seconds)\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund\" -func CreateCampaign -args '\"My project\"' -args '\"What it is\"' -args 10000000 -args 1797388800 -send 0ugnot -gas-fee 5000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n")
	b.WriteString("# Pledge 2 GNOT to campaign #1\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund\" -func Pledge -args 1 -send 2000000ugnot -gas-fee 5000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n")
	b.WriteString("# After the deadline: release a funded campaign, or claim a refund\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund\" -func Release -args 1 ...\n")
	b.WriteString("gnokey maketx call -pkgpath \"gno.land/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund\" -func ClaimRefund -args 1 ...\n")
	b.WriteString("```\n\n")
	b.WriteString("## Campaigns\n\n")
	if len(campaigns) == 0 {
		b.WriteString("No campaigns yet. Open the first one!\n")
		return b.String()
	}
	b.WriteString("| ID | Title | Goal | Raised | Status | Deadline (unix) |\n")
	b.WriteString("|---:|---|---|---|---|---:|\n")
	now := nowUnix()
	for _, c := range campaigns {
		b.WriteString("| " + strconv.Itoa(c.ID) + " | [" + c.Title + "](/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund:" + strconv.Itoa(c.ID) + ") | " + fmtGnot(c.Goal) + " | " + fmtGnot(c.Raised) + " | " + statusOf(c, now) + " | " + fmtTime(c.Deadline) + " |\n")
	}
	b.WriteString("\nTotal raised across all campaigns: " + fmtGnot(TotalRaised()) + "\n")
	return b.String()
}

func renderCampaign(id int) string {
	c := getCampaign(id)
	if c == nil {
		return "# TavernFund\n\nCampaign not found.\n"
	}
	now := nowUnix()
	var b strings.Builder
	b.WriteString("# " + c.Title + "\n\n")
	b.WriteString(c.Description + "\n\n")
	b.WriteString("| Field | Value |\n")
	b.WriteString("|---|---|\n")
	b.WriteString("| ID | " + strconv.Itoa(c.ID) + " |\n")
	b.WriteString("| Creator | " + c.Creator.String() + " |\n")
	b.WriteString("| Goal | " + fmtGnot(c.Goal) + " |\n")
	b.WriteString("| Raised | " + fmtGnot(c.Raised) + " |\n")
	b.WriteString("| Progress | " + strconv.FormatInt(c.Raised*100/c.Goal, 10) + "% |\n")
	b.WriteString("| Status | " + statusOf(c, now) + " |\n")
	b.WriteString("| Deadline (unix) | " + fmtTime(c.Deadline) + " |\n")
	b.WriteString("| Created (unix) | " + fmtTime(c.CreatedAt) + " |\n")
	b.WriteString("\n## Pledges\n\n")
	ps := pledgesOf(id)
	if len(ps) == 0 {
		b.WriteString("No pledges yet.\n")
	} else {
		b.WriteString("| Backer | Amount | Refunded |\n")
		b.WriteString("|---|---|:---:|\n")
		for _, p := range ps {
			ref := "no"
			if p.Refunded {
				ref = "yes"
			}
			b.WriteString("| " + p.Backer.String() + " | " + fmtGnot(p.Amount) + " | " + ref + " |\n")
		}
	}
	b.WriteString("\n[Back to all campaigns](/r/g1mqe2764ny79txq4ernqqytad4ejk5r3557enwv/tavernfund) \n")
	return b.String()
}

// Render is the gnoweb entrypoint.
func Render(path string) string {
	if path == "" || path == "/" {
		return renderHome()
	}
	id, err := strconv.Atoi(strings.TrimPrefix(path, "/"))
	if err != nil || getCampaign(id) == nil {
		return "# TavernFund\n\nCampaign not found.\n"
	}
	return renderCampaign(id)
}
