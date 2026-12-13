package backed

// The public pages on gnoweb. Everything the app shows about money and rights
// can be checked here without the app.

import (
	"encoding/base64"
	"strconv"
	"strings"
	"time"
)

// Render serves "", "campaign/<id>", "pass/<id>", "drop/<id>" and
// "wallet/<address>".
func Render(path string) string {
	head, rest, _ := strings.Cut(path, "/")
	switch head {
	case "":
		return renderHome()
	case "campaign":
		return renderCampaign(parseID(rest))
	case "pass":
		return renderPass(parseID(rest))
	case "drop":
		return renderDrop(parseID(rest))
	case "wallet":
		return renderWallet(address(rest))
	}
	return "# Not found\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Backed\n\nReward-based crowdfunding on Gno.land. Unaudited hackathon build: use small amounts.\n\n")
	b.WriteString("**" + num(lastCampaign) + "** campaigns · **" + num(lastPledge) + "** passes · **" + gnot(totalRaised) +
		"** GNOT contributed · **" + gnot(held) + "** GNOT held in the realm\n\n")
	if lastCampaign == 0 {
		return b.String() + "No campaigns yet.\n"
	}
	b.WriteString("| # | Campaign | Model | Raised / goal | State |\n|---|---|---|---|---|\n")
	campaigns.ReverseIterateByOffset(0, 30, func(_ string, v any) bool {
		c := v.(*campaign)
		b.WriteString("| " + num(c.id) + " | [" + md(c.title) + "](" + link("campaign/"+num(c.id)) + ") | " + modelName(c.model) +
			" | " + gnot(c.raised+c.matched) + " / " + gnot(c.goal) + " GNOT | " + c.state() + " |\n")
		return false
	})
	return b.String()
}

func renderCampaign(id uint64) string {
	c := mustCampaign(id)
	var b strings.Builder
	b.WriteString("# " + md(c.title) + "\n\n" + md(c.summary) + "\n\n")
	b.WriteString("- State: **" + c.state() + "**\n- Model: " + modelName(c.model) + " — " + modelRule(c.model) + "\n")
	b.WriteString("- Raised: **" + gnot(c.raised+c.matched) + "** of " + gnot(c.goal) + " GNOT from " + itoa(c.backers.Size()) + " addresses\n")
	if m := c.match; m != nil {
		b.WriteString("- Matching: " + md(m.name) + " adds one for one up to " + gnot(m.budget) + " GNOT (" + gnot(m.used) + " used)\n")
	}
	b.WriteString("- Deadline: " + date(c.deadline) + "\n- Creator: " + c.creator.String() + "\n- Recipient: " + c.recipient.String() + "\n")
	if c.refunded > 0 {
		b.WriteString("- Refunded: " + gnot(c.refunded) + " GNOT\n")
	}
	if c.withdrawn > 0 {
		b.WriteString("- Withdrawn by recipient: " + gnot(c.withdrawn) + " GNOT\n")
	}
	b.WriteString("\n## Tiers\n\n| Tier | Price | Issued | Perks |\n|---|---|---|---|\n")
	for _, t := range c.tiers {
		supply := "unlimited"
		if t.supply > 0 {
			supply = itoa(t.supply)
		}
		b.WriteString("| " + md(t.name) + " | " + gnot(t.price) + " GNOT | " + itoa(t.minted) + " of " + supply + " | " + md(t.perks) + " |\n")
	}
	b.WriteString("\n## Story\n\n" + md(c.story) + "\n")
	if len(c.drops) > 0 {
		b.WriteString("\n## Reward drops\n\n")
		for _, did := range c.drops {
			d := mustDrop(did)
			b.WriteString("- [" + md(d.title) + "](" + link("drop/"+num(d.id)) + ") — " + itoa(d.claimed) + " of " + itoa(d.eligible) + " passes claimed " + md(d.symbol) + "\n")
		}
	}
	if c.passes.Size() > 0 {
		b.WriteString("\n## Latest passes\n\n| Pass | Tier | Amount | Backer | Status |\n|---|---|---|---|---|\n")
		n := 0
		c.passes.ReverseIterate("", "", func(_ string, v any) bool {
			p := mustPledge(v.(uint64))
			b.WriteString("| [" + num(p.id) + "](" + link("pass/"+num(p.id)) + ") | " + md(c.tiers[p.tier].name) + " | " + gnot(p.amount) +
				" GNOT | " + p.backer.String() + " | " + p.status(c) + " |\n")
			n++
			return n >= 15
		})
	}
	if len(c.updates) > 0 {
		b.WriteString("\n## Updates\n\n")
		for i := len(c.updates) - 1; i >= 0; i-- {
			u := c.updates[i]
			b.WriteString("### " + md(u.title) + "\n\n" + date(u.at) + "\n\n" + md(u.body) + "\n\n")
		}
	}
	return b.String()
}

