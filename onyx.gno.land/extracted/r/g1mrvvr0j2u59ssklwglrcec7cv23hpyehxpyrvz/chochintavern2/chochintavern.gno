// Chochin Tavern — a Japanese izakaya on-chain.
//
// Under one red lantern (chochin) visitors hang their noren curtain,
// draw a daily omikuji fortune, buy a round (kanpai!), keep a bottle
// on the shelf, take a nomihodai all-you-can-drink pass for the
// evening, and close the night together with an ippon-jime — the
// single ceremonial clap a whole room performs in perfect sync.
// Regulars earn points and ranks the more they join in.
//
// Written against the Gno v1.8 API: crossing functions take
// `cur realm`, the caller is cur.Previous(), and coins attached to a
// call are read via chain/runtime/unsafe.OriginSend().
package chochintavern2

import (
	"sort"
	"strconv"
	"strings"

	"chain/runtime"
	"chain/runtime/unsafe"
)

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

const (
	// blocksPerDay buckets block heights into "days" for the omikuji
	// rule. The chain targets ~5s blocks (the test harness advances
	// time 5s per height), so 17,280 heights is approximately 24h.
	// It is a bucket size, not a clock: a "day" here means "this
	// height bucket", which is the deterministic notion of time a
	// realm can rely on.
	blocksPerDay int64 = 17280

	// minRoundPrice is the cheapest round: 0.1 GNOT (ugnot is the
	// native denom; 1 GNOT = 1,000,000 ugnot).
	minRoundPrice int64 = 100_000

	// Bottle Keep: one bottle costs 1 GNOT and holds 10 pours.
	bottlePrice int64 = 1_000_000
	bottlePours       = 10

	// Nomihodai (all-you-can-drink) pass: 0.5 GNOT, valid for 720
	// blocks (~1 hour at ~5s blocks) — one evening at the tavern.
	passPrice    int64 = 500_000
	passDuration int64 = 720

	// An ippon-jime session stays open for 100 blocks (~8 minutes):
	// long enough for the whole room to join the clap.
	ipponWindow int64 = 100

	maxNameLen    = 40  // runes
	maxMessageLen = 280 // runes

	recentNorens = 10 // noren shown in the home-page row
	recentToasts = 5
)

// Regular points: what each act of joining in is worth. Ranks are in
// rankThresholds below.
const (
	pointsNoren   = 2 // one-time, first hanging only
	pointsFortune = 1
	pointsRound   = 3
	pointsCheer   = 1
	pointsBottle  = 5
	pointsPour    = 1
	pointsClap    = 2 // opening or joining an ippon-jime
)

// rankThresholds maps a points total to a regular's rank, best last.
var rankThresholds = []struct {
	Min  int
	Name string
}{
	{0, "Newcomer"},
	{5, "Regular"},
	{15, "Tavern Friend"},
	{35, "Great Regular"},
	{75, "Legend"},
}

// norenPalette is the fixed set of noren curtain colours a guest may
// choose from. The emoji is the colour's mark on the rendered page.
var norenPalette = []struct {
	Name  string
	Emoji string
}{
	{"crimson", "🔴"},
	{"indigo", "🔵"},
	{"violet", "🟣"},
	{"forest", "🟢"},
	{"gold", "🟡"},
	{"white", "⚪"},
	{"charcoal", "⚫"},
}

// Fortune is one omikuji slip: a rank (Japanese first, as tradition
// dictates) and the master's words for the day.
type Fortune struct {
	Rank string
	Text string
}

