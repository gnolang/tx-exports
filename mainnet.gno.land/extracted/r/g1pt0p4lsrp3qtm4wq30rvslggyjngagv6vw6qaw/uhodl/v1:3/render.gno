package uhodl

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
)

// Render draws the realm's pages in gnoweb:
//
//	""             home page with stats and the latest goals
//	"goal/<id>"    one goal, with buttons to save, withdraw or break
//	"saver/<addr>" every goal of one saver
//	"proof/<addr>" one saver's Proof of HODL, the credential other realms read
func Render(path string) string {
	path = strings.Trim(path, "/")
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case len(parts) == 2 && parts[0] == "goal":
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# Not found\n\nThat is not a goal number.\n\n[← Back home](" + homeLink() + ")"
		}
		g := getGoal(id)
		if g == nil {
			return "# Not found\n\nThere is no goal #" + parts[1] + ".\n\n[← Back home](" + homeLink() + ")"
		}
		return renderGoal(g)
	case len(parts) == 2 && parts[0] == "saver":
		return renderSaver(address(parts[1]))
	case len(parts) == 2 && parts[0] == "proof":
		return renderProof(address(parts[1]))
	case parts[0] == "json":
		return renderJSON(parts)
	}
	return "# Not found\n\n[← Back home](" + homeLink() + ")"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🔒 Uhodl\n\n")
	b.WriteString("*Lock your GNOT in a realm. Hodl till it's time.*\n\n")
	b.WriteString("Set a savings goal, lock it until a date, and save into it whenever you like. ")
	b.WriteString("The realm holds the coins: nobody can take them out early, not even you, ")
	b.WriteString("unless you break the lock and pay a 10% penalty to the savers who kept theirs.\n\n")

	b.WriteString("| 🔒 Locked now | 🎯 Active goals | 🤝 Community pool | ✅ Locks kept | 💔 Locks broken |\n")
	b.WriteString("|---|---|---|---|---|\n")
	b.WriteString("| " + fmtGnot(totalShares) + " | " + strconv.Itoa(activeCount) + " | " + fmtGnot(PoolSize()) +
		" | " + strconv.Itoa(keptCount) + " | " + strconv.Itoa(brokenCount) + " |\n\n")

	b.WriteString("## Savings plans\n\n")
	b.WriteString("Lock GNOT for a fixed term and earn a fixed return, paid from a reward pool that is funded in advance. ")
	b.WriteString("Your return is reserved the moment you deposit, so it is already in the realm.\n\n")
	b.WriteString("| Plan | Return | Example: 100 GNOT becomes | Start |\n|---|---|---|---|\n")
	for _, d := range planDays {
		r := planRates[d]
		start := "closed"
		if r > 0 && !plansPaused {
			start = "[Start](" + self.NewLink("StartPlan").AddArgs("name", "", "days", strconv.Itoa(d)).URL() + ")"
		}
		b.WriteString("| " + strconv.Itoa(d) + " days | " + fmtBps(r) + " | " + fmtGnot(100*UgnotPerGnot+100*UgnotPerGnot*r/10_000) + " | " + start + " |\n")
	}
	b.WriteString("\nReward pool: **" + fmtGnot(rewardPool) + "** available, " + fmtGnot(rewardReserved) + " reserved for savers. ")
	b.WriteString("[Fund the reward pool](" + self.NewLink("FundRewards").URL() + ")\n\n")

	b.WriteString("## Proof of HODL\n\n")
	b.WriteString("Every lock is also a public credential. Any realm can ask Uhodl, live and in the same transaction, ")
	b.WriteString("how much an address has locked and for how long, and whether it has ever broken a lock:\n\n")
	b.WriteString("```go\nuhodl.HasLocked(addr, 10_000_000, 30) // ≥ 10 GNOT locked for ≥ 30 more days?\n")
	b.WriteString("uhodl.Conviction(addr)               // GNOT-days still promised\nuhodl.Record(addr)                   // locks kept and broken, forever\n```\n\n")
	b.WriteString("No oracle, no snapshot: break a lock and every realm that checks you sees it at once. ")
	b.WriteString("See yours at `:proof/<your address>`.\n\n")

	b.WriteString("## Start a goal\n\n")
	b.WriteString("[**➕ Create a goal**](" + self.NewLink("CreateGoal").
		AddArgs("name", "", "targetGnot", "", "lockDays", "").URL() + ")")
	b.WriteString(" (name it, set a target in GNOT and a lock in days; attach GNOT to save straight away)\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Create a goal**, such as *Laptop: 50 GNOT, locked 90 days*.\n")
	b.WriteString("2. **Save** into it whenever you like. Save on consecutive days to grow your 🔥 streak. Friends can gift into your goal too.\n")
	b.WriteString("3. **When the lock ends**, withdraw everything, plus your share of the community pool.\n")
	b.WriteString("4. **Can't wait?** Break the lock early: you get 90% back, and the other 10% goes to the savers who are still holding, shared by GNOT-days promised (amount × days locked).\n\n")

	b.WriteString("## Latest goals\n\n")
	if goals.Size() == 0 {
		b.WriteString("No goals yet. Be the first saver!\n\n")
	} else {
		b.WriteString("| Goal | Saver | Saved | Progress | Unlocks | Status |\n|---|---|---|---|---|---|\n")
		n := 0
		goals.ReverseIterate("", "", func(_ string, v any) bool {
			g := v.(*Goal)
			b.WriteString("| [" + escape(g.Name) + "](" + goalLink(g.ID) + ") | " +
				saverMD(g.Owner) + " | " + fmtGnot(g.Balance) + " | " + bar(g, 10) + " | " +
				fmtDate(g.UnlockAt) + " | " + statusBadge(g) + " |\n")
			n++
			return n >= 10
		})
		b.WriteString("\n")
	}

	b.WriteString("---\n\nFind your own goals at `:saver/<your address>`. ")
	b.WriteString("Penalty " + strconv.FormatInt(PenaltyBps/100, 10) + "% · minimum deposit 0.1 GNOT · locks from " +
		strconv.Itoa(MinLockDays) + " to " + strconv.Itoa(MaxLockDays) + " days.\n")
	return b.String()
}

