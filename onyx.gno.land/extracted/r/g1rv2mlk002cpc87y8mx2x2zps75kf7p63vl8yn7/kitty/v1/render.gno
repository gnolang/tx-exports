package kitty

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kittypolicy/v0"
	"gno.land/p/moul/txlink/v0"
)

// blockMillis is Onyx's block time measured on-chain on Nov 29, 2026
// (mandateprobe/v0: 3531 ms between enable and latest ping).
const blockMillis = 3531

// Render serves the gnoweb pages:
//
//	""               home: what Kitty is, totals, latest kitties
//	"k/<id>"         one kitty: rules, window gauge, requests, last ledger rows
//	"k/<id>/ledger"  the full on-chain ledger (last 100 rows)
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if parts[0] == "k" && len(parts) >= 2 {
		if k, ok := lookup(parts[1]); ok {
			switch {
			case len(parts) == 2:
				return renderKitty(k, 10)
			case len(parts) == 3 && parts[2] == "ledger":
				return renderLedgerPage(k)
			}
		}
	}
	return "# Not found\n\n[Back to Kitty](/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1)\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🐱 Kitty\n\n")
	b.WriteString("**A shared pot an AI agent can spend only by the rules.** ")
	b.WriteString("Funds sit in this realm. One agent per kitty can pay out, but only to allowlisted addresses and within per-spend and per-window caps. ")
	b.WriteString("Refused payouts are written to the ledger, not reverted. The owner can pause or fire the agent in one call.\n\n")
	bal, held, paid, denials := Totals()
	b.WriteString("| Kitties | Held in pots | Paid out | Refused payouts |\n| --- | --- | --- | --- |\n")
	b.WriteString("| " + strconv.Itoa(kitties.Size()) + " | " + gnot(bal+held) + " | " + gnot(paid) + " | " + itoa(denials) + " |\n\n")
	b.WriteString("[➕ Create a kitty](" + txlink.Call("Create") + ")\n\n")
	if kitties.Size() == 0 {
		b.WriteString("_No kitties yet._\n")
		return b.String()
	}
	b.WriteString("## Latest kitties\n\n| # | Status | Balance | Window left | Paid out | Refused |\n| --- | --- | --- | --- | --- | --- |\n")
	h := currentHeight()
	n := 0
	kitties.ReverseIterate("", "", func(_ string, v any) bool {
		k := v.(*Kitty)
		left := kittypolicy.Remaining(k.Policy, k.Window, h)
		b.WriteString("| [#" + k.ID + "](" + kittyLink(k.ID) + ") | " + badge(k, h) + " | " + gnot(k.Balance) +
			" | " + gnot(left) + " | " + gnot(k.PaidOut) + " | " + itoa(k.Denials) + " |\n")
		n++
		return n >= 10
	})
	return b.String()
}