// fortunes is the omikuji box. Indices are picked by fortuneIndex:
// index 0 is the rare special Daikichi (~3% of draws); the rest are
// the classic ranks in descending order of luck.
var fortunes = []Fortune{
	{"✦ 大吉 DAIKICHI — Great Blessing (special)", "The red lantern flares gold just for you. Tonight, even the master is jealous of your luck."},
	{"大吉 DAIKICHI — Great Blessing", "A great day. Order the good sake; fortune is buying the next round of chances."},
	{"中吉 CHUUKICHI — Middle Blessing", "Steady luck, warm seats. A conversation tonight plants something that grows."},
	{"吉 KICHI — Blessing", "A good day, plainly poured. Small kindnesses return with interest."},
	{"小吉 SHOUKICHI — Small Blessing", "A modest luck — one small good thing is already on its way to you."},
	{"末吉 SUEKICHI — Late Blessing", "Your luck arrives late, like a friend who missed the first train. It does arrive."},
	{"凶 KYOU — Bad Luck", "A thin day. Lay low, drink slowly, and let the storm order its own round."},
	{"大凶 DAIKYOU — Great Bad Luck", "The lantern flickers. Stay in, guard your coins — tomorrow the box is reshuffled for everyone."},
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

// Noren is one guest's curtain hanging at the entrance: their name
// and colour. One active noren per address; re-signing re-dyes it.
type Noren struct {
	Owner  address
	Name   string
	Color  string
	Height int64 // height of the latest hanging
}

// GuestEntry is one line in the message log, written on every sign
// (first hanging and re-hangings alike).
type GuestEntry struct {
	Guest   address
	Name    string
	Message string
	Height  int64
}

// Toast is one entry on the toast wall: either a bought round
// (Free=false, Amount>0) or a nomihodai cheer (Free=true).
type Toast struct {
	Buyer   address
	Name    string // display name when the toast was made
	Message string
	Amount  int64 // ugnot attached (0 for cheers)
	Free    bool  // true for nomihodai cheers
	Height  int64
}

// Bottle is one kept bottle on the shelf (bottle keep): the owner
// buys it once and pours from it until it runs dry.
type Bottle struct {
	Owner     address
	OwnerName string
	Name      string
	PoursLeft int
	Height    int64 // height of the latest purchase
}

// IpponSession is one ippon-jime: opened by a guest, joined by the
// room until CloseHeight, then recorded in the hall of fame.
type IpponSession struct {
	Occasion     string
	Opener       address
	OpenerName   string
	OpenHeight   int64
	CloseHeight  int64
	Participants []string // address strings, opener first
}

func (s *IpponSession) count() int { return len(s.Participants) }

func (s *IpponSession) has(addr string) bool {
	for _, p := range s.Participants {
		if p == addr {
			return true
		}
	}
	return false
}

var (
	// Noren by owner address string, plus first-hanging order so the
	// rendered row is deterministic.
	norens     = map[string]*Noren{}
	norenOrder []string

	guests []GuestEntry // message log
	toasts []Toast

	roundsBought   int
	cheersSent     int
	totalPoured    int64                 // ugnot collected from rounds only
	totalCollected int64                 // ugnot collected from everything (the till)
	supportTotal   = map[string]int64{}  // addr -> ugnot poured in rounds
	supportName    = map[string]string{} // addr -> latest display name

	totalFortunes int
	// fortuneDay is the day bucket fortuneToday refers to (-1 = none yet).
	fortuneDay   int64 = -1
	fortuneToday []int // per-fortune draw counts for fortuneDay
	// lastDrawDay maps a visitor (address string) to the day bucket of
	// their most recent fortune draw.
	lastDrawDay = map[string]int64{}

	// Bottles by owner address string, plus purchase order for a
	// deterministic shelf.
	bottles     = map[string]*Bottle{}
	bottleOrder []string
	bottlesSold int

	// passUntil maps an address string to the height at which its
	// nomihodai pass stops working (active while height < until).
	passUntil  = map[string]int64{}
	passesSold int

	// The one open ippon-jime session (nil when the room is quiet),
	// and every closed session, in closing order.
	ipponOpen    *IpponSession
	ipponHistory []IpponSession

	// Regular points by address string, plus first-earned order.
	points     = map[string]int{}
	pointsSeen []string
)

// ---------------------------------------------------------------------------
// Noren guestbook
// ---------------------------------------------------------------------------

// SignGuestbook hangs the caller's noren at the entrance: a display
// name, a curtain colour from the palette, and a message for the log.
// One active noren per address — signing again re-dyes the curtain
// and updates the name. The caller's identity always comes from the
// realm frame, never from a parameter.
func SignGuestbook(cur realm, name string, message string, color string) {
	caller := cur.Previous().Address()
	name = sanitize(name, maxNameLen)
	message = sanitize(message, maxMessageLen)
	color = strings.ToLower(strings.TrimSpace(color))
	if name == "" {
		panic("the master insists on a name for your noren")
	}
	if !validColor(color) {
		panic("pick a noren colour from the board: " + paletteNames())
	}
	key := caller.String()
	now := runtime.ChainHeight()
	if n, ok := norens[key]; ok {
		n.Name = name
		n.Color = color
		n.Height = now
	} else {
		norens[key] = &Noren{Owner: caller, Name: name, Color: color, Height: now}
		norenOrder = append(norenOrder, key)
		addPoints(key, pointsNoren) // one-time, first hanging only
	}
	guests = append(guests, GuestEntry{
		Guest:   caller,
		Name:    name,
		Message: message,
		Height:  now,
	})
}

// GuestCount returns how many messages the log holds.
func GuestCount() int { return len(guests) }

// NorenCount returns how many noren hang at the entrance.
func NorenCount() int { return len(norens) }

// ---------------------------------------------------------------------------
// Omikuji — the daily fortune
// ---------------------------------------------------------------------------

// DrawFortune draws the caller's omikuji for today. The fortune is a
// deterministic function of the caller's address and the current day
// bucket, so the same visitor on the same day always draws the same
// slip — which is exactly why the box allows only one draw per
// visitor per day. Returns the slip's full text.
func DrawFortune(cur realm) string {
	caller := cur.Previous().Address()
	day := currentDay()
	if last, ok := lastDrawDay[caller.String()]; ok && last == day {
		panic("you have already drawn today's omikuji — come back tomorrow")
	}
	rollFortuneDay(day)
	idx := fortuneIndex(caller.String(), day)
	lastDrawDay[caller.String()] = day
	fortuneToday[idx]++
	totalFortunes++
	addPoints(caller.String(), pointsFortune)
	return fortuneText(idx)
}

// FortuneCount returns the total number of fortunes ever drawn.
func FortuneCount() int { return totalFortunes }

// fortuneText renders one slip: "rank — text".
func fortuneText(idx int) string {
	return fortunes[idx].Rank + " — " + fortunes[idx].Text
}

// currentDay returns the current day bucket (see blocksPerDay).
func currentDay() int64 {
	return runtime.ChainHeight() / blocksPerDay
}

// rollFortuneDay resets the per-day tally when the day bucket changes.
// Mutating helper — never call it from Render.
func rollFortuneDay(day int64) {
	if fortuneDay != day {
		fortuneDay = day
		fortuneToday = make([]int, len(fortunes))
	}
}

// fortuneIndex picks a fortune deterministically from an address and a
// day bucket. The hash is FNV-1a (64-bit) over "address#day". Draws
// are weighted by thousandths: 30 special Daikichi, then Daikichi
// 150, Chuukichi 200, Kichi 200, Shoukichi 150, Suekichi 150,
// Kyou 80, Daikyou 40.
func fortuneIndex(addr string, day int64) int {
	h := hashSeed(addr + "#" + strconv.FormatInt(day, 10))
	switch r := h % 1000; {
	case r < 30:
		return 0 // special Daikichi, ~3%
	case r < 180:
		return 1 // Daikichi
	case r < 380:
		return 2 // Chuukichi
	case r < 580:
		return 3 // Kichi
	case r < 730:
		return 4 // Shoukichi
	case r < 880:
		return 5 // Suekichi
	case r < 960:
		return 6 // Kyou
	default:
		return 7 // Daikyou
	}
}

// hashSeed is a small deterministic FNV-1a 64-bit hash.
func hashSeed(s string) uint64 {
	var h uint64 = 14695981039346656037 // FNV offset basis
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211 // FNV prime
	}
	return h
}

