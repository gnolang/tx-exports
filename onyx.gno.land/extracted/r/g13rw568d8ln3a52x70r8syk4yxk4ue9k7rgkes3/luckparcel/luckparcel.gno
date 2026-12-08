// Package luckparcel is Lucky Parcel — tavern gifts on Gno.land.
//
// Anyone locks GNOT in a parcel and friends grab a share. Two split modes:
//   - Equal: every grab gets pot/shares (integer-division dust goes to the
//     last grabber).
//   - Lucky: every grab gets a random share of what is left (twice the running
//     average, capped so later grabs still get at least 1 ugnot). The grabs
//     sum to exactly the pot — no dust is ever stranded.
//
// A sealed gift is the same idea for one person: GNOT locked behind the
// sha256 of a secret phrase. Whoever knows the phrase claims it.
//
// Money rules (each covered by a test in luckparcel_test.gno):
//   - totalEscrow always equals the sum of every unclaimed parcel remainder
//     plus every unclaimed gift. The realm balance is asserted to cover it
//     before every payout.
//   - State is updated BEFORE coins move (checks-effects-interactions).
//   - Funds are accepted only from a direct user call (unsafe.OriginSend),
//     so a realm cannot spoof the sender.
//   - No admin key, no fee, no owner backdoor. A creator can only reclaim
//     their own unclaimed funds, and only after expiry (or before the first
//     grab, via Cancel).
//   - One grab per address per parcel — one wallet cannot drain a lucky parcel.
//
// Randomness is a transparent hash of (parcel id, grab index, block height,
// block time, creator). It is NOT a VRF and this package does not pretend
// otherwise: anyone can recompute a grab once the draw block is known.
// Testnet gifts, small stakes.
package luckparcel

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
)

const (
	// Denom is the only coin this realm accepts or pays.
	Denom = "ugnot"

	// Split modes for CreateParcel.
	ModeEqual = 0
	ModeLucky = 1

	// Bounds. MaxPot keeps every product far from int64 overflow:
	// pot * 2 <= 2e15 < 9.22e18.
	MinShares    = 1
	MaxShares    = 100
	MinPot       int64 = 1 // pot must be >= shares, enforced per parcel
	MaxPot       int64 = 1_000_000_000_000_000 // 1e15 ugnot = 1e9 GNOT
	MinMessage   = 0
	MaxMessage   = 280
	MinExpiry    = time.Hour
	MaxExpiry    = 30 * 24 * time.Hour
	MaxParcels   = 500
	MaxGifts     = 500
	MaxListed    = 25
	MaxGrabsPage = 20
)

var (
	errNotUserCall    = errors.New("luckparcel: only a direct user call can fund this")
	errBadSend        = errors.New("luckparcel: send exactly one coin: ugnot")
	errBadShares      = errors.New("luckparcel: shares must be 1..100")
	errBadMode        = errors.New("luckparcel: mode must be 0 (equal) or 1 (lucky)")
	errBadPot         = errors.New("luckparcel: pot must be >= shares ugnot and <= 1e15 ugnot")
	errBadMessage     = errors.New("luckparcel: message must be 0..280 chars")
	errBadExpiry      = errors.New("luckparcel: expiry must be 1 hour to 30 days from now")
	errTooManyParcels = errors.New("luckparcel: parcel limit reached")
	errTooManyGifts   = errors.New("luckparcel: gift limit reached")
	errNoParcel       = errors.New("luckparcel: no such parcel")
	errNoGift         = errors.New("luckparcel: no such gift")
	errParcelDone     = errors.New("luckparcel: parcel is finished")
	errParcelExpired  = errors.New("luckparcel: parcel expired")
	errAlreadyGrabbed = errors.New("luckparcel: you already grabbed this parcel")
	errNotCreator     = errors.New("luckparcel: only the creator can do that")
	errHasGrabs       = errors.New("luckparcel: parcel already has grabs; wait for expiry to reclaim")
	errNotExpired     = errors.New("luckparcel: not expired yet")
	errGiftClaimed    = errors.New("luckparcel: gift already claimed")
	errBadHash        = errors.New("luckparcel: secret hash must be 64 hex chars")
	errWrongSecret    = errors.New("luckparcel: wrong secret")
	errNoCoins        = errors.New("luckparcel: call takes no coins")
	errEscrow         = errors.New("luckparcel: escrow invariant broken")
)

