package quester

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Quester Streak. Check in daily, spin for GNOT, play rock paper
// scissors, invite friends, climb the leaderboard. The daily check-in
// owns the streak and base points, and grants one spin credit. An extra
// spin costs 5 GNOT, sent with the call, which goes into the season
// pot. Spin pays GNOT prizes from the season pot, or nothing. PlayRPS
// is a second daily game: it pays only the win/draw bonus and a ticket
// on a win.
//
// Stake is safe. It only adds a points boost and a bonus ticket. It is
// never lost or slashed. Missing a day only resets the streak.
//
// Time is block height. One day is 100 blocks. At about 5 seconds per
// block that is about 8 minutes. Demo tuning, so a full season runs
// inside one session. A 7 day season is 700 blocks.
//
// Draw, RPS pick, and spin randomness use the block height. Anyone can read it,
// anyone can predict it. Fine for a testnet demo. Not for real money.
//
// v1 (gno.land/r/.../survivor) and the first v2 deploy
// (gno.land/r/.../survivor2) are immutable and untouched. This is the
// renamed realm, Quester Streak. CheckIn is the daily action. PlayRPS
// is a second daily game.

const (
	stakeAmount  = 10_000_000 // 10 GNOT, in ugnot
	spinPrice    = 5_000_000  // 5 GNOT per paid spin, in ugnot
	basePoints   = 100        // points per play, before multiplier
	blocksPerDay = 100
	maxWinners   = 3
)

// RPS outcome codes, returned by PlayRPS and stored per player.
const (
	outcomeLoss = -1
	outcomeDraw = 0
	outcomeWin  = 1
)

var (
	seasons      avl.Tree
	players      avl.Tree
	nextSeasonID int
)

type seasonState struct {
	id          int
	name        string
	creator     address
	startHeight int64
	endHeight   int64
	pot         int64
	ended       bool
	winners     []address
	winnerShare int64
	tickets     []address // one entry per ticket, in draw order
}

type playerState struct {
	user          address
	staked        bool
	points        int64
	streak        int64
	longest       int64
	tickets       int64
	spinCredits   int64
	lastDay       int64 // -1 means never played RPS
	lastCheckInDay int64 // -1 means never checked in
	referrer      address
	lastChainPick int64 // 0 rock, 1 paper, 2 scissors, -1 never played
	lastOutcome   int64 // 1 win, 0 draw, -1 loss, -2 never played
	lastSpinPrize int64 // -1 means never spun
}

// SeasonInfo is the read view of one season.
type SeasonInfo struct {
	ID          int
	Name        string
	Creator     address
	StartHeight int64
	EndHeight   int64
	Pot         int64
	Ended       bool
	Winners     []address
	WinnerShare int64
	Tickets     int64
}

// PlayerInfo is the read view of one player in one season.
type PlayerInfo struct {
	User          address
	Staked        bool
	Points        int64
	Streak        int64
	Longest       int64
	Tickets       int64
	SpinCredits   int64
	Referrer      address
	LastChainPick int64 // -1 means never played
	LastOutcome   int64 // 1 win, 0 draw, -1 loss, -2 never played
	LastSpinPrize int64 // -1 means never spun
}

type payout struct {
	to     address
	amount int64
}

// CreateSeason starts a season. Send the pot with the call.
func CreateSeason(cur realm, name string, days int) int {
	runtime.AssertOriginCall()
	pot := unsafe.OriginSend().AmountOf("ugnot")
	creator := cur.Previous().Address()
	return createSeason(name, days, pot, creator, runtime.ChainHeight())
}

func createSeason(name string, days int, pot int64, creator address, height int64) int {
	if name == "" {
		panic("name required")
	}
	if days < 1 {
		panic("days must be at least 1")
	}
	if pot <= 0 {
		panic("pot must be positive")
	}
	id := nextSeasonID
	nextSeasonID++
	st := &seasonState{
		id:          id,
		name:        name,
		creator:     creator,
		startHeight: height,
		endHeight:   height + int64(days)*blocksPerDay,
		pot:         pot,
	}
	seasons.Set(seasonKey(id), st)
	return id
}

