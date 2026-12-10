package rotara2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g16szvgnthna8ek6jq0gk3ymyqfrquhsk84ug4ln/circle2"
)

const denom = "ugnot" // 1 GNOT = 1,000,000 ugnot

var circles []*circle2.Circle

// Saver record: public, per address, updated automatically.
type record struct {
	finished  int // circles finished
	onTime    int // payments made before the round deadline
	late      int // payments made after the deadline
	missed    int // rounds missed (deposit used)
	defaulted int // rounds missed with no deposit left
}

var records = map[string]*record{}

func rec(a string) *record {
	r := records[a]
	if r == nil {
		r = &record{}
		records[a] = r
	}
	return r
}

func now() int64 { return time.Now().Unix() }

func sentOnly(want int64) {
	sent := unsafe.OriginSend()
	if want == 0 {
		if len(sent) != 0 {
			panic("this does not need any coins. Please send nothing")
		}
		return
	}
	if len(sent) != 1 || sent[0].Denom != denom {
		panic("send exactly the right amount in GNOT (ugnot) with this call")
	}
}

// CreateCircle starts a new circle. The creator joins it automatically and
// locks the deposit (send it with this call). amount, deposit are in ugnot.
// periodSeconds is how long each round lasts. cleanOnly keeps out savers
// who have missed a payment before. Returns the circle number.
func CreateCircle(cur realm, name string, amount int64, size int, deposit int64, periodSeconds int64, cleanOnly bool) int {
	caller := mustBeUser(cur)
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 40 {
		panic("give your circle a name (up to 40 letters)")
	}
	c, err := circle2.New(name, amount, size, deposit, periodSeconds, cleanOnly)
	check(err)
	sentOnly(deposit)
	check(c.Join(caller.String(), sentAmount(), now()))
	circles = append(circles, c)
	return len(circles) - 1
}

func sentAmount() int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	return sent[0].Amount
}

// Join adds the caller to a circle. Send exactly the circle's deposit.
func Join(cur realm, circleID int) {
	caller := mustBeUser(cur)
	c := get(circleID)
	if c.CleanOnly() {
		if r := records[caller.String()]; r != nil && r.missed > 0 {
			panic("this circle only accepts savers with no missed payments")
		}
	}
	sentOnly(c.Deposit())
	check(c.Join(caller.String(), sentAmount(), now()))
}

// Pay takes the caller's share from the coins sent with the call.
// When everyone has paid, the pot goes out on its own.
func Pay(cur realm, circleID int) {
	caller := mustBeUser(cur)
	c := get(circleID)
	sentOnly(c.Amount())
	res, err := c.Pay(caller.String(), sentAmount(), now())
	check(err)
	finish(cur, res)
}

// Offer says "I will take this much less (ugnot) when it is my turn".
// 0 withdraws the offer.
func Offer(cur realm, circleID int, discount int64) {
	caller := mustBeUser(cur)
	sentOnly(0)
	check(get(circleID).Offer(caller.String(), discount))
}

// Settle closes a round after its deadline. Anyone can call it.
func Settle(cur realm, circleID int) {
	mustBeUser(cur)
	sentOnly(0)
	res, err := get(circleID).Settle(now())
	check(err)
	finish(cur, res)
}

// finish applies the payments and record updates a rule call produced.
func finish(cur realm, res circle2.Result) {
	for _, e := range res.Events {
		r := rec(e.Addr)
		switch e.Kind {
		case "ontime":
			r.onTime++
		case "late":
			r.late++
		case "missed":
			r.missed++
		case "defaulted":
			r.defaulted++
		case "finished":
			r.finished++
		}
	}
	if len(res.Transfers) == 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, t := range res.Transfers {
		if t.Amount > 0 {
			b.SendCoins(cur.Address(), address(t.To), chain.NewCoins(chain.NewCoin(denom, t.Amount)))
		}
	}
}

func mustBeUser(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("please use your wallet to do this")
	}
	return cur.Previous().Address()
}

