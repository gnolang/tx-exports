// Package kudosleague implements KudosLeague: a seasonal on-chain
// tipping league for Gno.land.
//
// Anyone can tip anyone else in ugnot with a short message. The realm
// forwards every tip to its recipient in the same transaction, keeps
// public stats and streaks, runs 7-day seasons with leaderboards, and
// awards soulbound achievement badges (first tip, whale, 7-day streak,
// season champion, ...). Finished seasons can be closed by anyone:
// the season's top tipper is crowned champion on-chain.
//
// The game rules (badge catalogue, season calendar, text validation)
// live in the pure package gno.land/p/.../kudos/v0 so other realms and
// frontends can read exactly the rules this realm enforces.
//
// Lifecycle: SetName (optional) -> Tip -> climb the season leaderboard
// -> CloseSeason crowns the champion -> next season starts clean,
// badges and all-time stats carry over forever.
package kudosleague

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1pqxpfr646fqh7ewsfqkp0c2rv7cph4d97j9sre/kudos/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// PkgPath is this realm's on-chain package path.
const PkgPath = "gno.land/r/g1pqxpfr646fqh7ewsfqkp0c2rv7cph4d97j9sre/kudosleague/v1"

const (
	// MinTipUgnot is the smallest tip (0.01 GNOT): keeps the feed and
	// the leaderboards meaningful and stops dust spam.
	MinTipUgnot int64 = 10_000
	// MaxTipUgnot caps a single tip (1,000,000 GNOT) as a sanity bound.
	MaxTipUgnot int64 = 1_000_000_000_000

	maxNameLen    = 24
	maxMessageLen = 140
)

// User is one player's all-time record.
type User struct {
	Addr               address
	Name               string
	SentTotal          int64 // ugnot tipped, all time
	SentCount          int
	ReceivedTotal      int64 // ugnot received, all time
	ReceivedCount      int
	DistinctRecipients int
	LastTipDay         int64 // streak-day index of the last tip sent, -1 = never
	CurStreak          int
	BestStreak         int
	Championships      int
	FirstSeenAt        int64 // unix seconds
}

// TipRecord is one recorded tip.
type TipRecord struct {
	ID      int
	From    address
	To      address
	Amount  int64 // ugnot
	Message string
	At      int64 // unix seconds
	Height  int64
	Season  int64
}

// SeasonStat is one player's record inside one season.
type SeasonStat struct {
	Sent           int64
	SentCount      int
	Received       int64
	ReceivedCount  int
	FirstTipHeight int64 // height of the player's first tip this season, 0 = none
}

// SeasonAgg aggregates one season's activity.
type SeasonAgg struct {
	Tips   int
	Volume int64 // ugnot
}

// SeasonResult is the archived outcome of a closed season.
type SeasonResult struct {
	Season            int64
	Champion          address // top tipper; empty if nobody tipped
	ChampionSent      int64
	MostLoved         address // most-tipped player; empty if nobody tipped
	MostLovedReceived int64
	Tips              int
	Volume            int64
	ClosedAt          int64 // unix seconds
	ClosedBy          address
}

// BadgeAward records when a badge was earned.
type BadgeAward struct {
	At     int64 // unix seconds
	Height int64
	Season int64
}

var (
	users        avl.Tree // address string -> *User
	userAddrs    []address
	tips         avl.Tree // padID -> *TipRecord
	recipients   avl.Tree // sender + "/" + recipient -> bool
	seasonStats  avl.Tree // padSeason + "/" + address -> *SeasonStat
	seasonAggs   avl.Tree // padSeason -> *SeasonAgg
	seasons      avl.Tree // padSeason -> *SeasonResult (closed seasons only)
	badges       avl.Tree // address + "/" + badgeID -> *BadgeAward
	badgeHolders avl.Tree // badgeID -> int (holder count)

	nextTipID   int
	totalTips   int
	totalVolume int64 // ugnot tipped, all time
)

// ---------------------------------------------------------------------------
// Crossing (transaction) functions

// SetName sets your display name (1-24 characters: letters, digits,
// spaces and . , ! ? ' - & : ; ( )). Names are labels, not identities:
// your address stays your identity, and names need not be unique.
func SetName(cur realm, name string) {
	caller := callerOf(cur)
	name = strings.TrimSpace(name)
	if msg := kudos.TextError("name", name, 1, maxNameLen); msg != "" {
		panic(msg)
	}
	u := userOf(caller)
	u.Name = name
	chain.Emit("NameSet", "user", caller.String(), "name", name)
}

