package nextround

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1lyzagqavqprkahwrdmdt0h83fpne2gjy7f5zyp/fairpick"
	"gno.land/p/nt/ufmt/v0"
)

const chainFlags = "-gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 YOURKEY"

// realmPath is rewritten by scripts/deploy_onyx.sh to the deployed path.
const realmPath = "gno.land/r/g1lyzagqavqprkahwrdmdt0h83fpne2gjy7f5zyp/nextround"

func pkgPath() string { return realmPath }

func short(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

// Render serves "" (home) and "table/N".
func Render(path string) string {
	if strings.HasPrefix(path, "table/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "table/"))
		if err != nil {
			return "# Not found\n\n[Back](" + home() + ")"
		}
		v := tables.Get(strconv.Itoa(id))
		if v == nil {
			return "# Not found\n\nNo table " + strconv.Itoa(id) + ".\n\n[Back](" + home() + ")"
		}
		return renderTable(v.(*Table))
	}
	return renderHome()
}

func home() string {
	p := pkgPath()
	return strings.TrimPrefix(p, "gno.land")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Next Round\n\n")
	b.WriteString("**Who buys the next round? Everyone locks in a secret, everyone reveals, the chain names one person. Nobody can rig it, and going quiet picks you.**\n\n")
	h := runtime.ChainHeight()
	b.WriteString(ufmt.Sprintf("Block height now: %d\n\n", h))

	b.WriteString("## Open tables\n\n")
	any_ := false
	seen := 0
	tables.ReverseIterate("", "", func(_ string, v any) bool {
		seen++
		t := v.(*Table)
		if t.Draw.Phase != fairpick.Settled {
			any_ = true
			b.WriteString(ufmt.Sprintf("- [#%d %s](%s:table/%d) · %s · %d at the table\n", t.ID, t.Title, home(), t.ID, phaseLine(t, h), len(t.Draw.Players)))
		}
		return seen >= 60 // newest 60 tables only, so this page stays cheap
	})
	if !any_ {
		b.WriteString("No open tables. Open one with the command below.\n")
	}

	b.WriteString("\n## Recently settled\n\n")
	if len(settled) == 0 {
		b.WriteString("Nothing settled yet.\n")
	}
	for i := len(settled) - 1; i >= 0 && i >= len(settled)-recentToShow; i-- {
		t := mustTable(settled[i])
		note := ""
		if t.Draw.PickedSilent {
			note = " (never revealed)"
		}
		b.WriteString(ufmt.Sprintf("- [#%d %s](%s:table/%d): **%s** buys%s\n", t.ID, t.Title, home(), t.ID, short(t.Draw.Picked), note))
	}

	b.WriteString("\n## The tab\n\n| Drinker | Played | Bought | Dodged then picked |\n|---|---|---|---|\n")
	rows := 0
	tabs.Iterate("", "", func(k string, v any) bool {
		t := v.(*Tab)
		b.WriteString(ufmt.Sprintf("| %s | %d | %d | %d |\n", short(address(k)), t.Played, t.Bought, t.Dodged))
		rows++
		return rows >= 50
	})
	if rows == 0 {
		b.WriteString("| nobody yet | 0 | 0 | 0 |\n")
	}

	b.WriteString("\n## Open a table\n\n")
	b.WriteString("```\ngnokey maketx call -pkgpath \"" + pkgPath() + "\" -func Open -args \"Friday at the Copper Kettle\" -args 300 -args 300 -args \"g1friendA,g1friendB,g1friendC\" " + chainFlags + "\n```\n")
	b.WriteString("Two numbers: blocks to lock in secrets, then blocks to reveal. Last: the guest list (comma-separated addresses, include yourself if you play). Only guests can sit down. An empty list `\"\"` means open seating.\n\n")
	b.WriteString(howItWorks())
	return b.String()
}

func phaseLine(t *Table, h int64) string {
	d := t.Draw
	switch d.Phase {
	case fairpick.Committing:
		if len(d.Players) < 2 && h > t.CommitUntil {
			return "commit window over with fewer than 2 players, anyone can abandon"
		}
		if h <= t.CommitUntil {
			return ufmt.Sprintf("locking in secrets, %d blocks left", t.CommitUntil-h)
		}
		return "commit window over, anyone can close"
	case fairpick.Revealing:
		if h <= d.RevealEnd {
			return ufmt.Sprintf("revealing, %d blocks left", d.RevealEnd-h)
		}
		return "reveal window over, anyone can settle"
	}
	if t.Abandoned {
		return "abandoned (fewer than 2 players)"
	}
	return "settled"
}

func renderTable(t *Table) string {
	var b strings.Builder
	h := runtime.ChainHeight()
	d := t.Draw
	b.WriteString(ufmt.Sprintf("# #%d %s\n\n", t.ID, t.Title))
	b.WriteString(ufmt.Sprintf("Host %s · opened at block %d · **%s**\n\n", short(t.Host), t.OpenedAt, phaseLine(t, h)))

	if len(t.Guests) > 0 {
		b.WriteString(ufmt.Sprintf("Guest list: %d addresses. Only they can sit down.\n\n", len(t.Guests)))
	} else {
		b.WriteString("Open seating: anyone can sit down.\n\n")
	}
	if d.Phase == fairpick.Settled && !t.Abandoned {
		why := "Everyone revealed, so the seed chose from the whole table."
		if d.PickedSilent {
			why = "Someone stayed quiet past the deadline, so the seed chose only among the quiet ones."
		}
		b.WriteString(ufmt.Sprintf("## %s buys the next round\n\n%s\n\n", d.Picked.String(), why))
	}

	b.WriteString("## At the table\n\n| # | Drinker | Commitment | Revealed secret |\n|---|---|---|---|\n")
	for i, p := range d.Players {
		sec := "not yet"
		if p.Revealed {
			sec = "`" + p.Secret + "`"
		} else if d.Phase == fairpick.Settled {
			sec = "never revealed"
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | `%s…` | %s |\n", i+1, p.Addr.String(), p.Commitment[:16], sec))
	}
	if len(d.Players) == 0 {
		b.WriteString("| - | empty | - | - |\n")
	}

	b.WriteString("\n## What to do now\n\n")
	pp := pkgPath()
	id := strconv.Itoa(t.ID)
	switch d.Phase {
	case fairpick.Committing:
		b.WriteString("1. Make a secret of 16-128 letters, digits, `_` or `-`, and keep it. A random one is safest: `openssl rand -hex 16`\n")
		b.WriteString("2. Hash it with your address, on your own machine: `printf '%s%s' YOURSECRET YOURADDRESS | shasum -a 256`\n")
		b.WriteString("3. Lock in the hash:\n\n```\ngnokey maketx call -pkgpath \"" + pp + "\" -func Commit -args " + id + " -args HASH " + chainFlags + "\n```\n")
		b.WriteString("When everyone is in, the host closes the table:\n\n```\ngnokey maketx call -pkgpath \"" + pp + "\" -func Close -args " + id + " " + chainFlags + "\n```\n")
	case fairpick.Revealing:
		b.WriteString("Reveal the secret you hashed:\n\n```\ngnokey maketx call -pkgpath \"" + pp + "\" -func Reveal -args " + id + " -args YOURSECRET " + chainFlags + "\n```\n")
		b.WriteString("Then anyone settles (works once all have revealed, or after the window):\n\n```\ngnokey maketx call -pkgpath \"" + pp + "\" -func Settle -args " + id + " " + chainFlags + "\n```\n")
	case fairpick.Settled:
		if t.Abandoned {
			break
		}
		b.WriteString("Check it yourself. Join the revealed secrets in table order, each followed by `|` (a player who never revealed adds their full commitment instead), then hash:\n\n")
		b.WriteString("```\nprintf '%s' '" + seedInput(d) + "' | shasum -a 256\n```\n")
		b.WriteString(ufmt.Sprintf("Expected seed: `%s`\n\nTake the first 16 hex digits as a number, divide by the number of candidates (%d), and the remainder is the candidate's position, counting from 0, among %s.\n", d.Seed, candidates(d), candidateWord(d)))
	}
	b.WriteString("\n[All tables](" + home() + ")\n")
	return b.String()
}

func seedInput(d *fairpick.Draw) string {
	var s strings.Builder
	for _, p := range d.Players {
		if p.Revealed {
			s.WriteString(p.Secret)
		} else {
			s.WriteString(p.Commitment)
		}
		s.WriteString("|")
	}
	return s.String()
}

func candidates(d *fairpick.Draw) int {
	if !d.PickedSilent {
		return len(d.Players)
	}
	n := 0
	for _, p := range d.Players {
		if !p.Revealed {
			n++
		}
	}
	return n
}

func candidateWord(d *fairpick.Draw) string {
	if d.PickedSilent {
		return "the players who never revealed, in table order"
	}
	return "all players, in table order"
}

func howItWorks() string {
	return "## How it works\n\n" +
		"1. **Lock in.** Each person publishes a hash of a secret plus their own address. The hash shows nothing about the secret.\n" +
		"2. **Reveal.** After the host closes the table, everyone publishes their secret. The realm checks it against the hash.\n" +
		"3. **Settle.** The realm hashes all secrets together and uses that number to name one person. Nobody knew the other secrets when they locked in, so nobody could aim the result.\n" +
		"4. **No dodging.** The usual trick is to see the result coming and refuse to reveal. Here, anyone who stays quiet past the deadline is the only candidate. Going quiet can only make it worse for you.\n" +
		"5. **Guest list.** The host names who may sit down, so nobody can slip in a second account to take the fall.\n\n" +
		"The picking rule lives in a reusable package, `gno.land/p/…/fairpick`, so any realm can run a fair draw without an oracle.\n"
}