func renderGoal(g *Goal) string {
	now := time.Now()
	var b strings.Builder
	b.WriteString("[← Uhodl](" + homeLink() + ")\n\n")
	b.WriteString("# " + escape(g.Name) + "\n\n")
	b.WriteString("Goal #" + strconv.FormatUint(g.ID, 10) + " by " + saverMD(g.Owner) + " · " + statusBadge(g) + "\n\n")

	if g.Status == Active && g.Plan != 0 {
		b.WriteString("## " + fmtGnot(g.Balance) + " saved · earns " + fmtGnot(g.Reward) + "\n\n")
		b.WriteString(strconv.Itoa(g.Plan) + "-day plan at " + fmtBps(g.RateBps) + ". At the end you get **" + fmtGnot(g.Balance+g.Reward) + "** plus any pool bonus.\n\n")
	} else if g.Status == Active {
		b.WriteString("## " + fmtGnot(g.Balance) + " of " + fmtGnot(g.Target) + "\n\n")
		b.WriteString(lockRing(g, now) + "\n\n")
		b.WriteString("`" + bar(g, 20) + "` " + strconv.FormatInt(percent(g), 10) + "% saved (outer ring) · blue ring: time passed in the lock\n\n")
		if g.Balance >= g.Target {
			b.WriteString("🎯 **Target reached!** Keep holding until the unlock date.\n\n")
		}

		b.WriteString("| | |\n|---|---|\n")
		if now.Before(g.UnlockAt) {
			b.WriteString("| 🔒 Unlocks | " + fmtDate(g.UnlockAt) + " (in " + daysLeft(g.UnlockAt, now) + ") |\n")
		} else {
			b.WriteString("| 🔓 Unlocked | since " + fmtDate(g.UnlockAt) + " |\n")
		}
		b.WriteString("| 🔥 Streak | " + plural(g.Streak, "day") + " (best " + plural(g.BestStreak, "day") + ") |\n")
		b.WriteString("| 💰 Deposits | " + strconv.Itoa(g.Deposits) + " |\n")
		if g.Gifts > 0 {
			b.WriteString("| 🎁 Gifts | " + strconv.Itoa(g.Gifts) + " (" + fmtGnot(g.GiftTotal) + ") |\n")
		}
		b.WriteString("| 🤝 Pool bonus earned | " + fmtGnot(PendingBonus(g.ID)) + " |\n")
		b.WriteString("| 📅 Started | " + fmtDate(g.CreatedAt) + " |\n\n")

		id := strconv.FormatUint(g.ID, 10)
		if now.Before(g.UnlockAt) {
			b.WriteString("## Save\n\n")
			b.WriteString("[💰 Save 1 GNOT](" + self.NewLink("Deposit").AddArgs("id", id).SetSend("1000000ugnot").URL() + ") · ")
			b.WriteString("[💰 Save 5 GNOT](" + self.NewLink("Deposit").AddArgs("id", id).SetSend("5000000ugnot").URL() + ") · ")
			b.WriteString("[💰 Save another amount](" + self.NewLink("Deposit").AddArgs("id", id).URL() + ")\n\n")
			b.WriteString("Anyone can save into this goal, so share the link with family and friends.\n\n")

			b.WriteString("## Owner actions\n\n")
			if g.Plan == 0 {
				b.WriteString("[⏳ Extend the lock](" + self.NewLink("ExtendLock").AddArgs("id", id, "extraDays", "").URL() + ")\n\n")
			}
			penalty := g.Balance * PenaltyBps / 10_000
			b.WriteString("[💔 Break the lock early](" + self.NewLink("BreakEarly").AddArgs("id", id).URL() + "): ")
			b.WriteString("you would get " + fmtGnot(g.Balance-penalty) + " back and lose " + fmtGnot(penalty))
			if bonus := PendingBonus(g.ID); bonus > 0 {
				b.WriteString(" plus your " + fmtGnot(bonus) + " pool bonus")
			}
			if g.Reward > 0 {
				b.WriteString(", and give up the " + fmtGnot(g.Reward) + " plan return")
			}
			b.WriteString(".\n")
		} else {
			b.WriteString("## Collect\n\n")
			b.WriteString("[🔓 **Withdraw " + fmtGnot(g.Balance+PendingBonus(g.ID)+g.Reward) + "**](" +
				self.NewLink("Withdraw").AddArgs("id", id).URL() + ") (only the owner can withdraw)\n")
		}
		return b.String()
	}

	// closed goal
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| 📅 Started | " + fmtDate(g.CreatedAt) + " |\n")
	b.WriteString("| 🔒 Unlock date | " + fmtDate(g.UnlockAt) + " |\n")
	b.WriteString("| 🏁 Closed | " + fmtDate(g.ClosedAt) + " |\n")
	b.WriteString("| 🔥 Best streak | " + plural(g.BestStreak, "day") + " |\n")
	if g.Status == Withdrawn {
		b.WriteString("| ✅ Paid out | " + fmtGnot(g.PaidOut) + " saved + " + fmtGnot(g.Reward) + " plan return + " + fmtGnot(g.Bonus) + " pool bonus |\n")
	} else {
		b.WriteString("| 💔 Paid out | " + fmtGnot(g.PaidOut) + " |\n")
		b.WriteString("| 🤝 Given to the pool | " + fmtGnot(g.Penalty+g.Forfeit) + " |\n")
	}
	return b.String()
}

