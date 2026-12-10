package rotara

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g16szvgnthna8ek6jq0gk3ymyqfrquhsk84ug4ln/circle"
)

const denom = "ugnot" // 1 GNOT = 1,000,000 ugnot

var circles []*circle.Circle

// CreateCircle starts a new circle. The creator joins it automatically.
// amount is each person's share per round, in ugnot. Returns the circle number.
func CreateCircle(cur realm, name string, amount int64, size int) int {
	caller := mustBeUser(cur)
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 40 {
		panic("give your circle a name (up to 40 letters)")
	}
	c, err := circle.New(name, amount, size)
	check(err)
	check(c.Join(caller.String()))
	circles = append(circles, c)
	return len(circles) - 1
}

// Join adds the caller to a circle.
func Join(cur realm, circleID int) {
	caller := mustBeUser(cur)
	check(get(circleID).Join(caller.String()))
}

// Pay takes the caller's share from the coins sent with the call.
// When everyone has paid, the pot goes to whoever's turn it is.
func Pay(cur realm, circleID int) {
	caller := mustBeUser(cur)
	c := get(circleID)

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("send exactly one share in GNOT (ugnot) with this payment")
	}
	winner, pot, err := c.Pay(caller.String(), sent[0].Amount)
	check(err)
	if winner == "" {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), address(winner), chain.NewCoins(chain.NewCoin(denom, pot)))
}

func mustBeUser(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("please use your wallet to do this")
	}
	return cur.Previous().Address()
}

func get(id int) *circle.Circle {
	if id < 0 || id >= len(circles) {
		panic("circle not found")
	}
	return circles[id]
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// ---- Render ----

func gnot(u int64) string {
	whole, frac := u/1000000, u%1000000
	s := strconv.FormatInt(whole, 10)
	if frac != 0 {
		f := strconv.FormatInt(frac+1000000, 10)[1:]
		s += "." + strings.TrimRight(f, "0")
	}
	return s + " GNOT"
}

func short(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

func Render(path string) string {
	if path == "" {
		return renderList()
	}
	if path == "data" || strings.HasPrefix(path, "data/") {
		return renderData(strings.TrimPrefix(strings.TrimPrefix(path, "data"), "/"))
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 0 || id >= len(circles) {
		return "# Circle not found\n\n[Back to all circles](/r/g16szvgnthna8ek6jq0gk3ymyqfrquhsk84ug4ln/rotara)\n"
	}
	return renderCircle(id, circles[id])
}

func renderList() string {
	out := "# Rotara\n\nSave together. Everyone pays a share each round and one person takes the whole pot, until everyone has had a turn.\n\n"
	if len(circles) == 0 {
		return out + "No circles yet.\n"
	}
	out += "## Circles\n\n"
	for i, c := range circles {
		state := strconv.Itoa(len(c.Members())) + " of " + strconv.Itoa(c.Size()) + " joined"
		if c.Done() {
			state = "finished"
		} else if c.IsFull() {
			state = "round " + strconv.Itoa(c.Round()+1) + " of " + strconv.Itoa(c.Size())
		}
		out += "- [" + c.Name() + "](/r/g16szvgnthna8ek6jq0gk3ymyqfrquhsk84ug4ln/rotara:" + strconv.Itoa(i) + ") — " +
			gnot(c.Amount()) + " each, " + state + "\n"
	}
	return out
}

func renderCircle(id int, c *circle.Circle) string {
	out := "# " + c.Name() + "\n\n"
	out += "**Pot:** " + gnot(c.Pot()) + " · **Share:** " + gnot(c.Amount()) + " each\n\n"
	members := c.Members()
	switch {
	case c.Done():
		out += "**This circle has finished.** Everyone got their turn. 🎉\n\n"
	case !c.IsFull():
		out += "**Waiting for people:** " + strconv.Itoa(len(members)) + " of " + strconv.Itoa(c.Size()) +
			" have joined. Round 1 starts when the circle is full.\n\n"
	default:
		out += "**Round " + strconv.Itoa(c.Round()+1) + " of " + strconv.Itoa(c.Size()) + "**\n\n"
		out += "**" + strconv.Itoa(c.PaidCount()) + " of " + strconv.Itoa(c.Size()) + " paid**\n\n"
		out += "**Whose turn:** 👑 " + short(c.Turn()) + "\n\n"
	}
	out += "## People\n\n"
	turn := c.Turn()
	for _, m := range members {
		mark := "⬜"
		if c.HasPaid(m) {
			mark = "✅"
		}
		crown := ""
		if m == turn {
			crown = " 👑"
		}
		out += "- " + mark + " " + short(m) + crown + "\n"
	}
	return out
}

// renderData gives the web app a simple JSON view.
// "data" = all circles, "data/<n>" = one circle.
func renderData(rest string) string {
	if rest == "" {
		out := "["
		for i, c := range circles {
			if i > 0 {
				out += ","
			}
			out += circleJSON(i, c)
		}
		return out + "]"
	}
	id, err := strconv.Atoi(rest)
	if err != nil || id < 0 || id >= len(circles) {
		return "null"
	}
	return circleJSON(id, circles[id])
}

func circleJSON(id int, c *circle.Circle) string {
	out := "{\"id\":" + strconv.Itoa(id) +
		",\"name\":" + strconv.Quote(c.Name()) +
		",\"amount\":" + strconv.FormatInt(c.Amount(), 10) +
		",\"size\":" + strconv.Itoa(c.Size()) +
		",\"round\":" + strconv.Itoa(c.Round()) +
		",\"done\":" + strconv.FormatBool(c.Done()) +
		",\"full\":" + strconv.FormatBool(c.IsFull()) +
		",\"paidCount\":" + strconv.Itoa(c.PaidCount()) +
		",\"turn\":" + strconv.Quote(c.Turn()) + ",\"members\":["
	for i, m := range c.Members() {
		if i > 0 {
			out += ","
		}
		out += "{\"addr\":" + strconv.Quote(m) + ",\"paid\":" + strconv.FormatBool(c.HasPaid(m)) + "}"
	}
	return out + "]}"
}
