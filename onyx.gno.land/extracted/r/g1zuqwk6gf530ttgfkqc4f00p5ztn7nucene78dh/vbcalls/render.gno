package vbcalls

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vbchart"
	"gno.land/p/moul/txlink/v0"
	vb "gno.land/r/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vietboard"
)

const boardPath = "/r/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vietboard"
const selfPath = "/r/g1zuqwk6gf530ttgfkqc4f00p5ztn7nucene78dh/vbcalls"

var ict = time.FixedZone("ICT", 7*3600)

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// Render is the gnoweb entry point. Paths: "" (game), "u/<address>".
func Render(path string) string {
	if strings.HasPrefix(path, "u/") {
		return renderPlayer(path[2:])
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🎯 VietBoard Calls\n")
	b.WriteString("### Call the next move of gold and the dollar · _Đoán giá vàng, đô la lên hay xuống_\n\n")
	b.WriteString("[← VietBoard](" + boardPath + ") · [How it works](#how-it-works) · [Leaderboard](#leaderboard)\n\n")
	b.WriteString("Pick a market and press **▲ UP** or **▼ DOWN**. Your call is settled by the **next print** VietBoard publishes for that market " +
		"(the feeder runs every few hours). A correct call earns **+" + strconv.Itoa(WinPoints) + "**, a wrong one costs **−" + strconv.Itoa(LossPoints) +
		"**, no change is a push. Testnet only: no money involved.\n\n")

	b.WriteString("| Market | Latest print | Printed | Open calls ▲ / ▼ | Make your call |\n|---|--:|---|:-:|---|\n")
	for _, m := range Markets {
		info, ok := vb.GetInfo(m)
		if !ok {
			continue
		}
		v, at, okv := vb.Latest(m)
		val := "—"
		when := "—"
		if okv {
			val = "**" + vbchart.FormatFixed(v, info.Decimals) + "** " + info.Unit
			when = time.Unix(at, 0).In(ict).Format("02 Jan 15:04") + " · #" + strconv.Itoa(info.Seq)
		}
		up, down := OpenCount(m)
		upLink := txlink.NewLink("MakeCall").AddArgs("key", m, "dir", "up").URL()
		downLink := txlink.NewLink("MakeCall").AddArgs("key", m, "dir", "down").URL()
		b.WriteString("| [" + info.Label + "](" + boardPath + ":s/" + m + ") | " + val + " | " + when + " | " +
			strconv.Itoa(up) + " / " + strconv.Itoa(down) + " | [▲ UP](" + upLink + ") · [▼ DOWN](" + downLink + ") |\n")
	}
	pending := 0
	for _, m := range Markets {
		pending += Pending(m)
	}
	if pending > 0 {
		b.WriteString("\n> [!TIP]\n> " + strconv.Itoa(pending) + " call(s) are ready to settle. [Settle now](" + txlink.Call("Settle") + ") (anyone can).\n")
	}

	b.WriteString("\n## Leaderboard\n\n")
	b.WriteString(leaderboard(20))

	b.WriteString("\n## Latest results\n\n")
	if len(recent) == 0 {
		b.WriteString("_No settled calls yet._\n")
	} else {
		b.WriteString("| Player | Market | Call | From → To | Result |\n|---|---|:-:|---|:-:|\n")
		for i := len(recent) - 1; i >= 0; i-- {
			r := recent[i]
			dec := vb.Decimals(r.Key)
			dir := "▼"
			if r.Up {
				dir = "▲"
			}
			icon := map[string]string{"win": "✅ win", "loss": "❌ loss", "push": "➖ push"}[r.Outcome]
			to := "gone"
			if r.Next != 0 {
				to = vbchart.FormatFixed(r.Next, dec)
			}
			b.WriteString("| [" + shortAddr(r.Player) + "](" + selfPath + ":u/" + r.Player.String() + ") | " + r.Key + " | " + dir + " | " +
				vbchart.FormatFixed(r.Value, dec) + " → " + to + " | " + icon + " |\n")
		}
	}

	b.WriteString("\n## How it works\n\n")
	b.WriteString("1. Connect a Gno wallet (e.g. Adena) on the testnet and get free test GNOT from the faucet.\n")
	b.WriteString("2. Click **▲ UP** or **▼ DOWN** above: gnoweb opens the transaction for `MakeCall(key, dir)`.\n")
	b.WriteString("3. When the feeder publishes the next VietBoard print, it calls `Settle()`, which compares that print with the one you called from.\n\n")
	b.WriteString("From the command line:\n\n```sh\ngnokey maketx call -pkgpath gno.land" + selfPath +
		" -func MakeCall -args gold.sjc.bar.sell -args up \\\n  -gas-fee 1000000ugnot -gas-wanted 20000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 YOURKEY\n```\n\n")
	b.WriteString("Total settled calls: " + strconv.Itoa(settled) + " · Players: " + strconv.Itoa(players.Size()) + "\n")
	return b.String()
}

func leaderboard(n int) string {
	list := []Player{}
	players.Iterate("", "", func(_ string, v any) bool {
		list = append(list, *(v.(*Player)))
		return false
	})
	if len(list) == 0 {
		return "_Be the first to make a call._\n"
	}
	// insertion sort: score desc, wins desc
	for i := 1; i < len(list); i++ {
		for j := i; j > 0; j-- {
			a, c := list[j-1], list[j]
			if c.Score > a.Score || (c.Score == a.Score && c.Wins > a.Wins) {
				list[j-1], list[j] = c, a
			} else {
				break
			}
		}
	}
	if len(list) > n {
		list = list[:n]
	}
	var b strings.Builder
	b.WriteString("| # | Player | Score | W / L / P | Streak (best) |\n|--:|---|--:|:-:|:-:|\n")
	for i, p := range list {
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + shortAddr(p.Addr) + "](" + selfPath + ":u/" + p.Addr.String() + ") | **" + strconv.Itoa(p.Score) + "** | " +
			strconv.Itoa(p.Wins) + " / " + strconv.Itoa(p.Losses) + " / " + strconv.Itoa(p.Pushes) + " | " + strconv.Itoa(p.Streak) + " (" + strconv.Itoa(p.BestStreak) + ") |\n")
	}
	return b.String()
}

