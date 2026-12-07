package backstop

import (
	"chain/banker"
	"chain"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nym-backstop001/meter/v2"
	"gno.land/p/nym-backstop001/solvency/v1"
	"gno.land/r/gnoland/wugnot"
)

// Render is the gnoweb UI (SPEC §13). Routes:
//
//	""                    Solvency Board
//	vault/<path>          vault page (path with or without "gno.land/")
//	policy/<id>           policy receipt
//	u/<address>           an account's deposits, policies and shares
//	latch/<path>          incident receipt
func Render(path string) string {
	route, query := path, url.Values{}
	if i := strings.Index(path, "?"); i >= 0 {
		route = path[:i]
		query, _ = url.ParseQuery(path[i+1:])
	}
	switch {
	case route == "":
		return renderBoard(query)
	case strings.HasPrefix(route, "vault/"):
		return renderVault(vaultArg(route[len("vault/"):]), query)
	case strings.HasPrefix(route, "latch/"):
		return renderLatch(vaultArg(route[len("latch/"):]))
	case strings.HasPrefix(route, "policy/"):
		return renderPolicy(route[len("policy/"):])
	case strings.HasPrefix(route, "u/"):
		return renderUser(route[len("u/"):])
	}
	return nav() + "# Not found\n\nNo page at " + quoted(route) + ". Go back to the [Solvency Board](" + webSelf + ").\n"
}

const (
	selfPath = "gno.land/r/nym-backstop001/backstop/v3"
	webSelf  = "/r/nym-backstop001/backstop/v3"
	pageSize = 20
	userMax  = 50 // rows per section on the account page

	wugnotPath = "gno.land/r/gnoland/wugnot"
)

// txl builds action links for Backstop itself. txlink's default resolves the
// *calling* realm, which would be wrong when a vault embeds Badge or Render.
var txl = txlink.Realm(selfPath)

// ---- board ----