// ---------------------------------------------------------------------------
// Kanpai — buying a round, and nomihodai cheers
// ---------------------------------------------------------------------------

// BuyARound buys a round for the house — kanpai! The caller must
// attach at least minRoundPrice ugnot; the coins stay in the realm
// (there is deliberately no withdrawal — the till only fills). The
// buyer's toast is pinned to the toast wall and counts toward the
// top-supporters board.
//
// The payment is only trusted on a direct user call: the send
// envelope (unsafe.OriginSend) is shared across the whole call chain,
// so without the IsUserCall guard another realm could spend a user's
// envelope here first. This mirrors the guard chain/banker itself
// applies for BankerTypeOriginSend.
func BuyARound(cur realm, message string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("rounds must be bought in person, by direct user call")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent < minRoundPrice {
		panic("a round costs at least " + strconv.FormatInt(minRoundPrice, 10) + " ugnot (0.1 GNOT)")
	}
	caller := prev.Address()
	key := caller.String()
	name := displayName(key)
	roundsBought++
	totalPoured += sent
	totalCollected += sent
	supportTotal[key] += sent
	supportName[key] = name
	toasts = append(toasts, Toast{
		Buyer:   caller,
		Name:    name,
		Message: sanitize(message, maxMessageLen),
		Amount:  sent,
		Height:  runtime.ChainHeight(),
	})
	addPoints(key, pointsRound)
}