// Stake locks 10 GNOT for one season. Send exactly 10 GNOT with the call.
// Referrer is optional: pass an empty address for none. It is set once,
// at first stake, and never changes. A referrer earns 10 percent of the
// player's RPS points, rounded down, as bonus points.
func Stake(cur realm, seasonID int, referrer address) {
	runtime.AssertOriginCall()
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent != stakeAmount {
		panic("stake is exactly 10 GNOT")
	}
	stake(seasonID, cur.Previous().Address(), referrer)
}

func stake(seasonID int, user address, referrer address) {
	st := mustSeason(seasonID)
	if st.ended {
		panic("season ended")
	}
	if referrer.String() != "" && referrer == user {
		panic("cannot refer yourself")
	}
	ps := getPlayer(seasonID, user)
	if ps.staked {
		panic("already staked")
	}
	ps.staked = true
	if ps.referrer.String() == "" {
		ps.referrer = referrer
	}
}

// Unstake returns the full 10 GNOT. Works any time, even after the season ends.
func Unstake(cur realm, seasonID int) {
	user := cur.Previous().Address()
	unstake(seasonID, user)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), user, chain.Coins{{"ugnot", stakeAmount}})
}

func unstake(seasonID int, user address) {
	mustSeason(seasonID)
	ps := getPlayer(seasonID, user)
	if !ps.staked {
		panic("not staked")
	}
	ps.staked = false
}

// CheckIn is the daily action, one check-in per day per user per season.
// It advances the streak and pays base points, 100 times 1 + 0.1 per
// streak day, capped at 2x. It also grants 1 spin credit. A missed day
// resets the streak. The referrer earns 10 percent of the base points.
func CheckIn(cur realm, seasonID int) {
	checkIn(seasonID, cur.Previous().Address(), runtime.ChainHeight())
}

func checkIn(seasonID int, user address, height int64) {
	st := mustSeason(seasonID)
	if st.ended {
		panic("season ended")
	}
	day := dayIndex(height, st.startHeight)
	if day < 0 {
		panic("season not started")
	}
	if height >= st.endHeight {
		panic("season over")
	}
	ps := getPlayer(seasonID, user)
	if ps.lastCheckInDay == day {
		panic("already checked in today")
	}
	if ps.lastCheckInDay == day-1 {
		ps.streak++
	} else {
		ps.streak = 1
	}
	if ps.streak > ps.longest {
		ps.longest = ps.streak
	}
	earned := calcPoints(ps.streak)
	ps.points += earned
	ps.spinCredits++
	ps.lastCheckInDay = day
	if ps.referrer.String() != "" {
		bonus := earned / 10
		if bonus > 0 {
			ref := getPlayer(seasonID, ps.referrer)
			ref.points += bonus
		}
	}
}

// PlayRPS is a second daily game, one game per day per user per season.
// Choice is 0 rock, 1 paper, 2 scissors. Any other choice panics.
// It does NOT touch the streak and does NOT pay base points: CheckIn
// owns those. It pays only the win/draw bonus, +30 on a win, +10 on a
// draw, +0 on a loss, and grants one extra raffle ticket on a win.
// Returns the chain pick (0 rock, 1 paper, 2 scissors) and the outcome
// (1 win, 0 draw, -1 loss).
func PlayRPS(cur realm, seasonID int, choice int) (int, int) {
	return playRPS(seasonID, cur.Previous().Address(), choice, runtime.ChainHeight())
}

func playRPS(seasonID int, user address, choice int, height int64) (int, int) {
	if choice < 0 || choice > 2 {
		panic("invalid choice")
	}
	st := mustSeason(seasonID)
	if st.ended {
		panic("season ended")
	}
	day := dayIndex(height, st.startHeight)
	if day < 0 {
		panic("season not started")
	}
	if height >= st.endHeight {
		panic("season over")
	}
	ps := getPlayer(seasonID, user)
	if ps.lastDay == day {
		panic("already played today")
	}
	pick := chainPick(height)
	outcome := rpsOutcome(choice, pick)
	ps.lastChainPick = int64(pick)
	ps.lastOutcome = int64(outcome)
	earned := rpsBonus(outcome)
	ps.points += earned
	if outcome == outcomeWin {
		ps.tickets++
		st.tickets = append(st.tickets, user)
	}
	ps.lastDay = day
	if ps.referrer.String() != "" {
		bonus := earned / 10
		if bonus > 0 {
			ref := getPlayer(seasonID, ps.referrer)
			ref.points += bonus
		}
	}
	return pick, outcome
}

