package hearthside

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

// Round statuses. The stored status only moves forward:
//
//	open -> funded -> settled
//	open -> cancelled
//	funded -> refunding (first refund after the settle grace period)
//
// An open round past its deadline is expired: chips close and refunds
// open, but the stored status stays open until someone acts.
const (
	statusOpen      = 0
	statusFunded    = 1
	statusSettled   = 2
	statusCancelled = 3
	statusRefunding = 4
)

const (
	// settleGraceBlocks is how long a funded round waits for its host
	// to settle before contributors may refund instead. It protects
	// contributors from a host who vanishes after funding.
	settleGraceBlocks int64 = 2000

	minTargetUgnot int64 = 1000
	maxTargetUgnot int64 = 1_000_000_000_000_000

	minDurationBlocks int64 = 10
	maxDurationBlocks int64 = 1_000_000

	maxTitleBytes   = 80
	maxMessageBytes = 280

	// maxContributors bounds the per-round contributor list so Render
	// and storage stay predictable.
	maxContributors = 500

	// signCooldownBlocks is the minimum block gap between two
	// guestbook signatures from the same address.
	signCooldownBlocks int64 = 10
)

// Round is one tavern round: a shared target, escrowed chips, and a
// payee who receives the target when the host settles.
type Round struct {
	id           int
	host         address
	payee        address
	title        string
	target       int64 // ugnot to collect
	funded       int64 // ugnot currently escrowed for this round
	deadline     int64 // block height; chips close after this height
	status       int
	contributors []address // first-chip order, for display
}

// Entry is one guestbook signature on the tavern wall.
type Entry struct {
	id      int
	author  address
	message string
	height  int64
	cheers  int
}

var (
	// pkgPath is this realm's own package path, captured at deploy
	// time so Render can build absolute gnoweb links.
	pkgPath string
	// deployer is the account that deployed the realm. Only the
	// deployer may set the keeper.
	deployer address
	// keeper receives tips. Zero until the deployer sets it; tips
	// received before then are held by the realm.
	keeper address

	rounds      = avl.NewTree() // padded round id -> *Round
	nextRoundID int
	contribs    = avl.NewTree() // "roundID/address" -> int64 ugnot escrowed
	heldUgnot   int64           // sum of Round.funded over all rounds

	entries     = avl.NewTree() // padded entry id -> *Entry
	nextEntryID int
	cheered     = avl.NewTree() // "entryID/address" -> bool
	lastSign    = avl.NewTree() // address -> int64 height of last signature

	heldTips   int64           // tips waiting for a keeper to withdraw
	totalTips  int64           // lifetime tips received, ugnot
	tipCount   int             // lifetime number of tips
	tipsByAddr = avl.NewTree() // address -> int64 lifetime ugnot tipped
)

func init(cur realm) {
	pkgPath = cur.PkgPath()
	deployer = cur.Previous().Address()
}

// ---------------------------------------------------------------------
// Guards and money helpers
// ---------------------------------------------------------------------

// requireUserCall rejects every caller that is not a direct EOA call.
// unsafe.OriginSend() only describes coins that really landed at this
// realm for pure user calls, so every mutator requires one.
func requireUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("hearthside: only direct user calls (maketx call) are accepted")
	}
}

// requireNoCoins rejects calls that attach coins to a non-payable
// function, so stray ugnot can never get stuck in the realm.
func requireNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("hearthside: this function does not accept coins")
	}
}

// sentUgnot returns the ugnot attached to this call. Callers must
// have already run requireUserCall and runtime.AssertOriginCall()
// directly in the exported function: AssertOriginCall counts call
// frames, so it cannot live inside this helper.
func sentUgnot() int64 {
	sent := unsafe.OriginSend()
	for _, coin := range sent {
		if coin.Denom != "ugnot" {
			panic("hearthside: only ugnot is accepted")
		}
		if coin.Amount < 0 {
			panic("hearthside: negative coin amount")
		}
	}
	return sent.AmountOf("ugnot")
}