func renderKitty(k *Kitty, rows int) string {
	h := currentHeight()
	var b strings.Builder
	b.WriteString("# 🐱 Kitty #" + k.ID + " " + badge(k, h) + "\n\n")
	b.WriteString("| | |\n| --- | --- |\n")
	b.WriteString("| Owner | " + short(k.Owner) + " |\n")
	agent := "_none (fired)_"
	if k.Agent != "" {
		agent = short(k.Agent)
	}
	b.WriteString("| Agent | " + agent + " |\n")
	if k.AgentSession != "" {
		b.WriteString("| Session key | " + short(k.AgentSession) + " (only this key can spend) |\n")
	}
	b.WriteString("| Available | " + gnot(k.Balance) + " |\n")
	if k.Held > 0 {
		b.WriteString("| Held for requests | " + gnot(k.Held) + " |\n")
	}
	b.WriteString("| Paid out / refused | " + gnot(k.PaidOut) + " / " + itoa(k.Denials) + " |\n\n")

	// Window gauge.
	w := kittypolicy.Roll(k.Policy, k.Window, h)
	b.WriteString("## Spending window\n\n")
	b.WriteString("`" + gauge(w.Spent, k.Policy.WindowCap) + "` " + gnot(w.Spent) + " of " + gnot(k.Policy.WindowCap))
	if reset := kittypolicy.ResetsAt(k.Policy, w); reset > h {
		b.WriteString(" · resets in " + duration(reset-h))
	}
	b.WriteString("\n\n")
	b.WriteString("| Rule | Value |\n| --- | --- |\n")
	b.WriteString("| Per payout | up to " + gnot(k.Policy.PerSpendCap) + " |\n")
	b.WriteString("| Per window | up to " + gnot(k.Policy.WindowCap) + " every " + duration(k.Policy.WindowBlocks) + " |\n")
	expiry := "never"
	if k.Policy.ExpiryHeight != 0 {
		expiry = "block " + itoa(k.Policy.ExpiryHeight)
	}
	b.WriteString("| Expires | " + expiry + " |\n")
	b.WriteString("| Allowed recipients | ")
	for i, a := range k.Policy.Allowlist {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(short(address(a)))
	}
	b.WriteString(" |\n\n")

	// Owner and funder actions.
	id := k.ID
	b.WriteString("**Fund:** [Deposit 1 GNOT](" + txlink.NewLink("Deposit").AddArgs("id", id).SetSend("1000000ugnot").URL() + ")  \n")
	b.WriteString("**Owner:** ")
	if k.Status == statusFired {
		b.WriteString("[Hire an agent](" + txlink.Call("SetAgent", "id", id) + ")")
	} else {
		b.WriteString("[🔥 Fire agent](" + txlink.Call("Fire", "id", id) + ")")
		if k.Status == statusPaused {
			b.WriteString(" · [Resume](" + txlink.Call("Pause", "id", id, "paused", "false") + ")")
		} else {
			b.WriteString(" · [Pause](" + txlink.Call("Pause", "id", id, "paused", "true") + ")")
		}
	}
	b.WriteString(" · [Withdraw](" + txlink.Call("Withdraw", "id", id) + ") · [Change rules](" + txlink.Call("SetPolicy", "id", id) + ")\n\n")

	// Open requests.
	if len(k.Pending) > 0 {
		b.WriteString("## Waiting for the owner\n\n| # | To | Amount | Memo | Expires in | |\n| --- | --- | --- | --- | --- | --- |\n")
		for _, r := range k.Pending {
			left := "expiring"
			if r.ExpiresAt > h {
				left = duration(r.ExpiresAt - h)
			}
			s := itoa(r.Seq)
			b.WriteString("| " + s + " | " + short(r.To) + " | " + gnot(r.Amount) + " | " + r.Memo + " | " + left +
				" | [Approve](" + txlink.Call("Approve", "id", id, "seq", s) + ") · [Reject](" + txlink.Call("Reject", "id", id, "seq", s) + ") |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Ledger\n\n")
	b.WriteString(ledgerTable(k, rows))
	if k.Seq > int64(rows) {
		b.WriteString("\n[Full ledger →](" + kittyLink(id) + "/ledger)\n")
	}
	return b.String()
}

func renderLedgerPage(k *Kitty) string {
	var b strings.Builder
	b.WriteString("# 🐱 Kitty #" + k.ID + " ledger\n\n")
	if k.Seq > maxLedger {
		b.WriteString("_Showing the last " + itoa(maxLedger) + " of " + itoa(k.Seq) + " rows. Every row was also emitted as a chain event._\n\n")
	}
	b.WriteString(ledgerTable(k, maxLedger))
	b.WriteString("\n[← Kitty #" + k.ID + "](" + kittyLink(k.ID) + ")\n")
	return b.String()
}

func ledgerTable(k *Kitty, rows int) string {
	var b strings.Builder
	b.WriteString("| # | Block | What | To | Amount | Note |\n| --- | --- | --- | --- | --- | --- |\n")
	n, signed := 0, false
	eachEntry(k, func(e Entry) bool {
		what := e.Kind
		switch e.Kind {
		case "denied":
			what = "⛔ denied"
		case "spend", "approved":
			what = "✅ " + e.Kind
		case "fire":
			what = "🔥 fire"
		}
		if e.Session != "" {
			what += " 🔑"
			signed = true
		}
		to := ""
		if e.To != "" {
			to = short(e.To)
		}
		amount := ""
		if e.Amount != 0 {
			amount = gnot(e.Amount)
		}
		b.WriteString("| " + itoa(e.Seq) + " | " + itoa(e.Height) + " | " + what + " | " + to + " | " + amount + " | " + e.Note + " |\n")
		n++
		return n >= rows
	})
	if signed {
		b.WriteString("\n🔑 signed by the agent's session key, not its main key\n")
	}
	return b.String()
}

func badge(k *Kitty, h int64) string {
	switch {
	case k.Status == statusFired:
		return "🔴 fired"
	case k.Status == statusPaused:
		return "⏸️ paused"
	case k.Policy.ExpiryHeight != 0 && h >= k.Policy.ExpiryHeight:
		return "⌛ expired"
	}
	return "🟢 active"
}

func gauge(spent, limit int64) string {
	filled := 0
	if limit > 0 {
		filled = int(spent * 10 / limit)
	}
	if filled > 10 {
		filled = 10
	}
	return strings.Repeat("█", filled) + strings.Repeat("░", 10-filled)
}

// gnot formats ugnot as GNOT with two decimals.
func gnot(u int64) string {
	sign := ""
	if u < 0 {
		sign, u = "-", -u
	}
	cents := (u % 1_000_000) / 10_000
	c := strconv.FormatInt(cents, 10)
	if cents < 10 {
		c = "0" + c
	}
	return sign + strconv.FormatInt(u/1_000_000, 10) + "." + c + " GNOT"
}

// duration turns a block count into "≈ 1h 0m" using the measured block time.
func duration(blocks int64) string {
	mins := blocks * blockMillis / 60_000
	if mins >= 60*24 {
		return "≈ " + itoa(mins/(60*24)) + "d " + itoa((mins/60)%24) + "h"
	}
	if mins >= 60 {
		return "≈ " + itoa(mins/60) + "h " + itoa(mins%60) + "m"
	}
	return "≈ " + itoa(mins) + "m"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func kittyLink(id string) string {
	return "/r/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kitty/v1:k/" + id
}

func currentHeight() int64 { return runtime.ChainHeight() }