// Spin spends 1 spin credit if the player has one, otherwise it costs
// exactly 5 GNOT, sent with the call, which goes into the season pot.
// A free spin must send nothing. No credit and no exact 5 GNOT panics.
// Spinning never consumes a raffle ticket. It pays a GNOT prize from the
// season pot, or 0, which means empty, not lucky. Prizes are multiples
// of 10 GNOT: 30 GNOT at about 1 percent, 20 GNOT at about 5 percent,
// 10 GNOT at about 10 percent, empty the rest. Expected payout is about
// 2.3 GNOT per spin. The prize never exceeds the pot: if the pot cannot
// cover the drawn prize, the spin pays 0 instead. The paid 5 GNOT goes
// into the pot before the draw, so it can help cover the prize.
func Spin(cur realm, seasonID int) int64 {
	sent := unsafe.OriginSend().AmountOf("ugnot")
	prize := spin(seasonID, cur.Previous().Address(), runtime.ChainHeight(), sent)
	if prize > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(), cur.Previous().Address(), chain.Coins{{"ugnot", prize}})
	}
	return prize
}

func spin(seasonID int, user address, height int64, sent int64) int64 {
	st := mustSeason(seasonID)
	if st.ended {
		panic("season ended")
	}
	if height >= st.endHeight {
		panic("season over")
	}
	ps := getPlayer(seasonID, user)
	if ps.spinCredits > 0 {
		if sent != 0 {
			panic("free spin sends no coins")
		}
		ps.spinCredits--
	} else {
		if sent != spinPrice {
			panic("spin costs exactly 5 GNOT")
		}
		st.pot += spinPrice
	}
	prize := spinDraw(height)
	if prize > st.pot {
		prize = 0
	}
	if prize > 0 {
		st.pot -= prize
	}
	ps.lastSpinPrize = prize
	return prize
}

// EndSeason draws winners and pays them. Anyone may call it once the
// season is over. Winners split the pot equally, first winner takes
// the remainder. No tickets means the pot goes back to the creator.
func EndSeason(cur realm, seasonID int) {
	payments := endSeason(seasonID, runtime.ChainHeight())
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, p := range payments {
		if p.amount > 0 {
			b.SendCoins(cur.Address(), p.to, chain.Coins{{"ugnot", p.amount}})
		}
	}
}

func endSeason(seasonID int, height int64) []payout {
	st := mustSeason(seasonID)
	if st.ended {
		panic("season already ended")
	}
	if height < st.endHeight {
		panic("season not over yet")
	}
	st.ended = true
	if len(st.tickets) == 0 {
		return []payout{{to: st.creator, amount: st.pot}}
	}
	winners := drawWinners(st.tickets, height, maxWinners)
	st.winners = winners
	share := st.pot / int64(len(winners))
	st.winnerShare = share
	out := []payout{}
	for i, w := range winners {
		amt := share
		if i == 0 {
			amt = st.pot - share*int64(len(winners)-1)
		}
		out = append(out, payout{to: w, amount: amt})
	}
	return out
}

// GetSeason returns one season.
func GetSeason(seasonID int) SeasonInfo {
	st := mustSeason(seasonID)
	return SeasonInfo{
		ID:          st.id,
		Name:        st.name,
		Creator:     st.creator,
		StartHeight: st.startHeight,
		EndHeight:   st.endHeight,
		Pot:         st.pot,
		Ended:       st.ended,
		Winners:     st.winners,
		WinnerShare: st.winnerShare,
		Tickets:     int64(len(st.tickets)),
	}
}

// GetPlayer returns one player in one season. Zero stats if never played.
func GetPlayer(seasonID int, user address) PlayerInfo {
	mustSeason(seasonID)
	ps := findPlayer(seasonID, user)
	if ps == nil {
		return PlayerInfo{User: user, LastChainPick: -1, LastOutcome: -2, LastSpinPrize: -1}
	}
	return toPlayerInfo(ps)
}

// LeaderboardPoints returns the top 10 players by points.
func LeaderboardPoints(seasonID int) []PlayerInfo {
	mustSeason(seasonID)
	return topPlayers(seasonID, 10, true)
}

// LeaderboardStreaks returns the top 10 players by longest streak.
func LeaderboardStreaks(seasonID int) []PlayerInfo {
	mustSeason(seasonID)
	return topPlayers(seasonID, 10, false)
}