func renderBoard(q url.Values) string {
	var sb strings.Builder
	sb.WriteString("# Backstop · Solvency Board\n\n")
	sb.WriteString("**Deposit cover for gno.land contracts. When the chain proves a contract holds less than it owes, anyone can trigger the payout and anyone can claim it.**\n\n")
	sb.WriteString("- **Holds** is the contract's real GNOT balance, read from the bank.\n")
	sb.WriteString("- **Owes** is what depositors put in, from Backstop's own ledger. A depositor's balance falls only in a transaction that depositor signs, so a sweep, bug or exploit can't hide.\n")
	sb.WriteString("- Below the payout line, **anyone** can trigger the pool and earn a tip. Each covered depositor's payout is then fixed, and anyone can send the claim.\n\n")

	page := intArg(q, "page", 1)
	total := listings.Size()
	sb.WriteString("## Covered contracts\n\n")
	if total == 0 {
		sb.WriteString("_No contracts listed yet. See [list your contract](#list-your-contract)._\n\n")
	} else {
		var rows strings.Builder
		var triggerable []*Listing
		rows.WriteString("| Contract | Backing | Holds / Owes | Pool |\n|---|---|---|---|\n")
		i := 0
		listings.Iterate("", "", func(_ string, v any) bool {
			i++
			if i <= (page-1)*pageSize {
				return false
			}
			if i > page*pageSize {
				return true
			}
			l := v.(*Listing)
			bps := BackingBps(l.Path)
			phase := l.Pool.Phase
			if IsTriggerable(l.Path) {
				phase = "**TRIGGERABLE**"
				triggerable = append(triggerable, l)
			} else if phase != PhaseOpen {
				phase = "[" + phase + "](" + latchURL(l.Path) + ")"
			}
			rows.WriteString("| [" + l.Name + "](" + vaultURL(l.Path) + ") | " + meter.Small(bps, l.Params.ThresholdBps) + " " + meter.Pct(bps) +
				" | " + holdsOwes(holdsOf(l.Path), l.OwesTotal) + " | " + phase + " |\n")
			return false
		})
		// Banners cover this page only, so the board never scans every listing.
		for _, l := range triggerable {
			sb.WriteString("> **TRIGGERABLE:** [" + l.Name + "](" + vaultURL(l.Path) + ") by `" + namespace(l.Path) + "` is at " + meter.Pct(BackingBps(l.Path)) +
				", below its " + meter.Pct(l.Params.ThresholdBps) + " payout line. [" + triggerCTA(l.Pool) + "](" + txl.Call("Trigger", "vault", l.Path) + ")\n\n")
		}
		sb.WriteString(rows.String())
		sb.WriteString("\nListing names are unique plain text. Open a contract to see its full package path, pool and cover.\n\n" + pager(webSelf+":", page, total) + "\n")
	}

	sb.WriteString("## Watched contracts (no cover)\n\n")
	sb.WriteString("Measured without hooks, to show the meter on real contracts.\n\n")
	sb.WriteString("| Contract | Backing | Holds / Owes |\n|---|---|---|\n")
	wh, wo := wugnotHoldsOwes()
	wb := solvency.BackingBps(wh, wo)
	sb.WriteString("| [wugnot](/r/gnoland/wugnot) (Owes = total supply) | " + meter.Small(wb, 5000) + " " + meter.Pct(wb) + " | " + holdsOwes(wh, wo) + " |\n\n")

	sb.WriteString("## How it works\n\n")
	sb.WriteString("1. **A vault lists itself** and reports every deposit and withdrawal through two hooks. Backstop checks each deposit against the coins actually sent and the vault's real balance, and a withdrawal can only lower the signer's own balance.\n")
	sb.WriteString("2. **Underwriters** supply GNOT to a vault's pool and earn the premiums. **Depositors** buy cover up to their verified deposit.\n")
	sb.WriteString("3. **If Holds/Owes falls below the payout line**, anyone calls `Trigger`. The pool latches irreversibly, snapshots the loss and pays the caller a tip. Each policy then claims `min(cover, deposit) × loss × pool ratio`.\n\n")
	sb.WriteString("There are no admin functions, and `Trigger` and `Claim` never call vault code.\n\n")
	sb.WriteString("## List your contract\n\n" + integrationSnippet() + "\n")
	sb.WriteString("Look up any account: `" + webSelf + ":u/<address>`\n")
	return sb.String()
}

func wugnotHoldsOwes() (int64, int64) {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(wugnotPath), denom), wugnot.TotalSupply()
}

// ---- vault ----

