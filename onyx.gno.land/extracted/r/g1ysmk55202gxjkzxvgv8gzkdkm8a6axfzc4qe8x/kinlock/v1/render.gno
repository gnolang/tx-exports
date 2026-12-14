package kinlock

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the gnoweb dashboard. Every page is read-only; actions are
// links that open a pre-filled transaction for the visitor's wallet.
//
//	""                    home
//	c/{id}                circle dashboard
//	c/{id}/r/{rid}        one request
//	c/{id}/check/{cid}    "prove it's you" status (share it during the call)
//	u/{address}           circles an address belongs to
//	audit                 balance invariant
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 1 && parts[0] == "audit":
		return "# Audit\n\n" + sanitize.InlineCode(Audit()) + "\n\nOK means every circle balance is fully backed by coins the realm holds.\n"
	case len(parts) == 2 && parts[0] == "u":
		return renderUser(address(parts[1]))
	}
	if len(parts) < 2 || parts[0] != "c" {
		return notFound()
	}
	id, err := strconv.ParseUint(parts[1], 10, 64)
	if err != nil {
		return notFound()
	}
	c, ok := getCircle(id)
	if !ok {
		return notFound()
	}
	switch {
	case len(parts) == 2:
		return renderCircle(c)
	case len(parts) == 4 && parts[2] == "r":
		rid, err := strconv.ParseUint(parts[3], 10, 64)
		if err != nil {
			return notFound()
		}
		if v, ok := treeGet(c.Requests, padID(rid)); ok {
			return renderRequest(c, v.(*Request))
		}
	case len(parts) == 4 && parts[2] == "check":
		cid, err := strconv.ParseUint(parts[3], 10, 64)
		if err != nil {
			return notFound()
		}
		if v, ok := treeGet(c.Checks, padID(cid)); ok {
			return renderCheck(c, v.(*Check))
		}
	}
	return notFound()
}

func notFound() string {
	return "# Not found\n\n[Back to Kinlock](" + home() + ")\n"
}

// home is the gnoweb URL prefix of this realm, e.g. "/r/<ns>/kinlock/v1:".
func home() string {
	return strings.TrimPrefix(realmPath, "gno.land") + ":"
}

func circleLink(c *Circle) string {
	return home() + "c/" + idStr(c.ID)
}

// ---------------------------------------------------------------------------

func renderHome() string {
	out := "# Kinlock\n\n"
	out += "### A family money pot that a voice-clone scammer can't drain.\n\n"
	out += "AI can copy your son's voice from a few seconds of audio. The scam is always the same: " +
		"*an emergency, a secret, and a new account to send money to.* Kinlock makes the last part impossible.\n\n"
	out += "1. **Money only goes to a family member's own wallet.** There is no \"send to this account\" button. Look for one in the source: it doesn't exist.\n"
	out += "2. **Big requests wait and need a second family member.** Anyone in the family can veto, or freeze everything.\n"
	out += "3. **Prove it's you.** On a suspicious call, start a check. The real person confirms with their wallet. A cloned voice can't.\n\n"
	out += "## Stats\n\n"
	out += "| Circles | Members | GNOT protected | Paid to family | Checks confirmed | Requests vetoed |\n"
	out += "|---|---|---|---|---|---|\n"
	out += ufmt.Sprintf("| %d | %d | %s | %s | %d | %d |\n\n",
		nextCircleID, statMembers, gnot(totalBalance), gnot(statPaidOut), statChecksOK, statVetoes)
	out += "## Start\n\n"
	out += "- [Create a family circle](" + txlink.NewLink("CreateCircle").AddArgs("name", "", "handle", "", "preset", "default").URL() + ") " +
		"(rules: up to 5 GNOT paid instantly, 10 GNOT a day; more needs 1 approval and a 6 hour wait)\n"
	out += "- [Create a demo circle](" + txlink.NewLink("CreateCircle").AddArgs("name", "", "handle", "", "preset", "demo").URL() + ") (2 minute waits, for trying it out)\n"
	out += "- Find your circles: `" + home() + "u/<your address>`\n\n"
	if nextCircleID > 0 {
		out += "## Recent circles\n\n"
		n := 0
		circles.ReverseIterate("", "", func(_ string, v any) bool {
			c := v.(*Circle)
			out += ufmt.Sprintf("- [%s](%s): %d members\n", sanitize.InlineText(c.Name), circleLink(c), activeMemberCount(c))
			n++
			return n >= 10
		})
		out += "\n"
	}
	out += "[Audit balances](" + home() + "audit)\n"
	return out
}