// Tip sends a tip to another player. Attach the tip in ugnot, e.g.
// `-send 500000ugnot` for 0.5 GNOT. The realm forwards the coins to
// the recipient in the same transaction, records the tip publicly,
// updates streaks and season standings, and awards any badges earned.
//
// It must be called directly by a user (gnokey maketx call / a wallet):
// coins sent through an intermediate realm or a `maketx run` script are
// rejected, because only then is OriginSend guaranteed to have reached
// this realm. It returns the new tip id.
func Tip(cur realm, to address, message string) int {
	if !cur.Previous().IsUserCall() {
		panic("Tip must be called directly by a user (maketx call)")
	}
	caller := callerOf(cur)
	if to == "" {
		panic("recipient address is empty")
	}
	if to == caller {
		panic("you cannot tip yourself")
	}
	if to == cur.Address() {
		panic("you cannot tip the league realm itself")
	}
	message = strings.TrimSpace(message)
	if msg := kudos.TextError("message", message, 0, maxMessageLen); msg != "" {
		panic(msg)
	}
	amount := mustReceiveTip()

	now := time.Now()
	unix := now.Unix()
	height := runtime.ChainHeight()
	season := kudos.SeasonOf(unix)

	sender := userOf(caller)
	receiver := userOf(to)

	// Sender all-time stats + streak.
	sender.SentTotal += amount
	sender.SentCount++
	day := kudos.DayOf(unix)
	switch {
	case sender.LastTipDay == day:
		// already tipped today: streak unchanged
	case sender.LastTipDay == day-1:
		sender.CurStreak++
	default:
		sender.CurStreak = 1
	}
	sender.LastTipDay = day
	if sender.CurStreak > sender.BestStreak {
		sender.BestStreak = sender.CurStreak
	}
	rkey := caller.String() + "/" + to.String()
	if recipients.Get(rkey) == nil {
		recipients.Set(rkey, true)
		sender.DistinctRecipients++
	}

	// Receiver all-time stats.
	receiver.ReceivedTotal += amount
	receiver.ReceivedCount++

	// Season standings.
	ss := seasonStatOf(season, caller)
	ss.Sent += amount
	ss.SentCount++
	if ss.FirstTipHeight == 0 {
		ss.FirstTipHeight = height
	}
	rs := seasonStatOf(season, to)
	rs.Received += amount
	rs.ReceivedCount++
	agg := seasonAggOf(season)
	agg.Tips++
	agg.Volume += amount

	// Record the tip.
	nextTipID++
	tip := &TipRecord{
		ID:      nextTipID,
		From:    caller,
		To:      to,
		Amount:  amount,
		Message: message,
		At:      unix,
		Height:  height,
		Season:  season,
	}
	tips.Set(padID(tip.ID), tip)
	totalTips++
	totalVolume += amount

	// Forward the coins to the recipient.
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, coins(amount))

	chain.Emit("Tipped",
		"id", strconv.Itoa(tip.ID),
		"from", caller.String(),
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
		"season", strconv.FormatInt(season, 10))

	checkSenderBadges(sender, season, unix, height)
	checkReceiverBadges(receiver, season, unix, height)
	return tip.ID
}

// CloseSeason archives a finished season and crowns its champion: the
// player who tipped the most ugnot that season (ties break by most
// received, then by address, so the result is deterministic). The
// champion earns the Season Champion badge and a championship count.
// Anyone may call this once the season has ended; each season closes
// exactly once.
func CloseSeason(cur realm, season int64) {
	caller := callerOf(cur)
	now := time.Now().Unix()
	if season < 0 || kudos.SeasonEnd(season) > now {
		panic("season " + strconv.FormatInt(season, 10) + " has not ended yet")
	}
	if seasons.Get(padSeason(season)) != nil {
		panic("season " + strconv.FormatInt(season, 10) + " is already closed")
	}

	champion, championSent := topOf(season, true)
	mostLoved, mostLovedReceived := topOf(season, false)
	agg := seasonAggOf(season)

	res := &SeasonResult{
		Season:            season,
		Champion:          champion,
		ChampionSent:      championSent,
		MostLoved:         mostLoved,
		MostLovedReceived: mostLovedReceived,
		Tips:              agg.Tips,
		Volume:            agg.Volume,
		ClosedAt:          now,
		ClosedBy:          caller,
	}
	seasons.Set(padSeason(season), res)

	if champion != "" {
		cu := userOf(champion)
		cu.Championships++
		award(champion, kudos.BadgeChampion, season, now, runtime.ChainHeight())
	}
	chain.Emit("SeasonClosed",
		"season", strconv.FormatInt(season, 10),
		"champion", champion.String(),
		"champion_sent", strconv.FormatInt(championSent, 10),
		"most_loved", mostLoved.String(),
		"tips", strconv.Itoa(agg.Tips),
		"volume", strconv.FormatInt(agg.Volume, 10))
}