func renderVault(vault string, q url.Values) string {
	v := listings.Get(vault)
	if v == nil {
		return nav() + "# Unknown contract\n\n" + quoted(vault) + " is not listed on Backstop.\n"
	}
	l := v.(*Listing)
	p := l.Pool
	holds := holdsOf(vault)
	bps := solvency.BackingBps(holds, l.OwesTotal)
	thr := l.Params.ThresholdBps

	var sb strings.Builder
	sb.WriteString(nav())
	sb.WriteString("# " + l.Name + "\n\n")
	sb.WriteString("[`" + vault + "`](" + strings.TrimPrefix(vault, "gno.land") + ") · preset `" + l.Params.Preset + "` · listed " + fmtTime(l.CreatedAt) + "\n\n")
	sb.WriteString(meter.Large(bps, thr) + "\n\n")
	sb.WriteString("## " + headline(bps, thr) + "\n\n")
	sb.WriteString("| Holds (bank balance) | Owes (Backstop ledger) | Depositors |\n|---|---|---|\n")
	sb.WriteString("| " + meter.Gnot(holds) + " | " + meter.Gnot(l.OwesTotal) + " | " + strconv.Itoa(l.Depositor) + " |\n\n")

	if IsTriggerable(vault) {
		sb.WriteString("> **This contract is below its payout line.** [" + triggerCTA(p) + "](" + txl.Call("Trigger", "vault", vault) +
			"). Anyone can send it; the latch fixes the loss for every covered depositor.\n\n")
	}
	if p.Phase != PhaseOpen {
		msg := "> **Pool latched** at block " + strconv.FormatInt(p.LatchedHeight, 10)
		if p.Phase == PhaseSettled {
			msg += " and **settled** at block " + strconv.FormatInt(p.SettledHeight, 10)
		}
		sb.WriteString(msg + ". See the [incident receipt](" + latchURL(vault) + ").\n\n")
	}

	sb.WriteString("## Cover pool\n\n")
	sb.WriteString("| Phase | Pool coins | NAV | Outstanding cover | Available | Rate | Policies |\n|---|---|---|---|---|---|---|\n")
	sb.WriteString("| " + p.Phase + " | " + meter.Gnot(p.Coins) + " | " + meter.Gnot(navOf(p)) + " | " + meter.Gnot(p.OutstandingCover) + " | " +
		meter.Gnot(available(l)) + " | " + meter.PctFine(l.Params.RateBpsPerYear) + "/yr | " + strconv.Itoa(p.PolicyCount) + " |\n\n")

	sb.WriteString("## Act\n\n")
	if p.Phase == PhaseOpen {
		sb.WriteString(quoteSection(l, q))
		sb.WriteString("**Underwrite.** [Supply GNOT to this pool](" + txl.NewLink("Supply").AddArgs("vault", vault).SetSend("10000000ugnot").URL() +
			"). You receive shares at NAV and earn the premiums. Exits wait " + fmtDur(l.Params.Cooldown) + " and stay liable meanwhile: [request exit](" +
			txl.Call("RequestWithdraw", "vault", vault, "shares", "") + "), then [withdraw](" + txl.Call("Withdraw", "vault", vault, "requestID", "") + ").\n\n")
		sb.WriteString("**Keep it fresh.** [Poke](" + txl.Call("Poke", "vault", vault) + ") expires old policies and books earned premium. Anyone can call it.\n\n")
	} else if p.Phase == PhaseLatched {
		closes := p.LatchedAt.Add(l.Params.ClaimWindow)
		sb.WriteString("**Claim.** Each policy that was active at the latch can be claimed from its receipt page until " + fmtTime(closes) + ". Look yours up under `" + webSelf + ":u/<address>`.\n\n")
		sb.WriteString("**Settle.** After the window, [settle the pool](" + txl.Call("Settle", "vault", vault) + ") to return unclaimed reserve to underwriters.\n\n")
	} else {
		sb.WriteString("The pool is settled. Underwriters can [withdraw](" + txl.Call("Withdraw", "vault", vault, "requestID", "") + ") matured exit requests.\n\n")
	}

	sb.WriteString("## Rules (fixed at listing, no admin)\n\n")
	sb.WriteString("| Payout line | Cover activates after | Underwriter exit cooldown | Claim window | Term | Max active policies |\n|---|---|---|---|---|---|\n")
	sb.WriteString("| " + meter.Pct(thr) + " backing | " + fmtDur(l.Params.ActivationDelay) + " | " + fmtDur(l.Params.Cooldown) + " | " + fmtDur(l.Params.ClaimWindow) +
		" | " + strconv.Itoa(l.Params.MinDays) + "–" + strconv.Itoa(l.Params.MaxDays) + " days | " + strconv.Itoa(MaxPoliciesPerAccount) + " per account |\n\n")

	sb.WriteString("## Recent activity\n\n")
	if len(l.Recent) == 0 {
		sb.WriteString("_Nothing yet._\n\n")
	} else {
		sb.WriteString("| Block | What | Who | Amount in Backstop |\n|---|---|---|---|\n")
		for i := len(l.Recent) - 1; i >= 0; i-- {
			a := l.Recent[i]
			sb.WriteString("| " + strconv.FormatInt(a.Height, 10) + " | " + activityLabel(a) + " | " + userLink(a.Who) + " | " + meter.Gnot(a.Amount) + " |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("## Show this on your contract\n\nCall `backstop.Badge(\"" + vault + "\")` in your `Render`:\n\n> " + Badge(vault) + "\n")
	return sb.String()
}

func quoteSection(l *Listing, q url.Values) string {
	days := intArg(q, "days", 30)
	cover := intArg(q, "cover", 10)
	if days < l.Params.MinDays {
		days = l.Params.MinDays
	}
	if days > l.Params.MaxDays {
		days = l.Params.MaxDays
	}
	if cover < 1 {
		cover = 1
	}
	amount := int64(cover) * 1_000_000
	premium := solvency.Premium(amount, l.Params.RateBpsPerYear, days)
	base := vaultURL(l.Path) + "?"
	var sb strings.Builder
	sb.WriteString("**Buy cover.** Cover is capped by your verified deposit and only sold while the contract is fully backed. It activates after " + fmtDur(l.Params.ActivationDelay) + ".\n\n")
	sb.WriteString("Quote: **" + meter.Gnot(amount) + " for " + strconv.Itoa(days) + " days costs " + meter.Gnot(premium) + "** (" + strconv.FormatInt(premium, 10) + " ugnot). ")
	sb.WriteString("[Buy this cover](" + txl.NewLink("BuyCover").AddArgs("vault", l.Path, "amount", strconv.FormatInt(amount, 10), "days", strconv.Itoa(days)).
		SetSend(strconv.FormatInt(premium, 10)+"ugnot").URL() + ")\n\n")
	sb.WriteString("Other quotes:")
	for _, c := range []int{10, 50, 100} {
		for _, d := range []int{7, 30, 90} {
			if d < l.Params.MinDays || d > l.Params.MaxDays {
				continue
			}
			sb.WriteString(" [" + strconv.Itoa(c) + " GNOT / " + strconv.Itoa(d) + "d](" + base + "cover=" + strconv.Itoa(c) + "&days=" + strconv.Itoa(d) + ")")
		}
	}
	sb.WriteString(". Or edit the URL: `?cover=<GNOT>&days=<n>`.\n\n")
	return sb.String()
}

func headline(bps, thr int64) string {
	switch {
	case bps >= solvency.BpsDenom:
		return meter.Pct(bps) + " backed: holds everything it owes"
	case bps >= thr:
		return meter.Pct(bps) + " backed: short, but above the " + meter.Pct(thr) + " payout line"
	default:
		return meter.Pct(bps) + " backed: below the " + meter.Pct(thr) + " payout line"
	}
}

func activityLabel(a Activity) string {
	switch a.Kind {
	case "deposit":
		return "deposited"
	case "withdraw":
		if a.Reported > a.Amount {
			return "**reported " + meter.Gnot(a.Reported) + " withdrawn**; only the signer's own balance counts"
		}
		return "withdrew"
	case "supply":
		return "supplied to the pool"
	case "exit":
		return "underwriter exit"
	case "cover":
		return "[bought cover #" + strconv.FormatUint(a.Ref, 10) + "](" + policyURL(a.Ref) + ")"
	case "trigger":
		return "**triggered the pool** (tip)"
	case "claim":
		return "[claim paid on #" + strconv.FormatUint(a.Ref, 10) + "](" + policyURL(a.Ref) + ")"
	case "settle":
		return "settled (reserve returned)"
	}
	return a.Kind
}

// ---- latch ----

func renderLatch(vault string) string {
	v := listings.Get(vault)
	if v == nil {
		return nav() + "# Unknown contract\n\n" + quoted(vault) + " is not listed on Backstop.\n"
	}
	l := v.(*Listing)
	p := l.Pool
	var sb strings.Builder
	sb.WriteString(nav())
	sb.WriteString("# Incident receipt · " + l.Name + "\n\n")
	if p.Phase == PhaseOpen {
		sb.WriteString("No incident. The pool is open and the contract is at " + meter.Pct(BackingBps(vault)) + ". [Back to the contract](" + vaultURL(vault) + ")\n")
		return sb.String()
	}
	closes := p.LatchedAt.Add(l.Params.ClaimWindow)
	sb.WriteString(meter.Large(p.BackingAtLatch, l.Params.ThresholdBps) + "\n\n")
	sb.WriteString("Latched at **block " + strconv.FormatInt(p.LatchedHeight, 10) + "** (" + fmtTime(p.LatchedAt) + ") by " + userLink(p.TriggeredBy) +
		", who earned a " + meter.Gnot(p.TipPaid) + " tip.\n\n")
	sb.WriteString("## At the latch\n\n")
	sb.WriteString("| Item | Value |\n|---|---|\n")
	sb.WriteString("| Backing at latch | " + meter.PctFine(p.BackingAtLatch) + " (payout line " + meter.Pct(l.Params.ThresholdBps) + ") |\n")
	sb.WriteString("| Loss | " + meter.PctFine(p.LossBps) + " of each covered deposit |\n")
	ratio := meter.PctFine(p.PoolRatioBps)
	if p.PoolRatioBps >= solvency.BpsDenom {
		ratio += " (claims paid in full)"
	} else {
		ratio += " (pool smaller than the loss; claims scaled down)"
	}
	sb.WriteString("| Pool ratio | " + ratio + " |\n")
	sb.WriteString("| Claims paid | " + strconv.Itoa(p.Claims) + " (" + meter.Gnot(p.PaidOut) + ") |\n")
	sb.WriteString("| Reserved for remaining claims | " + meter.Gnot(p.Reserved) + " |\n")
	if time.Now().After(closes) {
		sb.WriteString("| Claim window | closed " + fmtTime(closes) + " |\n")
	} else {
		sb.WriteString("| Claim window | open until " + fmtTime(closes) + " |\n")
	}
	if p.Phase == PhaseSettled {
		sb.WriteString("| Phase | settled at block " + strconv.FormatInt(p.SettledHeight, 10) + "; unclaimed policies are void |\n\n")
	} else {
		sb.WriteString("| Phase | " + p.Phase + " |\n\n")
	}
	sb.WriteString("## How claims are paid\n\n")
	sb.WriteString("Each eligible policy is paid `min(cover, deposit at latch) × " + meter.PctFine(p.LossBps) + " × " + meter.PctFine(min64(p.PoolRatioBps, solvency.BpsDenom)) + "`.\n\n")
	sb.WriteString("The latch can't be undone: coins sent to the contract afterwards don't change these numbers.\n")
	return sb.String()
}

// ---- policy ----

func renderPolicy(arg string) string {
	id, err := strconv.ParseUint(arg, 10, 64)
	if err != nil || !policies.Has(pid(id)) {
		return nav() + "# Unknown policy\n\nNo policy " + quoted(arg) + ".\n"
	}
	pol := mustPolicy(id)
	l := mustListing(pol.Vault)
	p := l.Pool
	now := time.Now()
	var sb strings.Builder
	sb.WriteString(nav())
	sb.WriteString("# Policy #" + strconv.FormatUint(id, 10) + " · [" + l.Name + "](" + vaultURL(pol.Vault) + ")\n\n")
	sb.WriteString("**Status: " + policyStatus(pol, l, now) + "**\n\n")
	sb.WriteString("## Details\n\n")
	sb.WriteString("| Item | Value |\n|---|---|\n")
	sb.WriteString("| Owner | " + userLink(pol.Owner) + " |\n")
	sb.WriteString("| Cover | " + meter.Gnot(pol.Cover) + " |\n")
	sb.WriteString("| Premium paid | " + meter.Gnot(pol.Premium) + " |\n")
	sb.WriteString("| Bought | " + fmtTime(pol.Start) + " |\n")
	sb.WriteString("| Active from | " + fmtTime(pol.ActiveAt) + " |\n")
	sb.WriteString("| Expires | " + fmtTime(pol.ExpiresAt) + " |\n")
	sb.WriteString("| Owner's verified deposit | " + meter.Gnot(DepositOf(pol.Vault, pol.Owner)) + " |\n\n")

	if p.Phase != PhaseOpen {
		eligible := !pol.ActiveAt.After(p.LatchedAt) && pol.ExpiresAt.After(p.LatchedAt)
		sb.WriteString("## After the latch\n\n")
		if !eligible {
			sb.WriteString("This policy was **not active** when the pool latched at block " + strconv.FormatInt(p.LatchedHeight, 10) + ", so it can't claim.\n")
			return sb.String()
		}
		bal := getInt(l.Ledger, pol.Owner.String())
		if l.Snapshots.Has(pol.Owner.String()) {
			bal = getInt(l.Snapshots, pol.Owner.String())
		}
		covered := min64(pol.Cover, bal)
		est := min64(solvency.Payout(covered, p.LossBps, p.PoolRatioBps), p.Reserved)
		if pol.Claimed {
			sb.WriteString("Paid **" + meter.Gnot(pol.Payout) + "** to the owner.\n")
			return sb.String()
		}
		sb.WriteString("Covered amount `min(" + meter.Gnot(pol.Cover) + ", " + meter.Gnot(bal) + ")` × loss " + meter.PctFine(p.LossBps) +
			" × pool ratio " + meter.PctFine(min64(p.PoolRatioBps, solvency.BpsDenom)) + " = **" + meter.Gnot(est) + "**.\n\n")
		if p.Phase == PhaseLatched && !now.After(p.LatchedAt.Add(l.Params.ClaimWindow)) {
			sb.WriteString("[Claim " + meter.Gnot(est) + "](" + txl.Call("Claim", "policyID", strconv.FormatUint(id, 10)) +
				"). Anyone can send this transaction; the payout always goes to the owner.\n")
		} else {
			sb.WriteString("The claim window has closed.\n")
		}
	}
	return sb.String()
}

func policyStatus(pol *Policy, l *Listing, now time.Time) string {
	p := l.Pool
	switch {
	case pol.Claimed:
		return "claimed, paid " + meter.Gnot(pol.Payout)
	case p.Phase != PhaseOpen && !pol.ActiveAt.After(p.LatchedAt) && pol.ExpiresAt.After(p.LatchedAt):
		if p.Phase == PhaseLatched && !now.After(p.LatchedAt.Add(l.Params.ClaimWindow)) {
			return "eligible to claim"
		}
		if p.Phase == PhaseSettled {
			return "void: not claimed before the pool settled"
		}
		return "unclaimed, window closed"
	case pol.Expired || !now.Before(pol.ExpiresAt):
		return "expired"
	case pol.Cover == 0:
		return "shrunk to zero (deposit withdrawn)"
	case now.Before(pol.ActiveAt):
		return "waiting for activation"
	case p.Phase != PhaseOpen:
		return "not active at the latch"
	}
	return "active"
}

// ---- user ----

func renderUser(arg string) string {
	who := address(arg)
	if !who.IsValid() {
		return nav() + "# Invalid address\n\n" + quoted(arg) + " is not a gno.land address.\n"
	}
	now := time.Now()
	var sb strings.Builder
	sb.WriteString(nav())
	sb.WriteString("# Account " + short(who) + "\n\n`" + who.String() + "`\n\n")

	// Only this account's own entries are read (accounts and requestsByOwner
	// indexes), capped at userMax each, so the page stays bounded however many
	// listings or exit requests exist.
	type entry struct {
		l    *Listing
		dep  int64
		free int64
	}
	var mine []entry
	prefix := who.String() + ":"
	accounts.Iterate(prefix, prefix+"~", func(key string, _ any) bool {
		l := mustListing(key[len(prefix):])
		mine = append(mine, entry{l, getInt(l.Ledger, who.String()), getInt(l.Pool.Shares, who.String())})
		return len(mine) >= userMax
	})

	sb.WriteString("## Deposits\n\n")
	n := 0
	for _, e := range mine {
		if e.dep <= 0 {
			continue
		}
		if n == 0 {
			sb.WriteString("| Contract | Verified deposit | Contract backing | Your active cover |\n|---|---|---|---|\n")
		}
		n++
		c, _ := activeCoverOf(e.l, who, now)
		bps := BackingBps(e.l.Path)
		sb.WriteString("| [" + e.l.Name + "](" + vaultURL(e.l.Path) + ") | " + meter.Gnot(e.dep) + " | " + meter.Small(bps, e.l.Params.ThresholdBps) + " " + meter.Pct(bps) + " | " + meter.Gnot(c) + " |\n")
	}
	if n == 0 {
		sb.WriteString("_No deposits in listed contracts._\n")
	}

	sb.WriteString("\n## Policies\n\n")
	n = 0
	byOwner.ReverseIterate(prefix, prefix+"~", func(_ string, v any) bool {
		pol := mustPolicy(v.(uint64))
		l := mustListing(pol.Vault)
		if n == 0 {
			sb.WriteString("| Policy | Contract | Cover | Expires | Status |\n|---|---|---|---|---|\n")
		}
		n++
		sb.WriteString("| [#" + strconv.FormatUint(pol.ID, 10) + "](" + policyURL(pol.ID) + ") | " + l.Name + " | " + meter.Gnot(pol.Cover) + " | " + fmtTime(pol.ExpiresAt) + " | " + policyStatus(pol, l, now) + " |\n")
		return n >= userMax
	})
	if n == 0 {
		sb.WriteString("_No policies._\n")
	}

	sb.WriteString("\n## Underwriting\n\n")
	n = 0
	for _, e := range mine {
		if e.free <= 0 {
			continue
		}
		p := e.l.Pool
		if n == 0 {
			sb.WriteString("| Contract | Free shares | Value at NAV |\n|---|---|---|\n")
		}
		n++
		var value int64
		if p.TotalShares > 0 {
			value = solvency.MulDiv(e.free, navOf(p), p.TotalShares)
		}
		sb.WriteString("| [" + e.l.Name + "](" + vaultURL(e.l.Path) + ") | " + strconv.FormatInt(e.free, 10) + " | " + meter.Gnot(value) + " |\n")
	}
	if n == 0 {
		sb.WriteString("_No free shares in any pool._\n")
	}

	sb.WriteString("\n## Pending exits\n\n")
	n = 0
	requestsByOwner.Iterate(prefix, prefix+"~", func(_ string, rv any) bool {
		r := rv.(*WithdrawRequest)
		l := mustListing(r.Vault)
		if n == 0 {
			sb.WriteString("| Request | Contract | Shares | Status |\n|---|---|---|---|\n")
		}
		n++
		status := "ready " + fmtTime(r.ReadyAt)
		if !now.Before(r.ReadyAt) {
			status = "[withdraw](" + txl.Call("Withdraw", "vault", l.Path, "requestID", strconv.FormatUint(r.ID, 10)) + ")"
		}
		sb.WriteString("| #" + strconv.FormatUint(r.ID, 10) + " | [" + l.Name + "](" + vaultURL(l.Path) + ") | " + strconv.FormatInt(r.Shares, 10) + " | " + status + " |\n")
		return n >= userMax
	})
	if n == 0 {
		sb.WriteString("_No pending exits._\n")
	}
	return sb.String()
}

// ---- badge ----

// Badge is a one-line markdown badge a vault can embed in its own Render.
func Badge(vault string) string {
	if !listings.Has(vault) {
		return ""
	}
	l := mustListing(vault)
	bps := solvency.BackingBps(holdsOf(vault), l.OwesTotal)
	return meter.Small(bps, l.Params.ThresholdBps) + " [**Covered by Backstop**](" + vaultURL(vault) + "): " + meter.Pct(bps) + " backed · " +
		meter.Gnot(available(l)) + " cover available"
}

// ---- helpers ----

func integrationSnippet() string {
	return "```go\nimport \"" + selfPath + "\"\n\nfunc init(cur realm) {\n\tbackstop.Register(cross(cur), \"My Vault\", \"default\")\n}\n\n" +
		"// after receiving a deposit of `amount` ugnot:\nbackstop.OnDeposit(cross(cur), amount)\n\n// after paying out a withdrawal:\nbackstop.OnWithdraw(cross(cur), amount)\n```\n"
}

// available is the cover BuyCover would sell right now: none unless the pool
// is open and the contract is fully backed (SPEC §7.5).
func available(l *Listing) int64 {
	p := l.Pool
	if p.Phase != PhaseOpen || p.Coins <= p.OutstandingCover {
		return 0
	}
	if solvency.BackingBps(holdsOf(l.Path), l.OwesTotal) < solvency.BpsDenom {
		return 0
	}
	return p.Coins - p.OutstandingCover
}

// holdsOwes formats "12.5 / 40 GNOT" (one unit, so table cells stay narrow).
func holdsOwes(holds, owes int64) string {
	return strings.TrimSuffix(meter.Gnot(holds), " GNOT") + " / " + meter.Gnot(owes)
}

// namespace is the publisher of a package path: "gno.land/r/alice/vault" -> "alice".
func namespace(path string) string {
	s := strings.TrimPrefix(strings.TrimPrefix(path, "gno.land/"), "r/")
	if i := strings.Index(s, "/"); i >= 0 {
		s = s[:i]
	}
	return s
}

// quoted shows user-supplied route text only when it is plain (letters,
// digits and . _ / -). Anything else could inject markdown (links, rows)
// into Backstop's own page, so it is never echoed (SPEC §13, T15).
func quoted(s string) string {
	if len(s) == 0 || len(s) > 120 {
		return "that address"
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '/' || c == '-'
		if !ok {
			return "that address"
		}
	}
	return "`" + s + "`"
}

// triggerCTA names the real tip (SPEC §7.6: min(TriggerTip, coins/100)).
func triggerCTA(p *Pool) string {
	if tip := min64(TriggerTip, p.Coins/100); tip > 0 {
		return "Trigger it and earn " + meter.Gnot(tip)
	}
	return "Trigger it (the pool is empty, so there is no tip)"
}

func nav() string { return "[Solvency Board](" + webSelf + ")\n\n" }

func vaultURL(path string) string  { return webSelf + ":vault/" + strings.TrimPrefix(path, "gno.land/") }
func latchURL(path string) string  { return webSelf + ":latch/" + strings.TrimPrefix(path, "gno.land/") }
func policyURL(id uint64) string   { return webSelf + ":policy/" + strconv.FormatUint(id, 10) }
func userLink(a address) string    { return "[" + short(a) + "](" + webSelf + ":u/" + a.String() + ")" }
func vaultArg(s string) string {
	s = strings.TrimSuffix(s, "/")
	if !strings.HasPrefix(s, "gno.land/") {
		s = "gno.land/" + s
	}
	return s
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func intArg(q url.Values, key string, def int) int {
	n, err := strconv.Atoi(q.Get(key))
	if err != nil || n < 1 || n > 1_000_000 {
		return def
	}
	return n
}

func pager(base string, page, total int) string {
	pages := (total + pageSize - 1) / pageSize
	if pages <= 1 {
		return ""
	}
	s := "Page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages)
	if page > 1 {
		s += " · [previous](" + base + "?page=" + strconv.Itoa(page-1) + ")"
	}
	if page < pages {
		s += " · [next](" + base + "?page=" + strconv.Itoa(page+1) + ")"
	}
	return s + "\n"
}

func fmtTime(t time.Time) string { return t.UTC().Format("2006-01-02 15:04 UTC") }

func fmtDur(d time.Duration) string {
	s := int64(d / time.Second)
	switch {
	case s%86400 == 0:
		return strconv.FormatInt(s/86400, 10) + " d"
	case s%3600 == 0:
		return strconv.FormatInt(s/3600, 10) + " h"
	case s%60 == 0:
		return strconv.FormatInt(s/60, 10) + " min"
	}
	return strconv.FormatInt(s, 10) + " s"
}

// gnot is kept for tests and older call sites.
func gnot(ugnot int64) string { return meter.Gnot(ugnot) }