func renderUser(addr address) string {
	if !addr.IsValid() {
		return notFound()
	}
	out := "# Circles of " + sanitize.InlineCode(addr.String()) + "\n\n"
	ids := CirclesOf(addr)
	if len(ids) == 0 {
		return out + "Not a member of any circle yet.\n"
	}
	for _, id := range ids {
		if c, ok := getCircle(id); ok {
			out += ufmt.Sprintf("- [%s](%s)\n", sanitize.InlineText(c.Name), circleLink(c))
		}
	}
	return out
}

// ---------------------------------------------------------------------------

func renderCircle(c *Circle) string {
	now := time.Now()
	cid := idStr(c.ID)
	out := "# " + sanitize.InlineText(c.Name) + "\n\n"
	if c.Frozen(now) {
		out += "> **FROZEN.** No payouts until " + fmtTime(c.FrozenUntil) + ". " +
			"[Propose unfreeze](" + txlink.NewLink("ProposeUnfreeze").AddArgs("circleID", cid).URL() + ")\n\n"
	}
	if c.InSetup(now) {
		out += "> Setup open until " + fmtTime(c.SetupUntil) + ": the admin can invite members directly. " +
			"After that, new members need another member's approval.\n\n"
	}
	out += "## Balance: " + gnot(c.Balance) + "\n\n"
	out += "[Deposit 1 GNOT](" + txlink.NewLink("Deposit").AddArgs("circleID", cid).SetSend("1000000ugnot").URL() + ") · "
	out += "[Ask for money](" + txlink.NewLink("RequestWithdraw").AddArgs("circleID", cid, "amount", "", "reason", "").URL() + ") · "
	out += "[Freeze everything](" + txlink.NewLink("Freeze").AddArgs("circleID", cid).URL() + ")\n\n"

	out += "## Rules\n\n" + rulesText(c) + "\n"

	out += "## Family\n\n| Member | Wallet | Role | Prove it's you |\n|---|---|---|---|\n"
	c.MembersByID.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Member)
		if m.Active {
			out += ufmt.Sprintf("| @%s | %s | %s | [Ask @%s](%s) |\n",
				m.Handle, sanitize.InlineCode(short(m.Addr)), m.Role.String(), m.Handle,
				txlink.NewLink("StartCheck").AddArgs("circleID", cid, "target", m.Addr.String()).URL())
		}
		return false
	})
	out += "\n[Invite someone](" + txlink.NewLink("InviteMember").AddArgs("circleID", cid, "newAddr", "", "handle", "").URL() + ")"
	out += " · [Join (if invited)](" + txlink.NewLink("Join").AddArgs("circleID", cid).URL() + ")\n\n"

	pending := ""
	recent := ""
	n := 0
	c.Requests.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*Request)
		if r.StatusAt(now) == StatusPending {
			pending += requestLine(c, r, now)
		} else if n < 10 {
			recent += requestLine(c, r, now)
			n++
		}
		return false
	})
	out += "## Waiting for the family\n\n"
	if pending == "" {
		out += "Nothing pending.\n\n"
	} else {
		out += pending + "\n"
	}

	checks := ""
	k := 0
	c.Checks.ReverseIterate("", "", func(_ string, v any) bool {
		ch := v.(*Check)
		checks += ufmt.Sprintf("- [Check #%d](%s/check/%d): @%s asked @%s: %s\n",
			ch.ID, circleLink(c), ch.ID, ch.Asker.Handle, ch.Target.Handle, checkBadge(ch.StatusAt(now)))
		k++
		return k >= 5
	})
	if checks != "" {
		out += "## Prove-it's-you checks\n\n" + checks + "\n"
	}
	if recent != "" {
		out += "## Recent requests\n\n" + recent + "\n"
	}

	out += "## Activity\n\n"
	for i := len(c.Log) - 1; i >= 0 && i >= len(c.Log)-20; i-- {
		e := c.Log[i]
		out += ufmt.Sprintf("- %s · @%s %s\n", fmtTime(e.At), e.Actor, sanitize.InlineText(e.Text))
	}
	return out
}

