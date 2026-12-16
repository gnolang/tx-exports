package nauarch

import (
	"chain"
	"chain/banker"
	"errors"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	SkinFundPct       = 50
	NauarchDailyLimit = 10
	PrizeMinWins      = 3
	PrizeAhead        = 2
)

var PrizeShares = []int64{50, 30, 20}

var (
	ErrOnlyUgnot   = errors.New("nauarch: send only ugnot")
	ErrNoDeposit   = errors.New("nauarch: send ugnot to add to the prize fund")
	ErrPrizeLate   = errors.New("nauarch: a prize is announced for one of the next two seasons, before it starts")
	ErrPrizeAmount = errors.New("nauarch: the prize must be more than zero")
	ErrPrizeFund   = errors.New("nauarch: the prize fund does not hold that much")
	ErrPrizeSet    = errors.New("nauarch: that season's prize is already announced")
	ErrNoPrize     = errors.New("nauarch: no prize is announced for that season")
	ErrPrizeOpen   = errors.New("nauarch: that season has not ended yet")
	ErrPrizePaid   = errors.New("nauarch: that season's prize is already settled")
	ErrPrizeKept   = errors.New("nauarch: a prize cannot be withdrawn once its season has started")
	ErrDailyLimit  = errors.New("nauarch: you have used today's challenges against his side, come back tomorrow")
)

type Prize struct {
	Amount   int64
	Paid     bool
	Returned int64
	Winners  []address
	Amounts  []int64
}

var (
	prizeFund int64
	prizes    avl.Tree
)

func PrizeFund() int64 {
	return prizeFund
}

func DepositPrize(cur realm) {
	amount := paid(cur)
	if amount <= 0 {
		panic(ErrNoDeposit)
	}
	prizeFund += amount
	chain.Emit("PrizeDeposited", "from", cur.Previous().Address().String(), "ugnot", strconv.FormatInt(amount, 10), "fund", strconv.FormatInt(prizeFund, 10))
}

func AnnouncePrize(cur realm, season int, amount int64) {
	admin.AssertOwnedBy(cur.Previous().Address())
	if season <= seasonNow() || season > seasonNow()+PrizeAhead {
		panic(ErrPrizeLate)
	}
	if prizes.Has(key(season)) {
		panic(ErrPrizeSet)
	}
	if amount <= 0 {
		panic(ErrPrizeAmount)
	}
	if amount > prizeFund {
		panic(ErrPrizeFund)
	}
	prizeFund -= amount
	prizes.Set(key(season), &Prize{Amount: amount})
	chain.Emit("PrizeAnnounced", "season", strconv.Itoa(season), "ugnot", strconv.FormatInt(amount, 10))
}

func CancelPrize(cur realm, season int) {
	admin.AssertOwnedBy(cur.Previous().Address())
	p, ok := prizeOf(season)
	if !ok {
		panic(ErrNoPrize)
	}
	if season <= seasonNow() {
		panic(ErrPrizeKept)
	}
	prizeFund += p.Amount
	prizes.Remove(key(season))
	chain.Emit("PrizeCancelled", "season", strconv.Itoa(season), "ugnot", strconv.FormatInt(p.Amount, 10))
}

func prizeOf(season int) (*Prize, bool) {
	p, ok := prizes.Get(key(season)).(*Prize)
	return p, ok
}

func PaySeasonPrize(cur realm, season int) {
	p, ok := prizeOf(season)
	if !ok {
		panic(ErrNoPrize)
	}
	if season >= seasonNow() {
		panic(ErrPrizeOpen)
	}
	if p.Paid {
		panic(ErrPrizePaid)
	}
	p.Paid = true
	var given int64
	if s, ok := findSeason(season); ok {
		for _, st := range s.ByPrize {
			if len(p.Winners) == len(PrizeShares) {
				break
			}
			if st.PrizeWins < PrizeMinWins {
				continue
			}
			amount := p.Amount * PrizeShares[len(p.Winners)] / 100
			p.Winners = append(p.Winners, st.Addr)
			p.Amounts = append(p.Amounts, amount)
			given += amount
		}
	}
	p.Returned = p.Amount - given
	prizeFund += p.Returned
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for i, w := range p.Winners {
		bank.SendCoins(cur.Address(), w, chain.Coins{chain.NewCoin("ugnot", p.Amounts[i])})
		chain.Emit("PrizePaid", "season", strconv.Itoa(season), "place", strconv.Itoa(i+1), "captain", w.String(), "ugnot", strconv.FormatInt(p.Amounts[i], 10))
	}
	chain.Emit("PrizeSettled", "season", strconv.Itoa(season), "paid", strconv.FormatInt(given, 10), "returned", strconv.FormatInt(p.Returned, 10))
}

func countFight(c *Captain) {
	if day := today(); c.FightDay != day {
		c.FightDay = day
		c.Fights = 0
	}
	if c.Fights >= NauarchDailyLimit {
		panic(ErrDailyLimit)
	}
	c.Fights++
}

func returnFight(b *Battle) {
	if !b.VsNauarch {
		return
	}
	c, ok := captainOf(b.Sides[0].Captain)
	if ok && c.FightDay == today() && c.FightDay == b.Opened/BlocksPerDay && c.Fights > 0 {
		c.Fights--
	}
}