func get(id int) *circle2.Circle {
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

func badge(a string) string {
	r := records[a]
	if r == nil || (r.finished == 0 && r.onTime == 0 && r.late == 0 && r.missed == 0) {
		return "New saver"
	}
	return strconv.Itoa(r.finished) + " done · " + strconv.Itoa(r.missed) + " missed"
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
		return "# Circle not found\n"
	}
	return renderCircle(circles[id])
}

func renderList() string {
	out := "# Rotara\n\nSave together. Everyone pays a share each round and one person takes the whole pot, until everyone has had a turn. Everyone locks a small deposit, and each saver has a public record.\n\n"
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
		out += "- [" + c.Name() + "](:" + strconv.Itoa(i) + ") — " + gnot(c.Amount()) + " each, " + state + "\n"
	}
	return out
}

func renderCircle(c *circle2.Circle) string {
	out := "# " + c.Name() + "\n\n"
	out += "**Pot:** " + gnot(c.Pot()) + " · **Share:** " + gnot(c.Amount()) + " each · **Deposit:** " + gnot(c.Deposit()) + "\n\n"
	switch {
	case c.Done():
		out += "**This circle has finished.** Deposits were returned. 🎉\n\n"
	case !c.IsFull():
		out += "**Waiting for people:** " + strconv.Itoa(len(c.Members())) + " of " + strconv.Itoa(c.Size()) + " have joined.\n\n"
	default:
		out += "**Round " + strconv.Itoa(c.Round()+1) + " of " + strconv.Itoa(c.Size()) + "** · " +
			strconv.Itoa(c.PaidCount()) + " of " + strconv.Itoa(c.Size()) + " paid\n\n"
	}
	out += "## People\n\n"
	turn := c.Turn()
	for i, m := range c.Members() {
		mark := "⬜"
		if c.HasPaid(m) {
			mark = "✅"
		}
		crown := ""
		if m == turn {
			crown = " 👑"
		}
		offer := ""
		if o := c.OfferOf(m); o > 0 {
			offer = " · offered to take " + gnot(o) + " less"
		}
		out += "- " + mark + " Member " + strconv.Itoa(i+1) + " (" + badge(m) + ")" + crown + offer + "\n"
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

func itoa(n int) string { return strconv.Itoa(n) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }

func circleJSON(id int, c *circle2.Circle) string {
	out := "{\"id\":" + itoa(id) +
		",\"name\":" + strconv.Quote(c.Name()) +
		",\"amount\":" + i64(c.Amount()) +
		",\"size\":" + itoa(c.Size()) +
		",\"deposit\":" + i64(c.Deposit()) +
		",\"period\":" + i64(c.Period()) +
		",\"deadline\":" + i64(c.Deadline()) +
		",\"cleanOnly\":" + strconv.FormatBool(c.CleanOnly()) +
		",\"round\":" + itoa(c.Round()) +
		",\"done\":" + strconv.FormatBool(c.Done()) +
		",\"full\":" + strconv.FormatBool(c.IsFull()) +
		",\"paidCount\":" + itoa(c.PaidCount()) +
		",\"turn\":" + strconv.Quote(c.Turn()) + ",\"members\":["
	for i, m := range c.Members() {
		if i > 0 {
			out += ","
		}
		r := records[m]
		if r == nil {
			r = &record{}
		}
		out += "{\"addr\":" + strconv.Quote(m) +
			",\"paid\":" + strconv.FormatBool(c.HasPaid(m)) +
			",\"deposit\":" + i64(c.DepositLeft(m)) +
			",\"offer\":" + i64(c.OfferOf(m)) +
			",\"earned\":" + i64(c.Earned(m)) +
			",\"hadTurn\":" + strconv.FormatBool(c.HadTurn(m)) +
			",\"missedHere\":" + itoa(c.Missed(m)) +
			",\"defaultedHere\":" + strconv.FormatBool(c.Defaulted(m)) +
			",\"done\":" + itoa(r.finished) +
			",\"onTime\":" + itoa(r.onTime) +
			",\"late\":" + itoa(r.late) +
			",\"missed\":" + itoa(r.missed) +
			",\"defaulted\":" + itoa(r.defaulted) + "}"
	}
	return out + "]}"
}