func rulesText(c *Circle) string {
	p := c.Policy
	approvals := "1 other family member approves"
	if p.ApprovalsRequired > 1 {
		approvals = ufmt.Sprintf("%d other family members approve", p.ApprovalsRequired)
	}
	return ufmt.Sprintf("- Up to **%s** at a time (and %s a day per person) is paid instantly.\n"+
		"- Anything more is paid only after %s and a **%s** wait.\n"+
		"- New members, removals and rule changes wait **%s**; moving someone to a new wallet waits **%s**.\n"+
		"- A freeze stops payouts for **%s**. Prove-it's-you checks expire after **%s**.\n"+
		"- Money is **always** paid to the requester's own registered wallet.\n",
		gnot(p.SmallLimit), gnot(p.DailyCap), approvals, dur(p.CoolOff),
		dur(p.GovCoolOff), dur(p.AddressChangeCoolOff), dur(p.FreezeDuration), dur(p.CheckTTL))
}

func requestLine(c *Circle, r *Request, now time.Time) string {
	return ufmt.Sprintf("- [#%d](%s/r/%d) %s · @%s · %s\n",
		r.ID, circleLink(c), r.ID, describe(r), r.Requester.Handle, statusText(c, r, now))
}

func describe(r *Request) string {
	switch r.Kind {
	case KindWithdraw:
		s := "**" + gnot(r.Amount) + "** to @" + r.Requester.Handle + "'s own wallet"
		if r.Reason != "" {
			s += ": " + sanitize.InlineText(r.Reason)
		}
		return s
	case KindAddMember:
		return "add **@" + r.NewHandle + "** (" + sanitize.InlineCode(short(r.NewAddr)) + ")"
	case KindRemoveMember:
		return "remove **@" + r.Target.Handle + "**"
	case KindChangeAddress:
		return "move **@" + r.Target.Handle + "** to new wallet " + sanitize.InlineCode(short(r.NewAddr))
	case KindChangePolicy:
		return "change the rules"
	case KindUnfreeze:
		return "unfreeze payouts"
	}
	return r.Kind.String()
}

func statusText(c *Circle, r *Request, now time.Time) string {
	st := r.StatusAt(now)
	switch st {
	case StatusPending:
		s := ufmt.Sprintf("approvals %d/%d", countApprovals(c, r), requiredApprovals(c, r))
		if now.Before(r.UnlockAt) {
			s += " · unlocks in " + dur(r.UnlockAt.Sub(now))
		} else {
			s += " · cool-off over"
		}
		return s
	case StatusExecuted:
		if r.Fast {
			return "paid instantly"
		}
		return "done"
	case StatusVetoed:
		return "vetoed by @" + r.VetoedBy.Handle
	}
	return st.String()
}

func renderRequest(c *Circle, r *Request) string {
	now := time.Now()
	cid := idStr(c.ID)
	rid := idStr(r.ID)
	out := ufmt.Sprintf("# Request #%d: %s\n\n[%s](%s)\n\n", r.ID, r.Kind.String(), sanitize.InlineText(c.Name), circleLink(c))
	out += "- **What:** " + describe(r) + "\n"
	out += "- **Asked by:** @" + r.Requester.Handle + "\n"
	out += "- **Status:** " + statusText(c, r, now) + "\n"
	out += "- **Created:** " + fmtTime(r.CreatedAt) + "\n"
	if r.Kind == KindWithdraw {
		out += "- **Pays to:** " + sanitize.InlineCode(r.Requester.Addr.String()) + " (the requester's registered wallet; nobody can change this)\n"
	}
	if r.Kind == KindChangePolicy && r.NewPolicy != nil {
		tmp := &Circle{Policy: *r.NewPolicy}
		out += "\n### Proposed rules\n\n" + rulesText(tmp)
	}
	approvers := ""
	r.Approvals.Iterate("", "", func(k string, _ any) bool {
		id, _ := strconv.ParseUint(k, 10, 64)
		if m, ok := memberByID(c, id); ok {
			approvers += " @" + m.Handle
		}
		return false
	})
	if approvers != "" {
		out += "- **Approved by:**" + approvers + "\n"
	}
	if r.StatusAt(now) == StatusPending {
		out += "\n### Actions\n\n"
		out += "[Approve](" + txlink.NewLink("Approve").AddArgs("circleID", cid, "reqID", rid).URL() + ") · "
		out += "[Veto](" + txlink.NewLink("Veto").AddArgs("circleID", cid, "reqID", rid).URL() + ") · "
		out += "[Execute](" + txlink.NewLink("Execute").AddArgs("circleID", cid, "reqID", rid).URL() + ") · "
		out += "[Cancel (requester)](" + txlink.NewLink("Cancel").AddArgs("circleID", cid, "reqID", rid).URL() + ")\n\n"
		if r.Kind == KindWithdraw {
			out += "> Got a call about this? Before approving, " +
				"[ask @" + r.Requester.Handle + " to prove it's them](" +
				txlink.NewLink("StartCheck").AddArgs("circleID", cid, "target", r.Requester.Addr.String()).URL() + ").\n"
		}
	}
	return out
}

