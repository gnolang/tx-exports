package survivor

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

// Streak Survivor. Daily check-ins, soft staking, raffle draw at season end.
//
// Stake is safe. It only adds a points boost and a bonus ticket. It is
// never lost or slashed. Missing a day only resets the streak.
//
// Time is block height. One day is 100 blocks. At about 5 seconds per
// block that is about 8 minutes. Demo tuning, so a full season runs
// inside one session. A 7 day season is 700 blocks.
//
// Draw randomness uses the block height at EndSeason. Anyone can read
// it, anyone can predict it. Fine for a testnet demo. Not for real money.

const (
	stakeAmount  = 10_000_000 // 10 GNOT, in ugnot
	basePoints   = 100        // points per check-in, before multiplier
	blocksPerDay = 100
	maxWinners   = 3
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
	user    address
	staked  bool
	points  int64
	streak  int64
	longest int64
	tickets int64
	lastDay int64 // -1 means never checked in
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
	User    address
	Staked  bool
	Points  int64
	Streak  int64
	Longest int64
	Tickets int64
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
func Stake(cur realm, seasonID int) {
	runtime.AssertOriginCall()
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent != stakeAmount {
		panic("stake is exactly 10 GNOT")
	}
	stake(seasonID, cur.Previous().Address())
}

func stake(seasonID int, user address) {
	st := mustSeason(seasonID)
	if st.ended {
		panic("season ended")
	}
	ps := getPlayer(seasonID, user)
	if ps.staked {
		panic("already staked")
	}
	ps.staked = true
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

// CheckIn is one per day per user per season.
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
	if ps.lastDay == day {
		panic("already checked in today")
	}
	if ps.lastDay == day-1 {
		ps.streak++
	} else {
		ps.streak = 1
	}
	if ps.streak > ps.longest {
		ps.longest = ps.streak
	}
	ps.points += calcPoints(ps.streak)
	ps.tickets++
	st.tickets = append(st.tickets, user)
	if ps.staked {
		ps.tickets++
		st.tickets = append(st.tickets, user)
	}
	ps.lastDay = day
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
		return PlayerInfo{User: user}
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
		return "# Streak Survivor\n\nNo seasons yet.\n"
	}
	id := nextSeasonID - 1
	st := mustSeason(id)
	height := runtime.ChainHeight()
	out := "# Streak Survivor\n\n"
	out += ufmt.Sprintf("Season %d: %s\n", st.id, st.name)
	if st.ended {
		out += "Status: ended\n"
	} else {
		out += ufmt.Sprintf("Status: live, ends at height %d (%d blocks left)\n",
			st.endHeight, st.endHeight-height)
	}
	out += ufmt.Sprintf("Pot: %d ugnot, tickets: %d\n", st.pot, len(st.tickets))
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
			out += ufmt.Sprintf("You: %d points, streak %d, longest %d, tickets %d, staked %s\n",
				ps.points, ps.streak, ps.longest, ps.tickets, staked)
		}
	}
	return out
}

// calcPoints pays 100 per check-in, times 1 + 0.1 per streak day, capped at 2x.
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
		User:    ps.user,
		Staked:  ps.staked,
		Points:  ps.points,
		Streak:  ps.streak,
		Longest: ps.longest,
		Tickets: ps.tickets,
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
	ps = &playerState{user: user, lastDay: -1}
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