// SendCheer raises a free toast — allowed only while the caller's
// nomihodai pass is active. The cheer lands on the same toast wall
// as bought rounds, marked as a pass cheer.
func SendCheer(cur realm, message string) {
	caller := cur.Previous().Address()
	key := caller.String()
	if !passActive(key) {
		panic("cheers are for nomihodai pass holders — buy a pass, or buy a round instead")
	}
	cheersSent++
	toasts = append(toasts, Toast{
		Buyer:   caller,
		Name:    displayName(key),
		Message: sanitize(message, maxMessageLen),
		Free:    true,
		Height:  runtime.ChainHeight(),
	})
	addPoints(key, pointsCheer)
}

// RoundsBought returns how many rounds have been bought, ever.
func RoundsBought() int { return roundsBought }

// CheersSent returns how many free cheers pass holders have raised.
func CheersSent() int { return cheersSent }

// TotalPoured returns the total ugnot collected from rounds.
func TotalPoured() int64 { return totalPoured }

// TotalCollected returns the total ugnot in the till (rounds,
// bottles and passes).
func TotalCollected() int64 { return totalCollected }

// ---------------------------------------------------------------------------
// Bottle Keep
// ---------------------------------------------------------------------------

// BuyBottle buys a bottle to keep on the tavern's shelf: 1 GNOT for
// a bottle with 10 pours, labelled with the given name. One bottle
// per guest — while yours still has pours, the master will not sell
// you another; once it runs dry you may buy a fresh one.
func BuyBottle(cur realm, bottleName string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("bottles must be bought in person, by direct user call")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent < bottlePrice {
		panic("a kept bottle costs " + strconv.FormatInt(bottlePrice, 10) + " ugnot (1 GNOT)")
	}
	caller := prev.Address()
	key := caller.String()
	if b, ok := bottles[key]; ok && b.PoursLeft > 0 {
		panic("your bottle «" + b.Name + "» is still on the shelf with " +
			strconv.Itoa(b.PoursLeft) + " pours left — finish it first")
	}
	bottleName = sanitize(bottleName, maxNameLen)
	if bottleName == "" {
		panic("a kept bottle needs its name written on the label")
	}
	if _, ok := bottles[key]; !ok {
		bottleOrder = append(bottleOrder, key)
	}
	bottles[key] = &Bottle{
		Owner:     caller,
		OwnerName: displayName(key),
		Name:      bottleName,
		PoursLeft: bottlePours,
		Height:    runtime.ChainHeight(),
	}
	bottlesSold++
	totalCollected += sent
	addPoints(key, pointsBottle)
}

// DrinkFromBottle pours one glass from the caller's kept bottle and
// returns how many pours remain.
func DrinkFromBottle(cur realm) int {
	caller := cur.Previous().Address()
	key := caller.String()
	b, ok := bottles[key]
	if !ok {
		panic("you have no bottle on the shelf — buy one first")
	}
	if b.PoursLeft <= 0 {
		panic("your bottle «" + b.Name + "» is empty — time for a fresh one")
	}
	b.PoursLeft--
	addPoints(key, pointsPour)
	return b.PoursLeft
}

// BottlePoursLeft returns the pours left in the given address's
// bottle, and whether a bottle exists at all.
func BottlePoursLeft(addr address) (int, bool) {
	b, ok := bottles[addr.String()]
	if !ok {
		return 0, false
	}
	return b.PoursLeft, true
}

// BottlesOnShelf returns how many bottles the shelf holds (dry ones
// included — an empty bottle still carries its owner's name).
func BottlesOnShelf() int { return len(bottles) }

// BottlesSold returns how many bottles have ever been bought.
func BottlesSold() int { return bottlesSold }