func renderSaver(owner address) string {
	var b strings.Builder
	b.WriteString("[← Uhodl](" + homeLink() + ")\n\n")
	b.WriteString("# Saver " + shortAddr(owner) + "\n\n")
	ids := ownerGoals(owner)
	if len(ids) == 0 {
		b.WriteString("No goals yet.\n")
		return b.String()
	}
	var locked, kept, broken int64
	b.WriteString("| Goal | Saved | Progress | Unlocks | Status |\n|---|---|---|---|---|\n")
	for i := len(ids) - 1; i >= 0; i-- {
		g := getGoal(ids[i])
		switch g.Status {
		case Active:
			locked += g.Balance
		case Withdrawn:
			kept++
		case Broken:
			broken++
		}
		b.WriteString("| [" + escape(g.Name) + "](" + goalLink(g.ID) + ") | " + fmtGnot(g.Balance) + " | " +
			bar(g, 10) + " | " + fmtDate(g.UnlockAt) + " | " + statusBadge(g) + " |\n")
	}
	b.WriteString("\n**Locked now:** " + fmtGnot(locked) + " · **Locks kept:** " + strconv.FormatInt(kept, 10) +
		" · **Locks broken:** " + strconv.FormatInt(broken, 10) + "\n\n")
	b.WriteString("[🏅 Proof of HODL](" + realmPath() + ":proof/" + owner.String() + ")\n")
	return b.String()
}