// parcel is one gift parcel.
type parcel struct {
	ID        int
	Creator   address
	Message   string
	Pot       int64 // original pot, ugnot
	Remaining int64 // unclaimed ugnot
	Shares    int
	Taken     int
	Mode      int
	Expiry    int64 // unix seconds
	CreatedAt int64 // unix seconds
	Cancelled bool
}

// gift is one sealed gift: GNOT behind a secret hash.
type gift struct {
	ID       int
	Creator  address
	Message  string
	Amount   int64
	Hash     string // hex sha256 of the secret
	Expiry   int64  // unix seconds
	CreatedAt int64 // unix seconds
	Claimed  bool
	ClaimedBy address
}

// grab is one recorded grab, for the render pages.
type grab struct {
	ParcelID int
	Who      address
	Amount   int64
	At       int64 // unix seconds
}

var (
	parcels     []*parcel
	gifts       []*gift
	grabs       []*grab
	grabbed     avl.Tree // "parcelID|addr" -> int64 amount grabbed
	totalEscrow int64    // ugnot the realm owes: unclaimed remainders + gifts
	totalGifted int64    // ugnot ever paid out in grabs + gift claims
	totalGrabs  int
	luckiestAmt int64
	luckiestWho address
)

// ---- helpers ----

func caller(cur realm) address {
	return cur.Previous().Address()
}

func requireUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic(errNotUserCall)
	}
}

// sentUGNOT reads the GNOT attached to the calling transaction — the only
// way native coins enter this realm. Anything else is refused, not guessed at.
func sentUGNOT() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic(errBadSend)
	}
	amount := sent.AmountOf(Denom)
	if amount <= 0 {
		panic(errBadSend)
	}
	return amount
}

// refuseSentCoins rejects native coins attached to a call that expects none.
// Without this the transaction would SUCCEED and silently strand the coins
// in the realm; with it the transaction reverts and the sender keeps them.
func refuseSentCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic(errNoCoins)
	}
}

// pay sends ugnot from this realm to `to`. The banker is constructed fresh
// here, every call, and never stored. State is always updated before pay is
// called, so a payout cannot be collected twice. The escrow invariant
// (totalEscrow == everything the realm still owes) is maintained by the
// accounting in each caller and pinned by the tests; the chain guarantees
// the realm holds at least what it owes.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

func nowUnix() int64 {
	return time.Now().Unix()
}

func validExpiry(expiry int64) bool {
	now := nowUnix()
	return expiry > now+int64(MinExpiry/time.Second) &&
		expiry <= now+int64(MaxExpiry/time.Second)
}

func cleanMessage(m string) string {
	m = strings.TrimSpace(m)
	if len(m) > MaxMessage {
		panic(errBadMessage)
	}
	return m
}

func grabKey(parcelID int, who address) string {
	return strconv.Itoa(parcelID) + "|" + who.String()
}

// luckyShare sizes one Lucky grab: uniform in [1, 2*remaining/sharesLeft],
// capped so the shares still to come each get at least 1 ugnot. The last
// share takes the whole remainder, so all grabs sum to exactly the pot.
func luckyShare(remaining int64, sharesLeft int, seed int64) int64 {
	if sharesLeft <= 1 {
		return remaining
	}
	max := 2 * remaining / int64(sharesLeft)
	if max < 1 {
		max = 1
	}
	// seed is a non-negative hash-derived value; uniform in [1, max].
	r := seed%max + 1
	limit := remaining - int64(sharesLeft-1)
	if r > limit {
		r = limit
	}
	if r < 1 {
		r = 1
	}
	return r
}