// LatestSeasonID returns the newest season id.
func LatestSeasonID() int {
	if nextSeasonID == 0 {
		panic("no seasons yet")
	}
	return nextSeasonID - 1
}

func Render(path string) string {
	if nextSeasonID == 0 {
		return "# Quester Streak\n\nNo seasons yet.\n"
	}
	id := nextSeasonID - 1
	st := mustSeason(id)
	height := runtime.ChainHeight()
	out := "# Quester Streak\n\n"
	out += ufmt.Sprintf("Season %d: %s\n", st.id, st.name)
	if st.ended {
		out += "Status: ended\n"
	} else {
		out += ufmt.Sprintf("Status: live, ends at height %d (%d blocks left)\n",
			st.endHeight, st.endHeight-height)
	}
	out += ufmt.Sprintf("Pot: %d ugnot, tickets: %d\n", st.pot, len(st.tickets))
	out += "Check in once a day for points and a spin. Spin for GNOT prizes from the pot, 10, 20 or 30 GNOT, or nothing. Extra spins cost 5 GNOT. Play rock paper scissors once a day for bonus points and a ticket on a win.\n"
	if st.ended && len(st.winners) > 0 {
		out += ufmt.Sprintf("Winners: %d, %d ugnot each\n", len(st.winners), st.winnerShare)
		for _, w := range st.winners {
			out += "* " + w.String() + "\n"
		}
	}
	out += "\nTop by points:\n"
	for i, p := range topPlayers(id, 10, true) {
		out += ufmt.Sprintf("%d. %s %d points, streak %d, %d tickets\n",
			i+1, p.User.String(), p.Points, p.Streak, p.Tickets)
	}
	out += "\nTop by longest streak:\n"
	for i, p := range topPlayers(id, 10, false) {
		out += ufmt.Sprintf("%d. %s %d days, %d points\n",
			i+1, p.User.String(), p.Longest, p.Points)
	}
	if path != "" && path != "/" {
		addrStr := strings.TrimPrefix(path, "/")
		out += "\n"
		v := players.Get(strconv.Itoa(id) + ":" + addrStr)
		if v == nil {
			out += "No activity for " + addrStr + " this season.\n"
		} else {
			ps := v.(*playerState)
			staked := "no"
			if ps.staked {
				staked = "yes"
			}
			lastGame := "never played"
			if ps.lastDay >= 0 {
				lastGame = ufmt.Sprintf("chain picked %s, %s",
					pickName(ps.lastChainPick), outcomeName(ps.lastOutcome))
			}
			lastSpin := "never spun"
			if ps.lastSpinPrize >= 0 {
				lastSpin = ufmt.Sprintf("%d ugnot", ps.lastSpinPrize)
			}
			out += ufmt.Sprintf("You: %d points, streak %d, longest %d, tickets %d, spins %d, staked %s, last game: %s, last spin: %s\n",
				ps.points, ps.streak, ps.longest, ps.tickets, ps.spinCredits, staked, lastGame, lastSpin)
		}
	}
	return out
}

// calcPoints pays 100 per play, times 1 + 0.1 per streak day, capped at 2x.
func calcPoints(streak int64) int64 {
	mult := 10 + streak
	if mult > 20 {
		mult = 20
	}
	return basePoints * mult / 10
}

func dayIndex(height, start int64) int64 {
	if height < start {
		return -1
	}
	return (height - start) / blocksPerDay
}

// chainPick derives the chain's RPS pick, 0 rock, 1 paper, 2 scissors,
// from a block height. Height is public, so the pick is predictable.
// Demo only.
func chainPick(height int64) int {
	state := height % 2147483648
	if state < 0 {
		state = -state
	}
	state = (state*1103515245 + 12345) % 2147483648
	return int(state % 3)
}

// rpsOutcome scores one game: 1 win, 0 draw, -1 loss.
func rpsOutcome(player, chain int) int {
	diff := (player - chain + 3) % 3
	if diff == 0 {
		return outcomeDraw
	}
	if diff == 1 {
		return outcomeWin
	}
	return outcomeLoss
}

// rpsBonus pays +30 on a win, +10 on a draw, +0 on a loss.
func rpsBonus(outcome int) int64 {
	if outcome == outcomeWin {
		return 30
	}
	if outcome == outcomeDraw {
		return 10
	}
	return 0
}

// pickName spells out an RPS pick for the render view.
func pickName(p int64) string {
	switch p {
	case 0:
		return "rock"
	case 1:
		return "paper"
	case 2:
		return "scissors"
	default:
		return "none"
	}
}