func renderProof(owner address) string {
	if !owner.IsValid() {
		return "# Not found\n\nThat is not an address.\n\n[← Back home](" + homeLink() + ")"
	}
	var b strings.Builder
	b.WriteString("[← Uhodl](" + homeLink() + ")\n\n")
	b.WriteString("# Proof of HODL\n\n")
	b.WriteString(proofCard(owner) + "\n\n")
	kept, broken, keptU, brokenU := Record(owner)
	conv := Conviction(owner)
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Saver | " + saverMD(owner) + " |\n")
	b.WriteString("| 🔒 Locked now | " + fmtGnot(LockedFor(owner, 0)) + " |\n")
	b.WriteString("| 📆 Locked 30+ more days | " + fmtGnot(LockedFor(owner, 30)) + " |\n")
	b.WriteString("| 💪 Conviction | " + strconv.FormatInt(conv, 10) + " GNOT-days · " + TierEmoji(tierFor(conv)) + " |\n")
	b.WriteString("| ✅ Locks kept | " + strconv.Itoa(kept) + " (" + fmtGnot(keptU) + ") |\n")
	b.WriteString("| 💔 Locks broken | " + strconv.Itoa(broken) + " (" + fmtGnot(brokenU) + ") |\n\n")
	b.WriteString("Tiers: 🥉 " + strconv.FormatInt(TierBronze, 10) + " · 🥈 " + strconv.FormatInt(TierSilver, 10) +
		" · 🥇 " + strconv.FormatInt(TierGold, 10) + " · 💎 " + strconv.FormatInt(TierDiamond, 10) + " GNOT-days. ")
	b.WriteString("Conviction is each active goal's balance times its days left, so it falls as locks near their end ")
	b.WriteString("and drops at once when a lock is broken.\n\n")
	b.WriteString("### Use it in your realm\n\n```go\nimport uhodl \"" + selfPkgPath + "\"\n\n")
	b.WriteString("if !uhodl.HasLocked(caller, 10_000_000, 30) {\n\tpanic(\"lock 10 GNOT for 30 days in Uhodl first\")\n}\n```\n\n")
	b.WriteString("Machine-readable: `:json/proof/" + owner.String() + "`\n")
	return b.String()
}

// --- formatting helpers ---

func homeLink() string          { return realmPath() }
func goalLink(id uint64) string { return realmPath() + ":goal/" + strconv.FormatUint(id, 10) }
func saverMD(a address) string {
	return "[" + shortAddr(a) + "](" + realmPath() + ":saver/" + a.String() + ")"
}

// self is this realm, for building transaction links; selfPath is its
// gnoweb path ("/r/..."). Both are set once in init.
var (
	self        txlink.Realm
	selfPath    string
	selfPkgPath string
)

func init(cur realm) {
	self = txlink.Realm(cur.PkgPath())
	selfAddr = cur.Address()
	selfPkgPath = cur.PkgPath()
	selfPath = strings.TrimPrefix(cur.PkgPath(), runtime.ChainDomain())
}

func realmPath() string { return selfPath }

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func statusBadge(g *Goal) string {
	switch g.Status {
	case Withdrawn:
		return "✅ kept"
	case Broken:
		return "💔 broken"
	}
	if time.Now().Before(g.UnlockAt) {
		return "🔒 locked"
	}
	return "🔓 unlocked"
}

func percent(g *Goal) int64 {
	if g.Target <= 0 {
		return 0
	}
	p := g.Balance * 100 / g.Target
	if p > 100 {
		p = 100
	}
	return p
}

func bar(g *Goal, width int) string {
	if g.Status != Active {
		return strings.Repeat("·", width)
	}
	filled := int(percent(g)) * width / 100
	return strings.Repeat("█", filled) + strings.Repeat("░", width-filled)
}

func fmtGnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	whole := u / UgnotPerGnot
	frac := u % UgnotPerGnot
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

// fmtBps formats basis points as a percentage, e.g. 250 -> "2.5%".
func fmtBps(bps int64) string {
	s := strconv.FormatInt(bps/100, 10)
	if r := bps % 100; r != 0 {
		f := strconv.FormatInt(r, 10)
		if len(f) == 1 {
			f = "0" + f
		}
		s += "." + strings.TrimRight(f, "0")
	}
	return s + "%"
}

func fmtDate(t time.Time) string { return t.UTC().Format("2 Jan 2006") }

func daysLeft(until, now time.Time) string {
	d := until.Sub(now)
	days := int((d + day - 1) / day)
	if days <= 1 {
		hours := int((d + time.Hour - 1) / time.Hour)
		if hours < 24 {
			return plural(hours, "hour")
		}
	}
	return plural(days, "day")
}

func plural(n int, unit string) string {
	if n == 1 {
		return "1 " + unit
	}
	return strconv.Itoa(n) + " " + unit + "s"
}

// escape neutralises markdown and HTML in user-supplied text.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '!', '|', '<', '>', '~':
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}