// ---------------------------------------------------------------------------
// Nomihodai pass
// ---------------------------------------------------------------------------

// BuyNomihodaiPass buys the evening's nomihodai (all-you-can-drink)
// pass: 0.5 GNOT, valid for 720 blocks from now. While the pass is
// active, SendCheer is free and unlimited. Buying again while a pass
// is still active extends it by another 720 blocks.
func BuyNomihodaiPass(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("passes must be bought in person, by direct user call")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent < passPrice {
		panic("a nomihodai pass costs " + strconv.FormatInt(passPrice, 10) + " ugnot (0.5 GNOT)")
	}
	key := prev.Address().String()
	now := runtime.ChainHeight()
	until := now + passDuration
	if existing, ok := passUntil[key]; ok && existing > now {
		until = existing + passDuration // still drinking: extend
	}
	passUntil[key] = until
	passesSold++
	totalCollected += sent
}

// PassActive reports whether the address holds a live nomihodai pass.
func PassActive(addr address) bool { return passActive(addr.String()) }

// PassUntilHeight returns the height at which the address's pass
// stops working (0 if they never bought one).
func PassUntilHeight(addr address) int64 { return passUntil[addr.String()] }

// PassesSold returns how many passes have ever been bought.
func PassesSold() int { return passesSold }

func passActive(key string) bool {
	until, ok := passUntil[key]
	return ok && runtime.ChainHeight() < until
}

// ---------------------------------------------------------------------------
// Ippon-jime — the closing clap
// ---------------------------------------------------------------------------

// OpenIpponJime starts an ippon-jime for the given occasion: the
// ceremonial single clap that closes a celebration, performed by the
// whole room in sync. Only one session can be open at a time; it
// stays open for 100 blocks. The opener is the first pair of hands.
func OpenIpponJime(cur realm, occasion string) {
	closeIpponIfExpired()
	if ipponOpen != nil {
		panic("an ippon-jime is already open («" + ipponOpen.Occasion +
			"») — join it, or wait for it to close")
	}
	occasion = sanitize(occasion, maxMessageLen)
	if occasion == "" {
		panic("an ippon-jime needs an occasion — what are we celebrating?")
	}
	caller := cur.Previous().Address()
	now := runtime.ChainHeight()
	ipponOpen = &IpponSession{
		Occasion:     occasion,
		Opener:       caller,
		OpenerName:   displayName(caller.String()),
		OpenHeight:   now,
		CloseHeight:  now + ipponWindow,
		Participants: []string{caller.String()},
	}
	addPoints(caller.String(), pointsClap)
}

// JoinIpponJime adds the caller's hands to the open ippon-jime —
// once per guest per session. Returns the number of hands in the
// room so far.
func JoinIpponJime(cur realm) int {
	closeIpponIfExpired()
	if ipponOpen == nil {
		panic("no ippon-jime is open right now — open one and give the room a reason to clap")
	}
	caller := cur.Previous().Address()
	key := caller.String()
	if ipponOpen.has(key) {
		panic("your hands are already in this ippon-jime — one clap per guest")
	}
	ipponOpen.Participants = append(ipponOpen.Participants, key)
	addPoints(key, pointsClap)
	return ipponOpen.count()
}

// IpponSessionsHeld returns how many ippon-jime sessions have closed
// (been recorded), not counting one still open.
func IpponSessionsHeld() int { return len(ipponHistory) }

// closeIpponIfExpired moves an expired open session into the
// history. Mutating helper — never call it from Render; Render uses
// allSessions() to see the same picture read-only.
func closeIpponIfExpired() {
	if ipponOpen != nil && runtime.ChainHeight() >= ipponOpen.CloseHeight {
		ipponHistory = append(ipponHistory, *ipponOpen)
		ipponOpen = nil
	}
}

// allSessions returns every closed session, plus the open one if it
// has already expired (it is as good as closed; it will be recorded
// on the next write). Read-only.
func allSessions() []IpponSession {
	out := make([]IpponSession, len(ipponHistory), len(ipponHistory)+1)
	copy(out, ipponHistory)
	if ipponOpen != nil && runtime.ChainHeight() >= ipponOpen.CloseHeight {
		out = append(out, *ipponOpen)
	}
	return out
}