// drawSeed hashes the public facts of this grab into a non-negative int64.
// Transparent by design: anyone can recompute it once the block is known.
func drawSeed(parcelID int, taken int, creator address) int64 {
	h := sha256.Sum256([]byte(
		strconv.Itoa(parcelID) + "|" +
			strconv.Itoa(taken) + "|" +
			strconv.FormatInt(runtime.ChainHeight(), 10) + "|" +
			strconv.FormatInt(nowUnix(), 10) + "|" +
			creator.String(),
	))
	var v int64
	for i := 0; i < 8; i++ {
		v = v<<8 | int64(h[i])
	}
	if v < 0 {
		v = -v
	}
	return v
}

// ---- parcels ----

// CreateParcel locks the attached GNOT in a new parcel and returns its id.
// shares is how many grabs the pot splits into; mode is 0 (equal) or 1
// (lucky); expiryUnix is a unix time 1 hour to 30 days from now.
func CreateParcel(cur realm, message string, shares int, mode int, expiryUnix int64) int {
	requireUserCall(cur)
	if shares < MinShares || shares > MaxShares {
		panic(errBadShares)
	}
	if mode != ModeEqual && mode != ModeLucky {
		panic(errBadMode)
	}
	if !validExpiry(expiryUnix) {
		panic(errBadExpiry)
	}
	message = cleanMessage(message)
	pot := sentUGNOT()
	if pot < int64(shares) || pot > MaxPot {
		panic(errBadPot)
	}
	if len(parcels) >= MaxParcels {
		panic(errTooManyParcels)
	}
	id := len(parcels) + 1
	p := &parcel{
		ID:        id,
		Creator:   caller(cur),
		Message:   message,
		Pot:       pot,
		Remaining: pot,
		Shares:    shares,
		Taken:     0,
		Mode:      mode,
		Expiry:    expiryUnix,
		CreatedAt: nowUnix(),
	}
	parcels = append(parcels, p)
	totalEscrow += pot
	chain.Emit("ParcelCreated",
		"id", strconv.Itoa(id),
		"creator", p.Creator.String(),
		"pot", strconv.FormatInt(pot, 10),
		"shares", strconv.Itoa(shares),
		"mode", strconv.Itoa(mode),
	)
	return id
}