func seasonAt(height int64) int {
	return int(height / BlocksPerDay / DaysPerSeason)
}

func prizeCredit(b *Battle, addr address, xp int) {
	if !b.VsNauarch || !b.Sides[0].Valid || xp <= 0 || seasonAt(b.Opened) != seasonNow() {
		return
	}
	s := seasonOf(seasonNow())
	st := standingOf(s, addr)
	st.PrizePoints += xp * int(Tiers[b.Tier].Share)
	st.PrizeWins++
	st.PrizeAt = now()
	if st.PrizeWins >= PrizeMinWins {
		s.ByPrize = rankPrize(s.ByPrize, st)
	}
}

func prizeAhead(a, b *Standing) bool {
	if a.PrizePoints != b.PrizePoints {
		return a.PrizePoints > b.PrizePoints
	}
	if a.PrizeAt != b.PrizeAt {
		return a.PrizeAt < b.PrizeAt
	}
	return a.Addr.String() < b.Addr.String()
}

func rankPrize(list []*Standing, st *Standing) []*Standing {
	out := make([]*Standing, 0, SeasonBoard+1)
	for _, x := range list {
		if x != st {
			out = append(out, x)
		}
	}
	at := len(out)
	for i, x := range out {
		if prizeAhead(st, x) {
			at = i
			break
		}
	}
	out = append(out, nil)
	copy(out[at+1:], out[at:])
	out[at] = st
	if len(out) > SeasonBoard {
		out = out[:SeasonBoard]
	}
	return out
}

func prizeJSON(season int) string {
	board := ""
	if s, ok := findSeason(season); ok {
		for i, st := range s.ByPrize {
			if i > 0 {
				board += ","
			}
			board += `{"account":` + q(st.Addr.String()) + `,"name":` + q(name(st.Addr)) + `,"points":` + strconv.Itoa(st.PrizePoints) + `,"wins":` + strconv.Itoa(st.PrizeWins) + `}`
		}
	}
	tail := `,"prize_fund":` + strconv.FormatInt(prizeFund, 10) + `,"prize_min_wins":` + strconv.Itoa(PrizeMinWins) + `,"by_prize":[` + board + `]`
	p, ok := prizeOf(season)
	if !ok {
		return `,"prize":0,"prize_paid":false,"prize_returned":0,"prize_winners":[]` + tail
	}
	parts := ""
	for i, w := range p.Winners {
		if i > 0 {
			parts += ","
		}
		parts += `{"account":` + q(w.String()) + `,"name":` + q(name(w)) + `,"ugnot":` + strconv.FormatInt(p.Amounts[i], 10) + `}`
	}
	return `,"prize":` + strconv.FormatInt(p.Amount, 10) + `,"prize_paid":` + strconv.FormatBool(p.Paid) + `,"prize_returned":` + strconv.FormatInt(p.Returned, 10) + `,"prize_winners":[` + parts + `]` + tail
}

func prizeRules() string {
	return "It is split " + strconv.FormatInt(PrizeShares[0], 10) + "/" + strconv.FormatInt(PrizeShares[1], 10) + "/" + strconv.FormatInt(PrizeShares[2], 10) +
		" among the top three captains by prize points. Points come only from wins against the Nauarch's side with a fleet the realm proved legal: the XP of that win times the rung (Brack 1, Hale 2, Sorn 3, the Nauarch 4), in battles opened during the season. A captain needs at least " +
		strconv.Itoa(PrizeMinWins) + " such wins. Duels and losses earn no points, playing costs no GNOT, and a place nobody takes goes back to the fund.\n\n"
}

func prizeLine(season int) string {
	p, ok := prizeOf(season)
	if !ok {
		return "No GNOT prize is announced for this season. Open prize fund: " + gnot(prizeFund) + ".\n\n"
	}
	out := "**Prize: " + gnot(p.Amount) + "**, fixed before the season began. " + prizeRules()
	switch {
	case p.Paid && len(p.Winners) == 0:
		out += "Settled: no captain qualified, so " + gnot(p.Returned) + " went back to the fund.\n\n"
	case p.Paid:
		for i, w := range p.Winners {
			out += strconv.Itoa(i+1) + ". " + captainLink(w) + ": " + gnot(p.Amounts[i]) + "\n"
		}
		out += "\nSettled; " + gnot(p.Returned) + " went back to the fund.\n\n"
	case season < seasonNow():
		out += "The season is over and the prize waits for anyone to call PaySeasonPrize.\n\n"
	}
	return out + prizeBoard(season)
}

func prizeBoard(season int) string {
	s, ok := findSeason(season)
	if !ok || len(s.ByPrize) == 0 {
		return "No captain has the " + strconv.Itoa(PrizeMinWins) + " wins for the prize yet.\n\n"
	}
	out := "| Prize place | Captain | Points | Wins |\n|---|---|---|---|\n"
	for i, st := range s.ByPrize {
		out += "| " + strconv.Itoa(i+1) + " | " + captainLink(st.Addr) + " | " + strconv.Itoa(st.PrizePoints) + " | " + strconv.Itoa(st.PrizeWins) + " |\n"
	}
	return out + "\n"
}
