package lastorders_v4

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellhelper"
	bellringer "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v3"
)

const selfPath = "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/lastorders_v4"

// Render is the tavern's front door.
func Render(path string) string {
	now := time.Now()
	out := "# 🍺 The Last Orders Tavern\n\n"
	out += "> *\"Last orders at the bar!\"* The [Bell Tower](" + webPath(bellringerPath) + ") rings closing time on every round, " +
		"and the keeper who rings it earns the tip. Nobody has to stay up to call time.\n\n"

	if bar.Status == "Open" {
		out += renderOpen(now)
	} else {
		out += renderClosed()
	}

	out += "## 📜 Past rounds\n\n"
	if len(past) == 0 {
		out += "_No rounds played yet._\n\n"
	} else {
		out += "| Round | Closed | Tickets | Pot | Winner |\n|---:|---|---:|---:|---|\n"
		shown := 0
		for i := len(past) - 1; i >= 0 && shown < 10; i-- {
			r := past[i]
			winner := "no tickets, nothing paid"
			if r.Winner != "" {
				winner = "`" + bellhelper.ShortAddress(r.Winner) + "`"
			}
			out += "| " + strconv.Itoa(r.Number) + " | " + bellhelper.HumanDuration(now.Sub(r.ClosesAt)) + " ago | " +
				strconv.Itoa(len(r.Tickets)) + " | " + bellhelper.GNOT(r.Pot) + " | " + winner + " |\n"
			shown++
		}
		out += "\n"
	}
	out += "Totals: " + strconv.Itoa(totals.Rounds) + " rounds · " + strconv.Itoa(totals.Tickets) +
		" tickets · " + bellhelper.GNOT(totals.Paid) + " paid to winners.\n\n"

	out += "## How the tavern works\n\n"
	out += "1. The landlord calls `OpenBar` with 0.005 GNOT per prepaid round. The tavern deposits it as Bell Tower credit and schedules a **repeating bell** that calls `Close`.\n"
	out += "2. Patrons buy tickets (0.01 GNOT each) until closing time.\n"
	out += "3. When the bell is due, any keeper calls `Close`: the Bell Tower pays the keeper, the round's pot goes to one ticket holder, and the next round opens.\n"
	out += "4. When the prepaid credit runs out (or the landlord calls `LastCall`) the bar closes and unspent credit goes back to the landlord. Anyone can `TopUp` the tavern's credit to keep it open.\n\n"
	out += "_Demo only: the winner is picked from the block height, which is predictable. Do not use this for real prizes._\n"
	return out
}

func renderOpen(now time.Time) string {
	bell := bellringer.GetBell(bar.BellID)
	credit := bellringer.CreditOf(selfPath)
	extraRounds := credit / RING_TIP

	out := "## 🔔 Round " + strconv.Itoa(round.Number) + " at *" + bar.Name + "*\n\n"
	if now.Before(round.ClosesAt) {
		out += "### ⏰ Last orders " + bellhelper.Countdown(round.ClosesAt, now) + "\n\n"
	} else {
		out += "### 🛎️ Time! The bell is due: any keeper can ring it now\n\n"
	}
	out += "Closing time: " + clock(round.ClosesAt) + "\n\n"
	out += "| 🎟️ Tickets | 💰 Pot | Ticket price |\n|---:|---:|---:|\n"
	out += "| " + strconv.Itoa(len(round.Tickets)) + " | " + bellhelper.GNOT(round.Pot) + " | " + bellhelper.GNOT(TICKET_PRICE) + " |\n\n"
	if now.Before(round.ClosesAt) {
		out += "### " + bellhelper.MarkdownLink("🍺 Buy a ticket for "+bellhelper.GNOT(TICKET_PRICE), bellhelper.CallLink(selfPath, "BuyTicket", TICKET_PRICE)) + "\n\n"
		out += "_Opens a pre-filled call with 0.01 GNOT attached: connect Adena and sign. One ticket per tap._\n\n"
	} else {
		out += bellhelper.MarkdownLink("Ring the bell yourself (call Close)", bellhelper.CallLink(selfPath, "Close", 0)) + " and earn " + bellhelper.GNOT(RING_TIP) + ".\n\n"
	}

	out += "## 🔔 The bell\n\n"
	out += "- Bell " + bellhelper.MarkdownLink("#"+bar.BellID, webPath(bellringerPath)+":bell/"+bar.BellID) + " rings every " +
		bellhelper.HumanDuration(time.Duration(bar.RoundSecs)*time.Second) + "; rung " + strconv.Itoa(bell.Rings) + " times so far.\n"
	rounds := "this is the last prepaid round"
	if extraRounds > 0 {
		rounds = strconv.FormatInt(extraRounds, 10) + " more round(s) prepaid after this one"
	}
	if bar.LastCall {
		rounds = "the landlord has called **last call**: the bar closes after this round"
	}
	out += "- Credit: " + bellhelper.GNOT(credit) + " (" + rounds + ").\n"
	out += "- Landlord: `" + bellhelper.ShortAddress(bar.Landlord) + "`\n\n"
	if !bar.LastCall {
		out += bellhelper.MarkdownLink("➕ Keep the bar open: prepay 5 more rounds (0.025 GNOT)",
			bellhelper.CallLink(bellringerPath, "TopUp", 5*RING_TIP, "realmPath", selfPath)) + "\n\n"
	}
	return out
}

func renderClosed() string {
	out := "## 🚪 Time, please! The bar is closed\n\n"
	if bar.Name != "" {
		out += "*" + bar.Name + "* served " + strconv.Itoa(bar.Rounds) + " round(s) and closed " + clock(bar.ClosedAt) + ".\n\n"
	}
	out += "### " + bellhelper.MarkdownLink("🍻 Open the bar: 5-minute rounds, 3 rounds prepaid (0.015 GNOT)",
		bellhelper.CallLink(selfPath, "OpenBar", 3*RING_TIP, "name", "The Bellringer Arms", "roundSeconds", "300")) + "\n\n"
	out += "_Each 0.005 GNOT you attach prepays one ring of the bell, which pays the keeper who calls time._\n\n"
	return out
}

func webPath(pkgPath string) string {
	return strings.TrimPrefix(pkgPath, "gno.land")
}

func clock(t time.Time) string {
	return t.UTC().Format("15:04:05 UTC, 2 Jan 2006")
}