// ipponIsOpen reports whether a session is open right now (an
// expired-but-unrecorded session does not count). Read-only.
func ipponIsOpen() bool {
	return ipponOpen != nil && runtime.ChainHeight() < ipponOpen.CloseHeight
}

// ---------------------------------------------------------------------------
// Regulars — points and ranks
// ---------------------------------------------------------------------------

// addPoints credits a guest's regular points, remembering first-seen
// order for deterministic boards.
func addPoints(key string, n int) {
	if _, ok := points[key]; !ok {
		pointsSeen = append(pointsSeen, key)
	}
	points[key] += n
}

// PointsOf returns the address's regular points.
func PointsOf(addr address) int { return points[addr.String()] }

// RankOf returns the address's regular rank name.
func RankOf(addr address) string { return rankFor(points[addr.String()]) }

// rankFor maps a points total to its rank.
func rankFor(p int) string {
	name := rankThresholds[0].Name
	for _, rt := range rankThresholds {
		if p >= rt.Min {
			name = rt.Name
		}
	}
	return name
}

// regularRow is one line of the top-regulars board.
type regularRow struct {
	Key    string
	Points int
}

// regularRows sorts by points, highest first, ties by address.
type regularRows []regularRow

func (r regularRows) Len() int { return len(r) }
func (r regularRows) Less(i, j int) bool {
	if r[i].Points != r[j].Points {
		return r[i].Points > r[j].Points
	}
	return r[i].Key < r[j].Key
}
func (r regularRows) Swap(i, j int) { r[i], r[j] = r[j], r[i] }

// topRegulars returns the n highest-point guests, ties broken by
// address so the board is deterministic.
func topRegulars(n int) []regularRow {
	rows := make(regularRows, 0, len(pointsSeen))
	for _, key := range pointsSeen {
		rows = append(rows, regularRow{Key: key, Points: points[key]})
	}
	sort.Sort(rows)
	if len(rows) > n {
		rows = rows[:n]
	}
	return rows
}

// supporterRow is one line of the top-supporters board.
type supporterRow struct {
	Key   string
	Name  string
	Total int64
}

// supporterRows sorts by ugnot poured, most first, ties by address.
type supporterRows []supporterRow

func (r supporterRows) Len() int { return len(r) }
func (r supporterRows) Less(i, j int) bool {
	if r[i].Total != r[j].Total {
		return r[i].Total > r[j].Total
	}
	return r[i].Key < r[j].Key
}
func (r supporterRows) Swap(i, j int) { r[i], r[j] = r[j], r[i] }

// topSupporters returns the n guests who have poured the most ugnot
// in rounds, ties broken by address.
func topSupporters(n int) []supporterRow {
	rows := make(supporterRows, 0, len(supportTotal))
	for key, total := range supportTotal {
		rows = append(rows, supporterRow{Key: key, Name: supportName[key], Total: total})
	}
	sort.Sort(rows)
	if len(rows) > n {
		rows = rows[:n]
	}
	return rows
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// displayName is how the tavern calls this guest: their noren name
// if they have hung one, else a shortened address.
func displayName(key string) string {
	if n, ok := norens[key]; ok {
		return n.Name
	}
	return shortAddr(key)
}

// shortAddr shortens an address string for display: g1abc…wxyz.
func shortAddr(s string) string {
	r := []rune(s)
	if len(r) <= 12 {
		return s
	}
	return string(r[:6]) + "…" + string(r[len(r)-4:])
}

func validColor(color string) bool {
	for _, c := range norenPalette {
		if c.Name == color {
			return true
		}
	}
	return false
}

func colorEmoji(color string) string {
	for _, c := range norenPalette {
		if c.Name == color {
			return c.Emoji
		}
	}
	return "🏳️"
}

func paletteNames() string {
	names := make([]string, len(norenPalette))
	for i, c := range norenPalette {
		names[i] = c.Name
	}
	return strings.Join(names, ", ")
}

// sanitize flattens user text for safe display in the rendered
// markdown: newlines become spaces (a noren line is one line),
// surrounding whitespace is trimmed, and the text is cut to max runes.
func sanitize(s string, max int) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.TrimSpace(s)
	r := []rune(s)
	if len(r) > max {
		r = r[:max]
	}
	return string(r)
}

// formatGNOT renders a ugnot amount as a GNOT decimal string.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:] // zero-padded 6 digits
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}