// ---------------------------------------------------------------------------
// Read-only helpers (safe to call with vm/qeval; return values only)

// CurrentSeason returns the season index in progress.
func CurrentSeason() int64 {
	return kudos.SeasonOf(time.Now().Unix())
}

// TipCount returns how many tips were ever sent.
func TipCount() int { return totalTips }

// TotalVolume returns the ugnot tipped across all seasons.
func TotalVolume() int64 { return totalVolume }

// PlayerCount returns how many addresses have played (tipped, received
// a tip, or set a name).
func PlayerCount() int { return len(userAddrs) }

// NameOf returns a player's display name, or "" if unset.
func NameOf(addr address) string {
	if v := users.Get(addr.String()); v != nil {
		return v.(*User).Name
	}
	return ""
}

// HasBadge reports whether a player holds a badge.
func HasBadge(addr address, badgeID string) bool {
	return badges.Get(addr.String()+"/"+badgeID) != nil
}

// BadgeHolders returns how many players hold a badge.
func BadgeHolders(badgeID string) int {
	if v := badgeHolders.Get(badgeID); v != nil {
		return v.(int)
	}
	return 0
}

// StatsJSON returns a player's full record as JSON ("null" if the
// address has never played).
func StatsJSON(addr address) string {
	v := users.Get(addr.String())
	if v == nil {
		return "null"
	}
	u := v.(*User)
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"address":` + strconv.Quote(u.Addr.String()))
	b.WriteString(`,"name":` + strconv.Quote(u.Name))
	b.WriteString(`,"sent_ugnot":` + strconv.FormatInt(u.SentTotal, 10))
	b.WriteString(`,"sent_count":` + strconv.Itoa(u.SentCount))
	b.WriteString(`,"received_ugnot":` + strconv.FormatInt(u.ReceivedTotal, 10))
	b.WriteString(`,"received_count":` + strconv.Itoa(u.ReceivedCount))
	b.WriteString(`,"distinct_recipients":` + strconv.Itoa(u.DistinctRecipients))
	b.WriteString(`,"current_streak":` + strconv.Itoa(u.CurStreak))
	b.WriteString(`,"best_streak":` + strconv.Itoa(u.BestStreak))
	b.WriteString(`,"championships":` + strconv.Itoa(u.Championships))
	b.WriteString(`,"badges":` + badgesJSON(addr))
	b.WriteString("}")
	return b.String()
}

// BadgesJSON returns the badge IDs a player holds, as a JSON array.
func BadgesJSON(addr address) string { return badgesJSON(addr) }

func badgesJSON(addr address) string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	for _, bd := range kudos.Badges {
		if HasBadge(addr, bd.ID) {
			if !first {
				b.WriteString(",")
			}
			first = false
			b.WriteString(strconv.Quote(bd.ID))
		}
	}
	b.WriteString("]")
	return b.String()
}

// TipJSON returns one tip as JSON ("null" if it does not exist).
func TipJSON(id int) string {
	v := tips.Get(padID(id))
	if v == nil {
		return "null"
	}
	return tipJSON(v.(*TipRecord))
}

func tipJSON(t *TipRecord) string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"id":` + strconv.Itoa(t.ID))
	b.WriteString(`,"from":` + strconv.Quote(t.From.String()))
	b.WriteString(`,"to":` + strconv.Quote(t.To.String()))
	b.WriteString(`,"amount_ugnot":` + strconv.FormatInt(t.Amount, 10))
	b.WriteString(`,"message":` + strconv.Quote(t.Message))
	b.WriteString(`,"at_unix":` + strconv.FormatInt(t.At, 10))
	b.WriteString(`,"height":` + strconv.FormatInt(t.Height, 10))
	b.WriteString(`,"season":` + strconv.FormatInt(t.Season, 10))
	b.WriteString("}")
	return b.String()
}