// sendUgnot pays amount ugnot out of the realm's own balance. Callers
// must finish all state changes first (checks-effects-interactions);
// this helper only moves coins.
func sendUgnot(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, "ugnot") < amount {
		panic("hearthside: realm balance below accounted escrow")
	}
	b.SendCoins(realmAddr, to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// padKey renders an id as a fixed-width avl key so lexicographic key
// order matches numeric order (newest last, ReverseIterate = newest
// first).
func padKey(id int) string {
	s := strconv.Itoa(id)
	if len(s) >= 12 {
		return s
	}
	return strings.Repeat("0", 12-len(s)) + s
}

func contribKey(roundID int, who address) string {
	return padKey(roundID) + "/" + who.String()
}

func mustRound(roundID int) *Round {
	v := rounds.Get(padKey(roundID))
	if v == nil {
		panic("hearthside: round not found")
	}
	return v.(*Round)
}

func findRound(roundID int) (*Round, bool) {
	v := rounds.Get(padKey(roundID))
	if v == nil {
		return nil, false
	}
	return v.(*Round), true
}

func mustEntry(entryID int) *Entry {
	v := entries.Get(padKey(entryID))
	if v == nil {
		panic("hearthside: guestbook entry not found")
	}
	return v.(*Entry)
}

func findEntry(entryID int) (*Entry, bool) {
	v := entries.Get(padKey(entryID))
	if v == nil {
		return nil, false
	}
	return v.(*Entry), true
}

func contributionOf(roundID int, who address) int64 {
	v := contribs.Get(contribKey(roundID, who))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// addContribution escrows amount ugnot from who into round r. The
// caller has already verified the coins arrived and capped amount at
// the round's remaining target.
func addContribution(r *Round, who address, amount int64) {
	if amount <= 0 {
		return
	}
	prev := contributionOf(r.id, who)
	if prev == 0 {
		if len(r.contributors) >= maxContributors {
			panic("hearthside: round contributor limit reached")
		}
		r.contributors = append(r.contributors, who)
	}
	contribs.Set(contribKey(r.id, who), prev+amount)
	r.funded += amount
	heldUgnot += amount
	if r.funded == r.target {
		r.status = statusFunded
		chain.Emit("RoundFunded", "round", strconv.Itoa(r.id), "target", ufmt.Sprintf("%d", r.target))
	}
}

// refundable reports whether contributors may pull refunds from r at
// the given height.
func refundable(r *Round, height int64) bool {
	switch r.status {
	case statusCancelled, statusRefunding:
		return true
	case statusOpen:
		return height > r.deadline
	case statusFunded:
		return height > r.deadline+settleGraceBlocks
	}
	return false
}

// ---------------------------------------------------------------------
// Rounds
// ---------------------------------------------------------------------

// OpenRound opens a new round and returns its id. The host may attach
// a first chip with the call; any amount above the target is refunded
// immediately. Chips close after durationBlocks; if the round is
// funded, the host then has settleGraceBlocks to settle before
// contributors may refund instead.
func OpenRound(cur realm, title string, payee address, targetUgnot int64, durationBlocks int64) int {
	requireUserCall(cur)

	if len(title) == 0 || len(title) > maxTitleBytes {
		panic("hearthside: title must be 1-80 bytes")
	}
	if payee == "" {
		panic("hearthside: payee must not be the zero address")
	}
	if payee == cur.Address() {
		panic("hearthside: payee must not be the realm itself")
	}
	if targetUgnot < minTargetUgnot || targetUgnot > maxTargetUgnot {
		panic("hearthside: target out of range")
	}
	if durationBlocks < minDurationBlocks || durationBlocks > maxDurationBlocks {
		panic("hearthside: duration out of range")
	}

	// AssertOriginCall sits after input validation but before any
	// state change: it proves the send envelope was credited to this
	// realm (not an aliasing realm), and it counts call frames, so
	// it must be called directly from this exported function.
	runtime.AssertOriginCall()
	sent := sentUgnot()

	host := cur.Previous().Address()
	height := runtime.ChainHeight()

	nextRoundID++
	r := &Round{
		id:       nextRoundID,
		host:     host,
		payee:    payee,
		title:    title,
		target:   targetUgnot,
		deadline: height + durationBlocks,
		status:   statusOpen,
	}
	rounds.Set(padKey(r.id), r)

	accepted := sent
	if accepted > targetUgnot {
		accepted = targetUgnot
	}
	addContribution(r, host, accepted)
	if excess := sent - accepted; excess > 0 {
		sendUgnot(cur, host, excess)
	}

	chain.Emit("RoundOpened",
		"round", strconv.Itoa(r.id),
		"host", host.String(),
		"payee", payee.String(),
		"target", ufmt.Sprintf("%d", targetUgnot),
		"deadline", ufmt.Sprintf("%d", r.deadline))
	return r.id
}

// ChipIn chips the attached ugnot into a round and returns the amount
// accepted. Chips above the remaining target are refunded immediately,
// so a round never collects more than its target. Chips close once a
// round is funded, settled, cancelled, or past its deadline.
func ChipIn(cur realm, roundID int) int64 {
	requireUserCall(cur)

	r := mustRound(roundID)
	height := runtime.ChainHeight()
	if r.status != statusOpen {
		panic("hearthside: round is not open for chips")
	}
	if height > r.deadline {
		panic("hearthside: round deadline has passed")
	}

	// Reading the envelope for validation is safe before
	// AssertOriginCall; crediting and paying out happen only after
	// it proves the envelope was credited to this realm.
	sent := sentUgnot()
	if sent <= 0 {
		panic("hearthside: chip must send ugnot")
	}
	runtime.AssertOriginCall()

	caller := cur.Previous().Address()
	remaining := r.target - r.funded
	accepted := sent
	if accepted > remaining {
		accepted = remaining
	}
	addContribution(r, caller, accepted)
	if excess := sent - accepted; excess > 0 {
		sendUgnot(cur, caller, excess)
	}

	chain.Emit("ChippedIn",
		"round", strconv.Itoa(r.id),
		"from", caller.String(),
		"accepted", ufmt.Sprintf("%d", accepted),
		"funded", ufmt.Sprintf("%d", r.funded))
	return accepted
}

// SettleRound pays a funded round's target to its payee. Only the host
// may settle, and only within the settle grace period after the
// deadline; after that, contributors may refund instead.
func SettleRound(cur realm, roundID int) {
	requireUserCall(cur)
	requireNoCoins()

	r := mustRound(roundID)
	caller := cur.Previous().Address()
	if caller != r.host {
		panic("hearthside: only the host may settle")
	}
	if r.status != statusFunded {
		panic("hearthside: round is not funded")
	}
	height := runtime.ChainHeight()
	if height > r.deadline+settleGraceBlocks {
		panic("hearthside: settle window has passed; contributors may refund")
	}

	amount := r.funded // == target by construction
	r.status = statusSettled
	r.funded = 0
	heldUgnot -= amount
	sendUgnot(cur, r.payee, amount)

	chain.Emit("RoundSettled",
		"round", strconv.Itoa(r.id),
		"payee", r.payee.String(),
		"amount", ufmt.Sprintf("%d", amount))
}

// CancelRound cancels an open round. Only the host may cancel, and
// only before the round is funded; once funded, the host is committed
// (contributors are protected by the settle grace period instead).
// Cancelling opens refunds for every contributor.
func CancelRound(cur realm, roundID int) {
	requireUserCall(cur)
	requireNoCoins()

	r := mustRound(roundID)
	caller := cur.Previous().Address()
	if caller != r.host {
		panic("hearthside: only the host may cancel")
	}
	if r.status != statusOpen {
		panic("hearthside: only an open round can be cancelled")
	}

	r.status = statusCancelled
	chain.Emit("RoundCancelled", "round", strconv.Itoa(r.id))
}

// Refund pulls the caller's own contribution back out of a round and
// returns the amount refunded. Refunds open when a round is cancelled,
// expires unfunded, or stays funded past its settle grace period.
// Nobody can refund anyone else's contribution.
func Refund(cur realm, roundID int) int64 {
	requireUserCall(cur)
	requireNoCoins()

	r := mustRound(roundID)
	height := runtime.ChainHeight()
	if !refundable(r, height) {
		panic("hearthside: refunds are not open for this round")
	}

	caller := cur.Previous().Address()
	amount := contributionOf(r.id, caller)
	if amount <= 0 {
		panic("hearthside: nothing to refund")
	}

	if r.status == statusFunded {
		r.status = statusRefunding
	}
	contribs.Set(contribKey(r.id, caller), int64(0))
	r.funded -= amount
	heldUgnot -= amount
	sendUgnot(cur, caller, amount)

	chain.Emit("Refunded",
		"round", strconv.Itoa(r.id),
		"to", caller.String(),
		"amount", ufmt.Sprintf("%d", amount))
	return amount
}

// ---------------------------------------------------------------------
// Guestbook
// ---------------------------------------------------------------------

// SignGuestbook signs the tavern wall and returns the entry id.
// Signatures are limited to one per address per signCooldownBlocks.
func SignGuestbook(cur realm, message string) int {
	requireUserCall(cur)
	requireNoCoins()

	if len(message) == 0 || len(message) > maxMessageBytes {
		panic("hearthside: message must be 1-280 bytes")
	}

	caller := cur.Previous().Address()
	height := runtime.ChainHeight()
	if v := lastSign.Get(caller.String()); v != nil {
		if height-v.(int64) < signCooldownBlocks {
			panic("hearthside: guestbook cooldown; wait a few blocks")
		}
	}

	nextEntryID++
	e := &Entry{
		id:      nextEntryID,
		author:  caller,
		message: message,
		height:  height,
	}
	entries.Set(padKey(e.id), e)
	lastSign.Set(caller.String(), height)

	chain.Emit("GuestbookSigned",
		"entry", strconv.Itoa(e.id),
		"author", caller.String())
	return e.id
}

// Cheer cheers a guestbook entry and returns its new cheer count.
// Each address may cheer an entry once, and nobody may cheer their
// own entry.
func Cheer(cur realm, entryID int) int {
	requireUserCall(cur)
	requireNoCoins()

	e := mustEntry(entryID)
	caller := cur.Previous().Address()
	if caller == e.author {
		panic("hearthside: you cannot cheer your own entry")
	}
	key := padKey(e.id) + "/" + caller.String()
	if cheered.Get(key) != nil {
		panic("hearthside: already cheered this entry")
	}
	cheered.Set(key, true)
	e.cheers++

	chain.Emit("Cheered",
		"entry", strconv.Itoa(e.id),
		"by", caller.String(),
		"cheers", strconv.Itoa(e.cheers))
	return e.cheers
}

// ---------------------------------------------------------------------
// Tip jar
// ---------------------------------------------------------------------

// TipKeeper tips the keeper the attached ugnot and returns the amount
// tipped. Once a keeper is set, tips are forwarded immediately;
// before that, they are held by the realm for the keeper to withdraw.
func TipKeeper(cur realm) int64 {
	requireUserCall(cur)
	sent := sentUgnot()
	if sent <= 0 {
		panic("hearthside: tip must send ugnot")
	}
	runtime.AssertOriginCall()

	caller := cur.Previous().Address()
	totalTips += sent
	tipCount++
	prev := int64(0)
	if v := tipsByAddr.Get(caller.String()); v != nil {
		prev = v.(int64)
	}
	tipsByAddr.Set(caller.String(), prev+sent)

	if keeper != "" {
		sendUgnot(cur, keeper, sent)
	} else {
		heldTips += sent
	}

	chain.Emit("Tipped",
		"from", caller.String(),
		"amount", ufmt.Sprintf("%d", sent),
		"forwarded", ufmt.Sprintf("%t", keeper != ""))
	return sent
}

// SetKeeper sets (or rotates) the keeper who receives tips. Only the
// deployer may call it. The deployer is captured from the package
// creator at init; in contexts where init has no user previous (unit
// tests), the first direct caller claims the deployer role. The
// deployer should set the keeper immediately after deploying; until
// then tips accumulate in the realm and can be withdrawn by the
// keeper once set.
func SetKeeper(cur realm, newKeeper address) {
	requireUserCall(cur)
	requireNoCoins()

	caller := cur.Previous().Address()
	if deployer == "" {
		deployer = caller
		chain.Emit("DeployerClaimed", "deployer", caller.String())
	}
	if caller != deployer {
		panic("hearthside: only the deployer may set the keeper")
	}
	if newKeeper == "" {
		panic("hearthside: keeper must not be the zero address")
	}
	if newKeeper == cur.Address() {
		panic("hearthside: keeper must not be the realm itself")
	}

	keeper = newKeeper
	chain.Emit("KeeperSet", "keeper", newKeeper.String())
}

// WithdrawTips sends all held tips to the keeper and returns the
// amount withdrawn. Only the keeper may call it.
func WithdrawTips(cur realm) int64 {
	requireUserCall(cur)
	requireNoCoins()

	caller := cur.Previous().Address()
	if keeper == "" || caller != keeper {
		panic("hearthside: only the keeper may withdraw tips")
	}
	amount := heldTips
	if amount <= 0 {
		panic("hearthside: no tips held")
	}
	heldTips = 0
	sendUgnot(cur, keeper, amount)

	chain.Emit("TipsWithdrawn",
		"keeper", keeper.String(),
		"amount", ufmt.Sprintf("%d", amount))
	return amount
}

// ---------------------------------------------------------------------
// Read-only getters
// ---------------------------------------------------------------------

// Keeper returns the current keeper address (zero until set).
func Keeper() address { return keeper }

// Deployer returns the account that deployed the realm.
func Deployer() address { return deployer }

// HeldUgnot returns the ugnot escrowed across all rounds.
func HeldUgnot() int64 { return heldUgnot }

// HeldTips returns the ugnot held in the tip jar awaiting withdrawal.
func HeldTips() int64 { return heldTips }

// TotalTips returns the lifetime ugnot tipped.
func TotalTips() int64 { return totalTips }

// TipCount returns the lifetime number of tips.
func TipCount() int { return tipCount }

// RoundCount returns the number of rounds ever opened.
func RoundCount() int { return nextRoundID }

// EntryCount returns the number of guestbook entries.
func EntryCount() int { return nextEntryID }

// ContributionOf returns who's escrowed contribution to a round
// (0 if none).
func ContributionOf(roundID int, who address) int64 {
	return contributionOf(roundID, who)
}

// CheersOf returns an entry's cheer count (0 if not found).
func CheersOf(entryID int) int {
	e, ok := findEntry(entryID)
	if !ok {
		return 0
	}
	return e.cheers
}

// statusLabel renders a round's status for display at a height.
func statusLabel(r *Round, height int64) string {
	switch r.status {
	case statusSettled:
		return "settled"
	case statusCancelled:
		return "cancelled (refunds open)"
	case statusRefunding:
		return "refunding"
	case statusFunded:
		if height > r.deadline+settleGraceBlocks {
			return "funded, settle window passed (refunds open)"
		}
		return "funded (awaiting host settle)"
	default: // open
		if height > r.deadline {
			return "expired (refunds open)"
		}
		return "open"
	}
}

// RoundStatus returns a round's display status ("not found" if the
// round does not exist).
func RoundStatus(roundID int) string {
	r, ok := findRound(roundID)
	if !ok {
		return "not found"
	}
	return statusLabel(r, runtime.ChainHeight())
}

// GetRound returns a round's public fields. ok is false if the round
// does not exist.
func GetRound(roundID int) (host, payee address, title string, target, funded, deadline int64, status string, ok bool) {
	r, found := findRound(roundID)
	if !found {
		return "", "", "", 0, 0, 0, "not found", false
	}
	return r.host, r.payee, r.title, r.target, r.funded, r.deadline,
		statusLabel(r, runtime.ChainHeight()), true
}

// GetEntry returns a guestbook entry's public fields. ok is false if
// the entry does not exist.
func GetEntry(entryID int) (author address, message string, cheers int, height int64, ok bool) {
	e, found := findEntry(entryID)
	if !found {
		return "", "", 0, 0, false
	}
	return e.author, e.message, e.cheers, e.height, true
}

// RealmBalance returns the realm's actual ugnot bank balance, so
// anyone can check it against HeldUgnot()+HeldTips(). It returns -1
// if the package path is not known yet (before init).
func RealmBalance() int64 {
	if pkgPath == "" {
		return -1
	}
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(pkgPath), "ugnot")
}