func renderPass(id uint64) string {
	p := mustPledge(id)
	c := mustCampaign(p.campaign)
	t := c.tiers[p.tier]
	return "# Pass " + num(p.id) + "\n\n![Backed pass](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(PassSVG(id))) + ")\n\n" +
		"- Campaign: [" + md(c.title) + "](" + link("campaign/"+num(c.id)) + ")\n" +
		"- Tier: " + md(t.name) + " No. " + itoa(p.edition) + "\n" +
		"- Contribution: " + gnot(p.amount) + " GNOT at block " + i64(p.height) + "\n" +
		"- Original backer: " + p.backer.String() + "\n" +
		"- Current holder: " + ownerOf(p.id).String() + "\n" +
		"- Status: **" + p.status(c) + "**\n"
}

func renderDrop(id uint64) string {
	d := mustDrop(id)
	c := mustCampaign(d.campaign)
	var b strings.Builder
	b.WriteString("# " + md(d.title) + "\n\nReward drop for [" + md(c.title) + "](" + link("campaign/"+num(c.id)) + ")\n\n")
	b.WriteString("- Token: " + md(d.symbol) + " (`" + d.token + "`)\n")
	b.WriteString("- Pool funded: " + i64(d.pool) + " base units, " + i64(d.paid) + " claimed, " + i64(d.returned) + " returned\n")
	b.WriteString("- Eligible passes: " + itoa(d.eligible) + " issued up to pass " + num(d.snapshot) + "; " + itoa(d.claimed) + " claimed\n")
	b.WriteString("- Claim deadline: " + date(d.deadline) + "\n")
	b.WriteString("- Rules: the current holder of an eligible pass claims once. Unclaimed tokens return to the creator after the deadline.\n\n")
	b.WriteString("| Tier | Reward per pass |\n|---|---|\n")
	for i, v := range d.perTier {
		b.WriteString("| " + md(c.tiers[i].name) + " | " + i64(v) + " |\n")
	}
	return b.String()
}

func renderWallet(a address) string {
	if !a.IsValid() {
		return "# Not an address\n"
	}
	var b strings.Builder
	b.WriteString("# Passes held by " + a.String() + "\n\n")
	n := 0
	owned.ReverseIterate(a.String()+"/", a.String()+"0", func(_ string, v any) bool {
		p := mustPledge(v.(uint64))
		c := mustCampaign(p.campaign)
		b.WriteString("- [Pass " + num(p.id) + "](" + link("pass/"+num(p.id)) + ") — " + md(c.tiers[p.tier].name) + ", " + md(c.title) +
			", " + gnot(p.amount) + " GNOT, " + p.status(c) + "\n")
		n++
		return n >= 50
	})
	if n == 0 {
		b.WriteString("None.\n")
	}
	return b.String()
}

func modelName(m string) string {
	switch m {
	case ModelGoal:
		return "All or nothing"
	case ModelCharity:
		return "Charity"
	}
	return "Flexible"
}

func modelRule(m string) string {
	if m == ModelGoal {
		return "the realm holds contributions; the recipient is paid only if the goal is met by the deadline, otherwise each backer takes a refund"
	}
	return "each contribution goes straight to the recipient and is not refundable"
}

// link points at another page of this realm on gnoweb.
func link(sub string) string { return webPath + ":" + sub }

func parseID(s string) uint64 {
	n, err := strconv.ParseUint(s, 10, 64)
	if err != nil {
		panic("not found")
	}
	return n
}

func date(unix int64) string { return time.Unix(unix, 0).UTC().Format("2 Jan 2006, 15:04 UTC") }

// md keeps user text from becoming markup.
func md(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '|', '!', '~', '>':
			b.WriteByte('\\')
			b.WriteRune(r)
		case '<':
			b.WriteString("&lt;")
		case '\n':
			b.WriteString("\n\n")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