// LeaderboardJSON returns the top 10 of a season as a JSON array.
// kind is "sent" (top tippers) or "received" (most tipped). Ordering:
// amount desc, then the other amount desc, then address asc.
func LeaderboardJSON(season int64, kind string) string {
	entries := leaderboard(season, kind == "received")
	var b strings.Builder
	b.WriteString("[")
	for i, e := range entries {
		if i >= 10 {
			break
		}
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"rank":` + strconv.Itoa(i+1))
		b.WriteString(`,"address":` + strconv.Quote(e.addr.String()))
		b.WriteString(`,"name":` + strconv.Quote(NameOf(e.addr)))
		b.WriteString(`,"sent_ugnot":` + strconv.FormatInt(e.stat.Sent, 10))
		b.WriteString(`,"sent_count":` + strconv.Itoa(e.stat.SentCount))
		b.WriteString(`,"received_ugnot":` + strconv.FormatInt(e.stat.Received, 10))
		b.WriteString(`,"received_count":` + strconv.Itoa(e.stat.ReceivedCount))
		b.WriteString("}")
	}
	b.WriteString("]")
	return b.String()
}

// SeasonJSON returns a season's summary as JSON: live standings while
// it runs, the archived result once closed.
func SeasonJSON(season int64) string {
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"season":` + strconv.FormatInt(season, 10))
	b.WriteString(`,"starts_unix":` + strconv.FormatInt(kudos.SeasonStart(season), 10))
	b.WriteString(`,"ends_unix":` + strconv.FormatInt(kudos.SeasonEnd(season), 10))
	agg := seasonAggGet(season)
	b.WriteString(`,"tips":` + strconv.Itoa(agg.Tips))
	b.WriteString(`,"volume_ugnot":` + strconv.FormatInt(agg.Volume, 10))
	if v := seasons.Get(padSeason(season)); v != nil {
		r := v.(*SeasonResult)
		b.WriteString(`,"closed":true`)
		b.WriteString(`,"champion":` + strconv.Quote(r.Champion.String()))
		b.WriteString(`,"champion_sent_ugnot":` + strconv.FormatInt(r.ChampionSent, 10))
		b.WriteString(`,"most_loved":` + strconv.Quote(r.MostLoved.String()))
		b.WriteString(`,"most_loved_received_ugnot":` + strconv.FormatInt(r.MostLovedReceived, 10))
		b.WriteString(`,"closed_at_unix":` + strconv.FormatInt(r.ClosedAt, 10))
	} else {
		b.WriteString(`,"closed":false`)
	}
	b.WriteString("}")
	return b.String()
}

// ---------------------------------------------------------------------------
// internals

type boardEntry struct {
	addr address
	stat *SeasonStat
}