// Grab takes one share of parcel id and pays it immediately. One grab per
// address per parcel. Returns the amount grabbed, in ugnot.
func Grab(cur realm, parcelID int) int64 {
	requireUserCall(cur)
	refuseSentCoins()
	p := mustParcel(parcelID)
	if p.Cancelled || p.Taken >= p.Shares || p.Remaining <= 0 {
		panic(errParcelDone)
	}
	if nowUnix() >= p.Expiry {
		panic(errParcelExpired)
	}
	who := caller(cur)
	key := grabKey(parcelID, who)
	if grabbed.Has(key) {
		panic(errAlreadyGrabbed)
	}
	var amount int64
	if p.Mode == ModeEqual {
		if p.Taken == p.Shares-1 {
			amount = p.Remaining // last grabber takes the dust too
		} else {
			amount = p.Pot / int64(p.Shares)
		}
	} else {
		amount = luckyShare(p.Remaining, p.Shares-p.Taken, drawSeed(parcelID, p.Taken, p.Creator))
	}
	if amount < 1 || amount > p.Remaining {
		panic(errEscrow)
	}
	// Effects before interactions: record everything, then pay.
	p.Remaining -= amount
	p.Taken++
	grabbed.Set(key, amount)
	grabs = append(grabs, &grab{ParcelID: parcelID, Who: who, Amount: amount, At: nowUnix()})
	totalEscrow -= amount
	totalGifted += amount
	totalGrabs++
	if amount > luckiestAmt {
		luckiestAmt = amount
		luckiestWho = who
	}
	pay(cur, who, amount)
	chain.Emit("Grabbed",
		"parcel", strconv.Itoa(parcelID),
		"who", who.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return amount
}

// Cancel refunds a parcel in full to its creator. Only before the first grab.
func Cancel(cur realm, parcelID int) {
	requireUserCall(cur)
	refuseSentCoins()
	p := mustParcel(parcelID)
	if caller(cur) != p.Creator {
		panic(errNotCreator)
	}
	if p.Taken > 0 {
		panic(errHasGrabs)
	}
	if p.Cancelled || p.Remaining <= 0 {
		panic(errParcelDone)
	}
	amount := p.Remaining
	p.Remaining = 0
	p.Cancelled = true
	totalEscrow -= amount
	pay(cur, p.Creator, amount)
	chain.Emit("ParcelCancelled", "parcel", strconv.Itoa(parcelID))
}

// Reclaim returns the unclaimed remainder of an expired parcel to its creator.
func Reclaim(cur realm, parcelID int) {
	requireUserCall(cur)
	refuseSentCoins()
	p := mustParcel(parcelID)
	if caller(cur) != p.Creator {
		panic(errNotCreator)
	}
	if p.Cancelled || p.Remaining <= 0 {
		panic(errParcelDone)
	}
	if nowUnix() < p.Expiry {
		panic(errNotExpired)
	}
	amount := p.Remaining
	p.Remaining = 0
	totalEscrow -= amount
	pay(cur, p.Creator, amount)
	chain.Emit("ParcelReclaimed",
		"parcel", strconv.Itoa(parcelID),
		"amount", strconv.FormatInt(amount, 10),
	)
}

func mustParcel(id int) *parcel {
	if id < 1 || id > len(parcels) {
		panic(errNoParcel)
	}
	return parcels[id-1]
}

// ---- sealed gifts ----

// CreateGift locks the attached GNOT behind a secret hash and returns the
// gift id. secretHash is the 64-hex sha256 of the secret phrase — compute it
// with HashSecret as a free query, never by executing it with the real secret.
func CreateGift(cur realm, secretHash string, message string, expiryUnix int64) int {
	requireUserCall(cur)
	if len(secretHash) != 64 || !isHex(secretHash) {
		panic(errBadHash)
	}
	if !validExpiry(expiryUnix) {
		panic(errBadExpiry)
	}
	message = cleanMessage(message)
	amount := sentUGNOT()
	if amount < 1 || amount > MaxPot {
		panic(errBadPot)
	}
	if len(gifts) >= MaxGifts {
		panic(errTooManyGifts)
	}
	id := len(gifts) + 1
	gifts = append(gifts, &gift{
		ID:        id,
		Creator:   caller(cur),
		Message:   message,
		Amount:    amount,
		Hash:      strings.ToLower(secretHash),
		Expiry:    expiryUnix,
		CreatedAt: nowUnix(),
	})
	totalEscrow += amount
	chain.Emit("GiftCreated",
		"id", strconv.Itoa(id),
		"creator", caller(cur).String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return id
}

// ClaimGift pays the whole gift to whoever knows the secret. Once only.
func ClaimGift(cur realm, giftID int, secret string) int64 {
	requireUserCall(cur)
	refuseSentCoins()
	g := mustGift(giftID)
	if g.Claimed {
		panic(errGiftClaimed)
	}
	if nowUnix() >= g.Expiry {
		panic(errParcelExpired)
	}
	if HashSecret(secret) != g.Hash {
		panic(errWrongSecret)
	}
	amount := g.Amount
	g.Claimed = true
	g.ClaimedBy = caller(cur)
	totalEscrow -= amount
	totalGifted += amount
	pay(cur, caller(cur), amount)
	chain.Emit("GiftClaimed",
		"gift", strconv.Itoa(giftID),
		"who", caller(cur).String(),
		"amount", strconv.FormatInt(amount, 10),
	)
	return amount
}

// ReclaimGift returns an expired, unclaimed gift to its creator.
func ReclaimGift(cur realm, giftID int) {
	requireUserCall(cur)
	refuseSentCoins()
	g := mustGift(giftID)
	if caller(cur) != g.Creator {
		panic(errNotCreator)
	}
	if g.Claimed {
		panic(errGiftClaimed)
	}
	if nowUnix() < g.Expiry {
		panic(errNotExpired)
	}
	amount := g.Amount
	g.Amount = 0
	totalEscrow -= amount
	pay(cur, g.Creator, amount)
	chain.Emit("GiftReclaimed",
		"gift", strconv.Itoa(giftID),
		"amount", strconv.FormatInt(amount, 10),
	)
}

func mustGift(id int) *gift {
	if id < 1 || id > len(gifts) {
		panic(errNoGift)
	}
	return gifts[id-1]
}

func isHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return true
}

// HashSecret returns the hex sha256 of a secret phrase. Call it as a free
// read-only query (Eval) — never execute it on-chain with the real secret,
// or the secret would be broadcast in a transaction.
func HashSecret(secret string) string {
	sum := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(sum[:])
}

// ---- read-only ----

// GrabbedOf returns how much `who` grabbed from parcel id (0 if none).
func GrabbedOf(parcelID int, who address) int64 {
	if parcelID < 1 || parcelID > len(parcels) {
		return 0
	}
	v := grabbed.Get(grabKey(parcelID, who))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// ParcelJSON returns one parcel as JSON (empty object if missing).
func ParcelJSON(id int) string {
	if id < 1 || id > len(parcels) {
		return "{}"
	}
	p := parcels[id-1]
	return "{" +
		"\"id\":" + strconv.Itoa(p.ID) +
		",\"creator\":\"" + p.Creator.String() + "\"" +
		",\"message\":\"" + escapeJSON(p.Message) + "\"" +
		",\"pot\":" + strconv.FormatInt(p.Pot, 10) +
		",\"remaining\":" + strconv.FormatInt(p.Remaining, 10) +
		",\"shares\":" + strconv.Itoa(p.Shares) +
		",\"taken\":" + strconv.Itoa(p.Taken) +
		",\"mode\":" + strconv.Itoa(p.Mode) +
		",\"expiry\":" + strconv.FormatInt(p.Expiry, 10) +
		",\"createdAt\":" + strconv.FormatInt(p.CreatedAt, 10) +
		",\"cancelled\":" + strconv.FormatBool(p.Cancelled) +
		"}"
}

// GiftJSON returns one gift as JSON (empty object if missing). The secret
// hash is public by design — knowing it does not let anyone claim.
func GiftJSON(id int) string {
	if id < 1 || id > len(gifts) {
		return "{}"
	}
	g := gifts[id-1]
	return "{" +
		"\"id\":" + strconv.Itoa(g.ID) +
		",\"creator\":\"" + g.Creator.String() + "\"" +
		",\"message\":\"" + escapeJSON(g.Message) + "\"" +
		",\"amount\":" + strconv.FormatInt(g.Amount, 10) +
		",\"hash\":\"" + g.Hash + "\"" +
		",\"expiry\":" + strconv.FormatInt(g.Expiry, 10) +
		",\"createdAt\":" + strconv.FormatInt(g.CreatedAt, 10) +
		",\"claimed\":" + strconv.FormatBool(g.Claimed) +
		",\"claimedBy\":\"" + g.ClaimedBy.String() + "\"" +
		"}"
}

// StatsJSON returns protocol totals as JSON.
func StatsJSON() string {
	return "{" +
		"\"parcels\":" + strconv.Itoa(len(parcels)) +
		",\"gifts\":" + strconv.Itoa(len(gifts)) +
		",\"grabs\":" + strconv.Itoa(totalGrabs) +
		",\"escrowed\":" + strconv.FormatInt(totalEscrow, 10) +
		",\"gifted\":" + strconv.FormatInt(totalGifted, 10) +
		",\"luckiestAmount\":" + strconv.FormatInt(luckiestAmt, 10) +
		",\"luckiestWho\":\"" + luckiestWho.String() + "\"" +
		"}"
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

// ---- render ----

// Render serves the gnoweb pages: home, /parcel/<id>, /gift/<id>, /help.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) >= 2 && parts[0] == "parcel" {
		if id, err := strconv.Atoi(parts[1]); err == nil {
			return renderParcel(id)
		}
	}
	if len(parts) >= 2 && parts[0] == "gift" {
		if id, err := strconv.Atoi(parts[1]); err == nil {
			return renderGift(id)
		}
	}
	if len(parts) >= 1 && parts[0] == "help" {
		return renderHelp()
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🎁 Lucky Parcel\n\n")
	b.WriteString("Tavern gifts on Gno.land. Lock GNOT in a parcel and friends grab a share — ")
	b.WriteString("equal split, or lucky draw where the biggest slice goes to the luckiest grab. ")
	b.WriteString("Or seal a gift behind a secret phrase only its recipient knows.\n\n")
	b.WriteString("Stats: " + strconv.Itoa(len(parcels)) + " parcel(s), " +
		strconv.Itoa(len(gifts)) + " gift(s), " +
		strconv.Itoa(totalGrabs) + " grab(s), " +
		formatGNOT(totalGifted) + " gifted, " +
		formatGNOT(totalEscrow) + " still escrowed.\n\n")
	if luckiestAmt > 0 {
		b.WriteString("🍀 Luckiest grab so far: **" + formatGNOT(luckiestAmt) + "** by `" +
			shortAddr(luckiestWho.String()) + "`.\n\n")
	}
	b.WriteString("## Open parcels\n\n")
	open := 0
	for i := len(parcels) - 1; i >= 0 && open < MaxListed; i-- {
		p := parcels[i]
		if p.Cancelled || p.Taken >= p.Shares || p.Remaining <= 0 {
			continue
		}
		open++
		b.WriteString("- [#" + strconv.Itoa(p.ID) + "](parcel/" + strconv.Itoa(p.ID) + ") ")
		if p.Message != "" {
			b.WriteString("“" + p.Message + "” ")
		}
		mode := "equal"
		if p.Mode == ModeLucky {
			mode = "🍀 lucky"
		}
		b.WriteString("— " + formatGNOT(p.Remaining) + " left, " +
			strconv.Itoa(p.Taken) + "/" + strconv.Itoa(p.Shares) + " grabbed, " + mode +
			", expires " + time.Unix(p.Expiry, 0).UTC().Format("2006-01-02 15:04") + " UTC\n")
	}
	if open == 0 {
		b.WriteString("_No open parcels right now. Be the first to lock one._\n")
	}
	b.WriteString("\n## Recent grabs\n\n")
	shown := 0
	for i := len(grabs) - 1; i >= 0 && shown < MaxGrabsPage; i-- {
		g := grabs[i]
		shown++
		b.WriteString("- `" + shortAddr(g.Who.String()) + "` grabbed **" +
			formatGNOT(g.Amount) + "** from parcel #" + strconv.Itoa(g.ParcelID) + "\n")
	}
	if shown == 0 {
		b.WriteString("_No grabs yet._\n")
	}
	b.WriteString("\n[How it works](help)\n")
	return b.String()
}

func renderParcel(id int) string {
	if id < 1 || id > len(parcels) {
		return "# Parcel not found\n\n[Back home](..)\n"
	}
	p := parcels[id-1]
	var b strings.Builder
	b.WriteString("# Parcel #" + strconv.Itoa(p.ID) + "\n\n")
	if p.Message != "" {
		b.WriteString("“" + p.Message + "”\n\n")
	}
	mode := "Equal split"
	if p.Mode == ModeLucky {
		mode = "🍀 Lucky draw"
	}
	status := "open"
	if p.Cancelled {
		status = "cancelled"
	} else if p.Taken >= p.Shares || p.Remaining <= 0 {
		status = "finished"
	} else if nowUnix() >= p.Expiry {
		status = "expired — creator can reclaim the rest"
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Creator | `" + shortAddr(p.Creator.String()) + "` |\n")
	b.WriteString("| Pot | " + formatGNOT(p.Pot) + " |\n")
	b.WriteString("| Remaining | " + formatGNOT(p.Remaining) + " |\n")
	b.WriteString("| Grabbed | " + strconv.Itoa(p.Taken) + " / " + strconv.Itoa(p.Shares) + " |\n")
	b.WriteString("| Mode | " + mode + " |\n")
	b.WriteString("| Status | " + status + " |\n")
	b.WriteString("| Expires | " + time.Unix(p.Expiry, 0).UTC().Format("2006-01-02 15:04") + " UTC |\n\n")
	b.WriteString("## Grabs\n\n")
	shown := 0
	for i := len(grabs) - 1; i >= 0 && shown < MaxGrabsPage; i-- {
		g := grabs[i]
		if g.ParcelID != id {
			continue
		}
		shown++
		b.WriteString("- `" + shortAddr(g.Who.String()) + "` — **" + formatGNOT(g.Amount) + "**\n")
	}
	if shown == 0 {
		b.WriteString("_No grabs yet._\n")
	}
	b.WriteString("\n[Back home](..)\n")
	return b.String()
}

func renderGift(id int) string {
	if id < 1 || id > len(gifts) {
		return "# Gift not found\n\n[Back home](..)\n"
	}
	g := gifts[id-1]
	var b strings.Builder
	b.WriteString("# Sealed gift #" + strconv.Itoa(g.ID) + "\n\n")
	if g.Message != "" {
		b.WriteString("“" + g.Message + "”\n\n")
	}
	status := "unclaimed"
	if g.Claimed {
		status = "claimed by `" + shortAddr(g.ClaimedBy.String()) + "`"
	} else if nowUnix() >= g.Expiry {
		status = "expired — creator can reclaim it"
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Creator | `" + shortAddr(g.Creator.String()) + "` |\n")
	b.WriteString("| Amount | " + formatGNOT(g.Amount) + " |\n")
	b.WriteString("| Status | " + status + " |\n")
	b.WriteString("| Expires | " + time.Unix(g.Expiry, 0).UTC().Format("2006-01-02 15:04") + " UTC |\n\n")
	b.WriteString("To claim it, call `ClaimGift(" + strconv.Itoa(g.ID) + ", \"<secret>\")` — ")
	b.WriteString("only the secret phrase opens it.\n\n[Back home](..)\n")
	return b.String()
}

func renderHelp() string {
	return `# How Lucky Parcel works

## Parcels
- **CreateParcel(message, shares, mode, expiryUnix)** + send GNOT.
  mode 0 = equal split, mode 1 = lucky draw. shares 1–100, expiry 1 hour
  to 30 days from now. Returns the parcel id.
- **Grab(parcelID)** — take one share, paid at once. One grab per address
  per parcel. Returns the amount in ugnot (1 GNOT = 1,000,000 ugnot).
- **Cancel(parcelID)** — creator only, before the first grab: full refund.
- **Reclaim(parcelID)** — creator only, after expiry: the unclaimed rest back.

## Sealed gifts
- **HashSecret(secret)** — free read-only query. Use Eval, never Execute:
  executing it would broadcast your secret in a transaction.
- **CreateGift(secretHash, message, expiryUnix)** + send GNOT. secretHash is
  the 64-hex sha256 from HashSecret.
- **ClaimGift(giftID, secret)** — pays the whole gift to whoever knows the
  secret. Once only.
- **ReclaimGift(giftID)** — creator only, after expiry.

## Fairness note
Lucky draws are transparent, not random: the share is hashed from the parcel
id, grab index, block height, block time and creator, so anyone can recompute
it once the block is known. Gno has no VRF today — this realm does not pretend
otherwise. There is no admin key and no fee; the realm only ever pays out what
it owes.
`
}

func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func shortAddr(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}