// outcomeName spells out an RPS outcome for the render view.
func outcomeName(o int64) string {
	switch o {
	case 1:
		return "win"
	case 0:
		return "draw"
	case -1:
		return "loss"
	default:
		return "never played"
	}
}

// spinDraw derives a spin prize in ugnot from a block height. 30 GNOT
// at about 1 percent, 20 GNOT at about 5 percent, 10 GNOT at about
// 10 percent, 0 the rest, about 84 percent empty. Expected payout is
// about 2.3 GNOT per spin. The draw reads the HIGH bits of the
// generator: the low bits of this LCG are badly distributed. Height is
// public, so the spin is predictable. Demo only.
func spinDraw(height int64) int64 {
	state := height % 2147483648
	if state < 0 {
		state = -state
	}
	state = (state*1103515245 + 12345) % 2147483648
	roll := int((state >> 16) % 100)
	switch {
	case roll < 1:
		return 30_000_000
	case roll < 6:
		return 20_000_000
	case roll < 16:
		return 10_000_000
	default:
		return 0
	}
}

// drawWinners picks distinct ticket holders from the height seed.
// Height is public, so the draw is predictable. Demo only.
func drawWinners(tickets []address, seed int64, count int) []address {
	winners := []address{}
	if len(tickets) == 0 || count < 1 {
		return winners
	}
	state := seed % 2147483648
	if state < 0 {
		state = -state
	}
	for len(winners) < count {
		state = (state*1103515245 + 12345) % 2147483648
		pick := tickets[state%int64(len(tickets))]
		dup := false
		for _, w := range winners {
			if w == pick {
				dup = true
				break
			}
		}
		if !dup {
			winners = append(winners, pick)
		}
		if len(winners) == distinctCount(tickets) {
			break
		}
	}
	return winners
}

func distinctCount(tickets []address) int {
	n := 0
	for i, t := range tickets {
		dup := false
		for j := 0; j < i; j++ {
			if tickets[j] == t {
				dup = true
				break
			}
		}
		if !dup {
			n++
		}
	}
	return n
}

func topPlayers(seasonID int, limit int, byPoints bool) []PlayerInfo {
	prefix := strconv.Itoa(seasonID) + ":"
	list := []PlayerInfo{}
	players.Iterate("", "", func(key string, value any) bool {
		if strings.HasPrefix(key, prefix) {
			list = append(list, toPlayerInfo(value.(*playerState)))
		}
		return false
	})
	for i := 1; i < len(list); i++ {
		for j := i; j > 0; j-- {
			better := false
			if byPoints {
				better = list[j].Points > list[j-1].Points
			} else {
				better = list[j].Longest > list[j-1].Longest
			}
			if !better {
				break
			}
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	if len(list) > limit {
		list = list[:limit]
	}
	return list
}

func toPlayerInfo(ps *playerState) PlayerInfo {
	return PlayerInfo{
		User:          ps.user,
		Staked:        ps.staked,
		Points:        ps.points,
		Streak:        ps.streak,
		Longest:       ps.longest,
		Tickets:       ps.tickets,
		SpinCredits:   ps.spinCredits,
		Referrer:      ps.referrer,
		LastChainPick: ps.lastChainPick,
		LastOutcome:   ps.lastOutcome,
		LastSpinPrize: ps.lastSpinPrize,
	}
}

func mustSeason(seasonID int) *seasonState {
	v := seasons.Get(seasonKey(seasonID))
	if v == nil {
		panic("unknown season")
	}
	return v.(*seasonState)
}

func getPlayer(seasonID int, user address) *playerState {
	ps := findPlayer(seasonID, user)
	if ps != nil {
		return ps
	}
	ps = &playerState{user: user, lastDay: -1, lastCheckInDay: -1, lastChainPick: -1, lastOutcome: -2, lastSpinPrize: -1}
	players.Set(playerKey(seasonID, user), ps)
	return ps
}

func findPlayer(seasonID int, user address) *playerState {
	v := players.Get(playerKey(seasonID, user))
	if v == nil {
		return nil
	}
	return v.(*playerState)
}

func seasonKey(id int) string {
	return strconv.Itoa(id)
}

func playerKey(seasonID int, user address) string {
	return strconv.Itoa(seasonID) + ":" + user.String()
}