func renderCheck(c *Circle, ch *Check) string {
	now := time.Now()
	out := ufmt.Sprintf("# Prove it's you: check #%d\n\n[%s](%s)\n\n", ch.ID, sanitize.InlineText(c.Name), circleLink(c))
	out += "@" + ch.Asker.Handle + " asked **@" + ch.Target.Handle + "** to confirm with their own wallet.\n\n"
	switch ch.StatusAt(now) {
	case CheckConfirmed:
		out += "## ✅ Confirmed by @" + ch.Target.Handle + " at " + fmtTime(ch.ConfirmedAt) + "\n\n"
		out += "The person holding @" + ch.Target.Handle + "'s wallet confirmed. " +
			"Still: money should only ever move through Kinlock, to their own wallet.\n"
	case CheckPending:
		out += "## ⏳ Waiting for @" + ch.Target.Handle + " (expires in " + dur(ch.ExpiresAt.Sub(now)) + ")\n\n"
		out += "**@" + ch.Target.Handle + ":** [Confirm it's me](" +
			txlink.NewLink("ConfirmCheck").AddArgs("circleID", idStr(c.ID), "checkID", idStr(ch.ID)).URL() + ")\n\n"
		out += "Refresh this page. If you are on a call, ask them to confirm now.\n"
	case CheckExpired:
		out += "## ❌ Not confirmed. Do not send money.\n\n"
		out += "@" + ch.Target.Handle + " did not confirm with their wallet in time. " +
			"If someone on the phone claims to be them, hang up and call them back on a number you know. " +
			"Consider [freezing the circle](" + txlink.NewLink("Freeze").AddArgs("circleID", idStr(c.ID)).URL() + ").\n"
	}
	return out
}

func checkBadge(s CheckStatus) string {
	switch s {
	case CheckConfirmed:
		return "✅ confirmed"
	case CheckPending:
		return "⏳ waiting"
	}
	return "❌ not confirmed"
}

// ---------------------------------------------------------------------------

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

func fmtTime(t time.Time) string {
	return t.UTC().Format("02 Jan 15:04 UTC")
}

// dur renders a duration in words: "6 hours", "2 min", "1 day 3 hours".
func dur(d time.Duration) string {
	if d <= 0 {
		return "0 min"
	}
	days := int64(d / (24 * time.Hour))
	hours := int64(d % (24 * time.Hour) / time.Hour)
	mins := int64(d % time.Hour / time.Minute)
	secs := int64(d % time.Minute / time.Second)
	var parts []string
	if days > 0 {
		parts = append(parts, plural(days, "day"))
	}
	if hours > 0 {
		parts = append(parts, plural(hours, "hour"))
	}
	if mins > 0 && days == 0 {
		parts = append(parts, ufmt.Sprintf("%d min", mins))
	}
	if len(parts) == 0 {
		return ufmt.Sprintf("%d sec", secs)
	}
	return strings.Join(parts, " ")
}

func plural(n int64, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return ufmt.Sprintf("%d %ss", n, word)
}
