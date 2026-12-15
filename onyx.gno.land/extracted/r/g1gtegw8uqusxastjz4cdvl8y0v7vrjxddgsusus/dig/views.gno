package dig

import (
	"strconv"
	"strings"
	"time"
)

// Read-only JSON views for the web app and the answer server.

func q(s string) string  { return strconv.Quote(s) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
func unix(t time.Time) string {
	if t.IsZero() {
		return "0"
	}
	return i64(t.Unix())
}
func boolS(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func runJSON(r *Run) string {
	if r == nil {
		return "null"
	}
	return "{" + strings.Join([]string{
		`"player":` + q(r.Player.String()),
		`"date":` + q(r.Date),
		`"portal":` + strconv.Itoa(r.Portal),
		`"scope":` + q(r.Scope),
		`"session":` + q(r.Session),
		`"started":` + unix(r.Started),
		`"finished":` + unix(r.Finished),
		`"submitted":` + boolS(r.Submitted),
		`"verified":` + boolS(r.Verified),
		`"status":` + q(r.Status),
		`"seconds":` + i64(r.Seconds),
		`"moves":` + q(r.Moves),
	}, ",") + "}"
}

// Config tells clients who runs the answer server.
func Config() string {
	return "{" + strings.Join([]string{
		`"owner":` + q(owner.String()),
		`"operator":` + q(operator.String()),
		`"operatorKey":` + q(operatorPubKey),
		`"treasury":` + q(treasury.String()),
		`"today":` + q(today()),
		`"now":` + i64(now().Unix()),
		`"maxStake":` + i64(MaxStake),
		`"maxBack":` + i64(MaxBack),
		`"cutBps":` + i64(CutBps),
	}, ",") + "}"
}

// DayJSON returns one day. Runs are listed with their players only.
func DayJSON(date string) string {
	d := getDay(date)
	if d == nil {
		return "null"
	}
	runs := []string{}
	for _, a := range d.Runs {
		runs = append(runs, runJSON(getRun(date, address(a))))
	}
	return "{" + strings.Join([]string{
		`"date":` + q(d.Date),
		`"commit":` + q(d.Commit),
		`"tlock":` + q(d.Tlock),
		`"drandRound":` + i64(d.DrandRound),
		`"randRound":` + i64(d.RandRound),
		`"random":` + q(d.Random),
		`"secret":` + q(d.Secret),
		`"portal":` + strconv.Itoa(d.Portal),
		`"awarded":` + boolS(d.Awarded),
		`"fraud":` + strconv.Itoa(len(d.Fraud)),
		`"start":` + unix(dayStart(date)),
		`"end":` + unix(dayEnd(date)),
		`"runs":[` + strings.Join(runs, ",") + "]",
	}, ",") + "}"
}

// RunJSON returns one player's Challenge of the Day run.
func RunJSON(date string, player address) string { return runJSON(getRun(date, player)) }

func raceJSON(r *Race) string {
	backs := []string{}
	for _, b := range r.Backs {
		backs = append(backs, `{"backer":`+q(b.Backer.String())+`,"side":`+strconv.Itoa(b.Side)+`,"amount":`+i64(b.Amount)+"}")
	}
	return "{" + strings.Join([]string{
		`"id":` + strconv.Itoa(r.ID),
		`"date":` + q(r.Date),
		`"portal":` + strconv.Itoa(r.Portal),
		`"stake":` + i64(r.Stake),
		`"players":[` + q(r.Players[0].String()) + "," + q(r.Players[1].String()) + "]",
		`"runs":[` + runJSON(r.Runs[0]) + "," + runJSON(r.Runs[1]) + "]",
		`"state":` + q(r.State),
		`"winner":` + strconv.Itoa(r.Winner),
		`"backPot":[` + i64(r.BackPot[0]) + "," + i64(r.BackPot[1]) + "]",
		`"backs":[` + strings.Join(backs, ",") + "]",
		`"cut":` + i64(r.Cut),
		`"result":` + q(r.Result),
	}, ",") + "}"
}

// RaceJSON returns one race.
func RaceJSON(id int) string {
	v := races.Get(strconv.Itoa(id))
	if v == nil {
		return "null"
	}
	return raceJSON(v.(*Race))
}

// RacesJSON lists the races of a day, newest first (at most 100).
func RacesJSON(date string) string {
	out := []string{}
	for id := raceID; id >= 1 && len(out) < 100; id-- {
		v := races.Get(strconv.Itoa(id))
		if v == nil {
			continue
		}
		r := v.(*Race)
		if r.Date == date {
			out = append(out, raceJSON(r))
		}
	}
	return "[" + strings.Join(out, ",") + "]"
}

// PortalJSON returns a Portal's traits, owner and sale price.
func PortalJSON(id int) string {
	t := traitsOf(id)
	own, ok := portalOwner(id)
	o := ""
	if ok {
		o = own.String()
	}
	return "{" + strings.Join([]string{
		`"id":` + strconv.Itoa(id),
		`"tier":` + strconv.Itoa(t.Tier),
		`"core":` + strconv.Itoa(t.Core),
		`"shield":` + boolS(t.Shield),
		`"sigil":` + boolS(t.Sigil),
		`"owner":` + q(o),
		`"price":` + i64(PortalPrice(id)),
	}, ",") + "}"
}

// PlayerJSON returns a wallet's SHARD balance.
func PlayerJSON(a address) string {
	return `{"address":` + q(a.String()) + `,"shard":` + i64(ShardBalance(a)) + "}"
}

// ForSaleJSON lists Portals the operator has put up for sale, with prices.
func ForSaleJSON() string {
	out := []string{}
	forSale.Iterate("", "", func(k string, v any) bool {
		out = append(out, `{"id":`+k+`,"price":`+i64(v.(int64))+"}")
		return false
	})
	return "[" + strings.Join(out, ",") + "]"
}