func renderPlayer(addrStr string) string {
	addr := address(addrStr)
	if !addr.IsValid() {
		return "# Unknown player\n\n[← Back](" + selfPath + ")\n"
	}
	p, ok := GetPlayer(addr)
	if !ok {
		return "# Unknown player\n\nThis address has not made a call yet. [← Back](" + selfPath + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Player " + shortAddr(addr) + "\n\n`" + addr.String() + "`\n\n")
	b.WriteString("| Score | Wins | Losses | Pushes | Streak | Best streak |\n|--:|--:|--:|--:|--:|--:|\n")
	b.WriteString("| **" + strconv.Itoa(p.Score) + "** | " + strconv.Itoa(p.Wins) + " | " + strconv.Itoa(p.Losses) + " | " + strconv.Itoa(p.Pushes) + " | " +
		strconv.Itoa(p.Streak) + " | " + strconv.Itoa(p.BestStreak) + " |\n\n### Open calls\n\n")
	found := false
	for _, m := range Markets {
		for _, c := range openCalls(m) {
			if c.Player != addr {
				continue
			}
			found = true
			dir := "▼ down"
			if c.Up {
				dir = "▲ up"
			}
			b.WriteString("- " + m + ": " + dir + " from " + vbchart.FormatFixed(c.Value, vb.Decimals(m)) + " (print #" + strconv.Itoa(c.Seq) + ")\n")
		}
	}
	if !found {
		b.WriteString("_None._\n")
	}
	b.WriteString("\n[← Back to the game](" + selfPath + ")\n")
	return b.String()
}