// leaderboard returns season entries sorted for display. byReceived
// sorts by received amount (most loved), else by sent (top tippers).
func leaderboard(season int64, byReceived bool) []boardEntry {
	var out []boardEntry
	for _, a := range userAddrs {
		v := seasonStats.Get(seasonKey(season, a))
		if v == nil {
			continue
		}
		st := v.(*SeasonStat)
		if st.SentCount == 0 && st.ReceivedCount == 0 {
			continue
		}
		out = append(out, boardEntry{a, st})
	}
	// Insertion sort: player counts are modest and this keeps the
	// ordering rule in one obvious place.
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && lessEntry(out[j], out[j-1], byReceived); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// lessEntry reports whether a ranks above b.
func lessEntry(a, b boardEntry, byReceived bool) bool {
	pa, pb := a.stat.Sent, b.stat.Sent
	sa, sb := a.stat.Received, b.stat.Received
	if byReceived {
		pa, pb = a.stat.Received, b.stat.Received
		sa, sb = a.stat.Sent, b.stat.Sent
	}
	if pa != pb {
		return pa > pb
	}
	if sa != sb {
		return sa > sb
	}
	return a.addr.String() < b.addr.String()
}

// topOf returns the season's top tipper (bySent) or most-tipped
// player and their amount; "" and 0 when nobody played that side.
func topOf(season int64, bySent bool) (address, int64) {
	entries := leaderboard(season, !bySent)
	if len(entries) == 0 {
		return "", 0
	}
	top := entries[0]
	if bySent {
		if top.stat.SentCount == 0 {
			return "", 0
		}
		return top.addr, top.stat.Sent
	}
	if top.stat.ReceivedCount == 0 {
		return "", 0
	}
	return top.addr, top.stat.Received
}

func checkSenderBadges(u *User, season, unix, height int64) {
	if u.SentCount >= 1 {
		award(u.Addr, kudos.BadgeFirstTip, season, unix, height)
	}
	if u.SentCount >= kudos.Tipper10Count {
		award(u.Addr, kudos.BadgeTipper10, season, unix, height)
	}
	if u.SentCount >= kudos.Tipper100Count {
		award(u.Addr, kudos.BadgeTipper100, season, unix, height)
	}
	if u.SentTotal >= kudos.WhaleUgnot {
		award(u.Addr, kudos.BadgeWhale, season, unix, height)
	}
	if u.CurStreak >= kudos.Streak3Days {
		award(u.Addr, kudos.BadgeStreak3, season, unix, height)
	}
	if u.CurStreak >= kudos.Streak7Days {
		award(u.Addr, kudos.BadgeStreak7, season, unix, height)
	}
	if u.DistinctRecipients >= kudos.SocialCount {
		award(u.Addr, kudos.BadgeSocial, season, unix, height)
	}
}

func checkReceiverBadges(u *User, season, unix, height int64) {
	if u.ReceivedTotal >= kudos.BelovedUgnot {
		award(u.Addr, kudos.BadgeBeloved, season, unix, height)
	}
}

// award grants a badge once; repeat wins of the champion badge are
// counted in User.Championships instead.
func award(addr address, badgeID string, season, unix, height int64) {
	key := addr.String() + "/" + badgeID
	if badges.Get(key) != nil {
		return
	}
	badges.Set(key, &BadgeAward{At: unix, Height: height, Season: season})
	badgeHolders.Set(badgeID, BadgeHolders(badgeID)+1)
	chain.Emit("BadgeEarned", "user", addr.String(), "badge", badgeID, "season", strconv.FormatInt(season, 10))
}

func callerOf(cur realm) address {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	return cur.Previous().Address()
}

// mustReceiveTip validates the coins attached to the transaction and
// returns the tip amount. Callers MUST have asserted
// cur.Previous().IsUserCall() first.
func mustReceiveTip() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != kudos.Denom {
		panic("attach your tip in ugnot only, e.g. -send 500000ugnot, got " + describeCoins(sent))
	}
	amount := sent[0].Amount
	if amount < MinTipUgnot || amount > MaxTipUgnot {
		panic(ufmt.Sprintf("tip must be between %s and %s, got %s",
			kudos.FormatGNOT(MinTipUgnot), kudos.FormatGNOT(MaxTipUgnot), kudos.FormatGNOT(amount)))
	}
	return amount
}

func coins(amount int64) chain.Coins {
	return chain.Coins{chain.NewCoin(kudos.Denom, amount)}
}

// describeCoins renders attached coins for error messages
// (chain.Coins has no String method).
func describeCoins(cs chain.Coins) string {
	if len(cs) == 0 {
		return "no coins"
	}
	s := cs[0].String()
	for _, c := range cs[1:] {
		s += "," + c.String()
	}
	return s
}

func userOf(a address) *User {
	if v := users.Get(a.String()); v != nil {
		return v.(*User)
	}
	u := &User{Addr: a, LastTipDay: -1, FirstSeenAt: time.Now().Unix()}
	users.Set(a.String(), u)
	userAddrs = append(userAddrs, a)
	return u
}

func seasonStatOf(season int64, a address) *SeasonStat {
	key := seasonKey(season, a)
	if v := seasonStats.Get(key); v != nil {
		return v.(*SeasonStat)
	}
	st := &SeasonStat{}
	seasonStats.Set(key, st)
	return st
}

func seasonAggOf(season int64) *SeasonAgg {
	key := padSeason(season)
	if v := seasonAggs.Get(key); v != nil {
		return v.(*SeasonAgg)
	}
	agg := &SeasonAgg{}
	seasonAggs.Set(key, agg)
	return agg
}

// seasonAggGet is the read-only variant for queries and rendering: it
// never writes state, returning a zero aggregate for quiet seasons.
func seasonAggGet(season int64) SeasonAgg {
	if v := seasonAggs.Get(padSeason(season)); v != nil {
		return *v.(*SeasonAgg)
	}
	return SeasonAgg{}
}

func seasonKey(season int64, a address) string {
	return padSeason(season) + "/" + a.String()
}

func padSeason(season int64) string {
	s := strconv.FormatInt(season, 10)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
