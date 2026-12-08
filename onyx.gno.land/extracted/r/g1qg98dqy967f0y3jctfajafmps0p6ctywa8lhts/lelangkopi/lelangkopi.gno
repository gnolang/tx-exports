// Package lelangkopi is the Lelang Kopi Temanggung auction realm for the
// Gnome Tavern hackathon (Gno.land testnet).
//
// A coffee-lot auction where the bid stays locked until the beans arrive:
// the buyer pays on-chain (escrowed), the seller ships, the buyer confirms
// receipt, and only then is the seller paid. If the seller never ships, the
// winner is refunded in full. Outbid bidders can claim their refund in full
// at any time. No protocol fee, no admin — the realm takes nothing and
// nobody can change its rules.
//
// Prior art, honestly credited: the generic English auction realm on Onyx
// (gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/auction) proved the
// escrow + pull-refund + anti-snipe pattern. This realm keeps that pattern
// and adds what it deliberately omits: structured coffee lots (origin,
// village, altitude, varietal, process, weight, cupping score, harvest
// year) and two-stage delivery settlement (payment releases only on
// shipment + buyer confirmation, or on timeout).
//
// Honest limitations (see README): the realm settles PAYMENT and records
// the WINNER — it cannot verify the physical beans. A buyer who confirms
// receipt without checking the beans has no recourse in v1 (no dispute /
// judge role — deliberate scope cut). A seller who ships late but before
// the deadline still gets paid in full; the deadline, not the speed, is
// the guarantee.
package lelangkopi

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/ufmt/v0"
)

// Denom is the only coin this realm accepts.
const DenomUGNOT = "ugnot"

// MinBid is the dust floor for a first bid (ugnot).
const MinBid = 1000

// MinIncrementBps is the minimum raise over the standing high bid,
// in basis points (500 = 5%).
const MinIncrementBps = 500

// MaxLotsPerSeller caps how many lots one seller may ever list.
// Terminal lots do not free the slot — the seller's record is permanent.
const MaxLotsPerSeller = 50

// DefaultShipWindow / DefaultReceiptWindow are used when a lot is created
// with a 0 window (blocks; ~43,200 blocks is roughly 3 days on Gno.land).
const DefaultShipWindow = int64(43200)
const DefaultReceiptWindow = int64(43200)

// MaxNameLen / MaxNoteLen bound free-text fields (invariant 11).
const MaxNameLen = 100
const MaxNoteLen = 200

// MaxVillageLen / MaxOriginLen bound the coffee origin fields.
const MaxVillageLen = 50
const MaxOriginLen = 100

// Status is the lifecycle state of one lot.
type Status string

const (
	StatusOpen             Status = "open"
	StatusClosed           Status = "closed" // ended with no winner
	StatusAwaitingShipment Status = "awaiting_shipment"
	StatusAwaitingReceipt  Status = "awaiting_receipt"
	StatusSettled          Status = "settled"
	StatusRefunded         Status = "refunded"
	StatusCancelled        Status = "cancelled"
)

// Lot is one coffee lot listed for auction.
type Lot struct {
	ID              int64
	Seller          address
	Name            string // e.g. "Arabika Kledung Natural 10kg"
	Origin          string // e.g. "Temanggung, Jawa Tengah"
	Village         string // e.g. "Kledung"
	AltitudeM       int64  // metres above sea level, e.g. 1400
	Varietal        string // "arabika" | "robusta"
	Process         string // "washed" | "natural" | "honey"
	WeightGrams     int64  // lot weight in grams (10 kg = 10000)
	CuppingScore    int64  // 0 = ungraded, else 50..100 (e.g. 86)
	HarvestYear     int64  // e.g. 2026
	ReservePrice    int64  // ugnot, 0 = no reserve
	StartHeight     int64  // block height created
	EndHeight       int64  // block height bidding ends (anti-snipe extends)
	DurationBlocks  int64  // original duration (caps total anti-snipe extension)
	AntiSnipeBlocks int64  // 0 disables
	ShipWindow      int64  // blocks seller has to ship after close
	ReceiptWindow   int64  // blocks buyer has to confirm after shipment
	ShipDeadline    int64  // set at close
	ReceiptDeadline int64  // set at shipment
	HighBid         int64  // ugnot, 0 if none
	HighBidder      address
	BidCount        int64
	Status          Status
	TrackingNote    string // resi / courier note, set by seller at shipment
	Winner          address
}

// Realm state (persisted globals).
var (
	nextLotID      int64 = 1
	lots                 = make(map[int64]*Lot)
	claimable            = make(map[address]int64)
	sellerLotCount       = make(map[address]int64)
	sellerSettled        = make(map[address]int64)
	sellerRefunded       = make(map[address]int64)
)

// zeroAddress is the empty address (no winner yet).
var zeroAddress address

// CreateLot lists a new coffee lot for auction. The caller becomes the
// seller. Returns the lot id.
//
// Bounds (all validated, panics on violation): name 1..100 chars;
// origin 1..100 chars; village 1..50 chars; altitude 0..4000 m; varietal
// "arabika" | "robusta"; process "washed" | "natural" | "honey"; weight
// 100..100000 grams; cupping 0 (ungraded) or 50..100; harvest year
// 2020..2026; reserve 0 or >= MinBid; duration 10..7500000 blocks;
// anti-snipe 0..duration; ship/receipt windows 0 (= default 43200) or
// >= 10 blocks. At most MaxLotsPerSeller lots per seller, ever.
func CreateLot(cur realm, name, origin, village string, altitudeM int64, varietal, process string, weightGrams, cuppingScore, harvestYear, reservePrice, durationBlocks, antiSnipeBlocks, shipWindow, receiptWindow int64) int64 {
	seller := cur.Previous().Address()

	// --- validate everything before touching state ---
	if len(name) < 1 || len(name) > MaxNameLen {
		panic("CreateLot: name must be 1..100 chars")
	}
	if len(origin) < 1 || len(origin) > MaxOriginLen {
		panic("CreateLot: origin must be 1..100 chars")
	}
	if len(village) < 1 || len(village) > MaxVillageLen {
		panic("CreateLot: village must be 1..50 chars")
	}
	if altitudeM < 0 || altitudeM > 4000 {
		panic("CreateLot: altitude must be 0..4000 m")
	}
	if varietal != "arabika" && varietal != "robusta" {
		panic("CreateLot: varietal must be arabika or robusta")
	}
	if process != "washed" && process != "natural" && process != "honey" {
		panic("CreateLot: process must be washed, natural or honey")
	}
	if weightGrams < 100 || weightGrams > 100000 {
		panic("CreateLot: weight must be 100..100000 grams")
	}
	if cuppingScore != 0 && (cuppingScore < 50 || cuppingScore > 100) {
		panic("CreateLot: cupping score must be 0 (ungraded) or 50..100")
	}
	if harvestYear < 2020 || harvestYear > 2026 {
		panic("CreateLot: harvest year must be 2020..2026")
	}
	if reservePrice != 0 && reservePrice < MinBid {
		panic("CreateLot: reserve must be 0 or >= 1000 ugnot")
	}
	if durationBlocks < 10 || durationBlocks > 7500000 {
		panic("CreateLot: duration must be 10..7500000 blocks")
	}
	if antiSnipeBlocks < 0 || antiSnipeBlocks > durationBlocks {
		panic("CreateLot: anti-snipe must be 0..duration")
	}
	if shipWindow == 0 {
		shipWindow = DefaultShipWindow
	} else if shipWindow < 10 {
		panic("CreateLot: ship window must be 0 (default) or >= 10 blocks")
	}
	if receiptWindow == 0 {
		receiptWindow = DefaultReceiptWindow
	} else if receiptWindow < 10 {
		panic("CreateLot: receipt window must be 0 (default) or >= 10 blocks")
	}
	if sellerLotCount[seller] >= MaxLotsPerSeller {
		panic("CreateLot: seller lot limit reached (50)")
	}

	now := runtime.ChainHeight()
	id := nextLotID
	nextLotID++
	lot := &Lot{
		ID:              id,
		Seller:          seller,
		Name:            name,
		Origin:          origin,
		Village:         village,
		AltitudeM:       altitudeM,
		Varietal:        varietal,
		Process:         process,
		WeightGrams:     weightGrams,
		CuppingScore:    cuppingScore,
		HarvestYear:     harvestYear,
		ReservePrice:    reservePrice,
		StartHeight:     now,
		EndHeight:       now + durationBlocks,
		DurationBlocks:  durationBlocks,
		AntiSnipeBlocks: antiSnipeBlocks,
		ShipWindow:      shipWindow,
		ReceiptWindow:   receiptWindow,
		Status:          StatusOpen,
	}
	lots[id] = lot
	sellerLotCount[seller]++
	chain.Emit("LotCreated",
		"lotID", strconv.FormatInt(id, 10),
		"seller", seller.String(),
		"name", name,
		"reserve", strconv.FormatInt(reservePrice, 10),
		"endHeight", strconv.FormatInt(lot.EndHeight, 10),
	)
	return id
}

// Bid places a bid on an open lot. The bid amount is the ugnot sent with
// the call (-send <amount>ugnot); there is no separate amount parameter.
//
// Only direct user calls (maketx call) are accepted: unsafe.OriginSend()
// describes a real receipt at this realm only when the caller is a pure
// EOA. The IsUserCall guard + exact-amount check go together — see
// docs/resources/effective-gno.md "Verifying inbound Coin payments".
// The previous high bidder's escrowed bid becomes pull-claimable in full
// immediately (no fee). A bid landing within AntiSnipeBlocks of the end
// extends EndHeight, capped so total extension never exceeds the
// original duration.
func Bid(cur realm, lotID int64) {
	if !cur.Previous().IsUserCall() {
		panic("Bid: only direct user calls (maketx call) accepted")
	}
	lot := mustLot(lotID)
	if lot.Status != StatusOpen {
		panic("Bid: lot is not open")
	}
	now := runtime.ChainHeight()
	if now >= lot.EndHeight {
		panic("Bid: bidding has ended")
	}
	caller := cur.Previous().Address()
	if caller == lot.Seller {
		panic("Bid: seller cannot bid on own lot")
	}
	// Exact-amount rule: exactly one coin, ugnot, equal to the bid.
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != DenomUGNOT {
		panic("Bid: send exactly one coin type (ugnot)")
	}
	amount := sent[0].Amount
	minBid := minNextBid(lot)
	if amount < minBid {
		panic(ufmt.Sprintf("Bid: minimum next bid is %d ugnot", minBid))
	}

	// Previous high bid becomes pull-claimable in full, immediately.
	if lot.HighBid > 0 {
		claimable[lot.HighBidder] += lot.HighBid
	}
	lot.HighBid = amount
	lot.HighBidder = caller
	lot.BidCount++

	// Anti-snipe: extend the end, capped at double the original length.
	if lot.AntiSnipeBlocks > 0 && lot.EndHeight-now <= lot.AntiSnipeBlocks {
		newEnd := now + lot.AntiSnipeBlocks
		maxEnd := lot.StartHeight + 2*lot.DurationBlocks
		if newEnd > maxEnd {
			newEnd = maxEnd
		}
		if newEnd > lot.EndHeight {
			lot.EndHeight = newEnd
		}
	}
	chain.Emit("Bid",
		"lotID", strconv.FormatInt(lotID, 10),
		"bidder", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"endHeight", strconv.FormatInt(lot.EndHeight, 10),
	)
}

// CancelLot cancels a lot. Seller only, only while open AND no bid has
// been placed yet — once any bid stands, the lot can only run to close.
func CancelLot(cur realm, lotID int64) {
	lot := mustLot(lotID)
	caller := cur.Previous().Address()
	if caller != lot.Seller {
		panic("CancelLot: only the seller")
	}
	if lot.Status != StatusOpen {
		panic("CancelLot: lot is not open")
	}
	if lot.BidCount != 0 {
		panic("CancelLot: cannot cancel after the first bid")
	}
	lot.Status = StatusCancelled
	chain.Emit("LotCancelled",
		"lotID", strconv.FormatInt(lotID, 10),
		"seller", caller.String(),
	)
}

// CloseLot closes bidding on a lot. Anyone may call it once EndHeight
// has passed — no terminal state depends on a party acting. No bids, or
// high bid below reserve, closes with no winner and the standing bid (if
// any) becomes claimable. Otherwise the winner is set, the payment stays
// escrowed, and the ship deadline starts.
func CloseLot(cur realm, lotID int64) {
	lot := mustLot(lotID)
	if lot.Status != StatusOpen {
		panic("CloseLot: lot is not open")
	}
	now := runtime.ChainHeight()
	if now < lot.EndHeight {
		panic("CloseLot: bidding has not ended")
	}
	if lot.BidCount == 0 || lot.HighBid < lot.ReservePrice {
		if lot.HighBid > 0 {
			claimable[lot.HighBidder] += lot.HighBid
		}
		lot.Status = StatusClosed
		chain.Emit("LotClosed",
			"lotID", strconv.FormatInt(lotID, 10),
			"winner", "",
			"reason", "no winner",
		)
		return
	}
	lot.Winner = lot.HighBidder
	lot.Status = StatusAwaitingShipment
	lot.ShipDeadline = now + lot.ShipWindow
	chain.Emit("LotClosed",
		"lotID", strconv.FormatInt(lotID, 10),
		"winner", lot.Winner.String(),
		"amount", strconv.FormatInt(lot.HighBid, 10),
		"shipDeadline", strconv.FormatInt(lot.ShipDeadline, 10),
	)
}

// MarkShipped records that the seller has shipped the lot. Seller only,
// only in awaitingShipment and before the ship deadline. Stores the
// resi / courier note and starts the receipt deadline.
func MarkShipped(cur realm, lotID int64, trackingNote string) {
	lot := mustLot(lotID)
	caller := cur.Previous().Address()
	if caller != lot.Seller {
		panic("MarkShipped: only the seller")
	}
	if lot.Status != StatusAwaitingShipment {
		panic("MarkShipped: lot is not awaiting shipment")
	}
	now := runtime.ChainHeight()
	if now > lot.ShipDeadline {
		panic("MarkShipped: ship deadline passed")
	}
	if len(trackingNote) > MaxNoteLen {
		panic("MarkShipped: tracking note too long (max 200 chars)")
	}
	lot.TrackingNote = trackingNote
	lot.Status = StatusAwaitingReceipt
	lot.ReceiptDeadline = now + lot.ReceiptWindow
	chain.Emit("LotShipped",
		"lotID", strconv.FormatInt(lotID, 10),
		"seller", caller.String(),
		"trackingNote", trackingNote,
		"receiptDeadline", strconv.FormatInt(lot.ReceiptDeadline, 10),
	)
}

// ConfirmReceipt confirms the buyer received the beans. Winner only,
// only in awaitingReceipt. Releases the winner's payment to the
// seller's claimable balance and settles the lot.
func ConfirmReceipt(cur realm, lotID int64) {
	lot := mustLot(lotID)
	caller := cur.Previous().Address()
	if caller != lot.Winner {
		panic("ConfirmReceipt: only the winner")
	}
	if lot.Status != StatusAwaitingReceipt {
		panic("ConfirmReceipt: lot is not awaiting receipt")
	}
	claimable[lot.Seller] += lot.HighBid
	lot.Status = StatusSettled
	sellerSettled[lot.Seller]++
	chain.Emit("LotSettled",
		"lotID", strconv.FormatInt(lotID, 10),
		"winner", caller.String(),
		"amount", strconv.FormatInt(lot.HighBid, 10),
	)
}

// ClaimRefund refunds the winner in full when the seller never shipped.
// Winner only, only in awaitingShipment AND after the ship deadline.
func ClaimRefund(cur realm, lotID int64) {
	lot := mustLot(lotID)
	caller := cur.Previous().Address()
	if caller != lot.Winner {
		panic("ClaimRefund: only the winner")
	}
	if lot.Status != StatusAwaitingShipment {
		panic("ClaimRefund: lot is not awaiting shipment")
	}
	now := runtime.ChainHeight()
	if now <= lot.ShipDeadline {
		panic("ClaimRefund: ship deadline has not passed")
	}
	claimable[lot.Winner] += lot.HighBid
	lot.Status = StatusRefunded
	sellerRefunded[lot.Seller]++
	chain.Emit("LotRefunded",
		"lotID", strconv.FormatInt(lotID, 10),
		"winner", caller.String(),
		"amount", strconv.FormatInt(lot.HighBid, 10),
		"reason", "seller never shipped",
	)
}

// ClaimProceeds is the auto-release path: the seller pulls the escrowed
// payment when the buyer never confirmed receipt. Seller only, only in
// awaitingReceipt AND after the receipt deadline.
func ClaimProceeds(cur realm, lotID int64) {
	lot := mustLot(lotID)
	caller := cur.Previous().Address()
	if caller != lot.Seller {
		panic("ClaimProceeds: only the seller")
	}
	if lot.Status != StatusAwaitingReceipt {
		panic("ClaimProceeds: lot is not awaiting receipt")
	}
	now := runtime.ChainHeight()
	if now <= lot.ReceiptDeadline {
		panic("ClaimProceeds: receipt deadline has not passed")
	}
	claimable[lot.Seller] += lot.HighBid
	lot.Status = StatusSettled
	sellerSettled[lot.Seller]++
	chain.Emit("LotSettled",
		"lotID", strconv.FormatInt(lotID, 10),
		"winner", lot.Winner.String(),
		"amount", strconv.FormatInt(lot.HighBid, 10),
		"reason", "receipt timeout",
	)
}

// Claim sends amount ugnot of the caller's claimable balance (outbid
// refunds, seller proceeds, winner refunds) to the caller.
func Claim(cur realm, amount int64) {
	caller := cur.Previous().Address()
	if amount <= 0 {
		panic("Claim: amount must be positive")
	}
	if amount > claimable[caller] {
		panic("Claim: amount exceeds claimable balance")
	}
	claimable[caller] -= amount
	pay(cur, caller, amount)
}

// ClaimAll sends the caller's entire claimable balance to the caller.
func ClaimAll(cur realm) {
	caller := cur.Previous().Address()
	amount := claimable[caller]
	if amount <= 0 {
		panic("ClaimAll: nothing claimable")
	}
	claimable[caller] = 0
	pay(cur, caller, amount)
}

// GetLot returns a human-readable summary of one lot.
func GetLot(cur realm, lotID int64) string {
	return lotSummary(mustLot(lotID))
}

// ListLots returns a summary of all lots, open lots first, capped at 20.
func ListLots(cur realm) string {
	out := ufmt.Sprintf("Daftar lot (%d):\n", len(lots))
	shown := 0
	// Pass 1: open lots, in creation order.
	for id := int64(1); id < nextLotID && shown < 20; id++ {
		lot, ok := lots[id]
		if !ok || lot.Status != StatusOpen {
			continue
		}
		out += lotLine(lot) + "\n"
		shown++
	}
	// Pass 2: the rest, in creation order.
	for id := int64(1); id < nextLotID && shown < 20; id++ {
		lot, ok := lots[id]
		if !ok || lot.Status == StatusOpen {
			continue
		}
		out += lotLine(lot) + "\n"
		shown++
	}
	return out
}

// LotsBySeller returns a seller's lots — the "etalase" view — with the
// seller's settled / refunded delivery record.
func LotsBySeller(cur realm, seller address) string {
	out := ufmt.Sprintf("Etalase %s — terkirim: %d, gagal kirim: %d\n",
		seller.String(), sellerSettled[seller], sellerRefunded[seller])
	for id := int64(1); id < nextLotID; id++ {
		lot, ok := lots[id]
		if !ok || lot.Seller != seller {
			continue
		}
		out += lotLine(lot) + "\n"
	}
	return out
}

// ClaimableOf returns an address's claimable balance (ugnot).
func ClaimableOf(cur realm, a address) int64 {
	return claimable[a]
}

// MinNextBid returns the smallest acceptable next bid for a lot right now.
func MinNextBid(cur realm, lotID int64) int64 {
	return minNextBid(mustLot(lotID))
}

// --- internal helpers (not exported) ---

// mustLot returns the lot or panics.
func mustLot(lotID int64) *Lot {
	lot, ok := lots[lotID]
	if !ok || lot == nil {
		panic("unknown lot")
	}
	return lot
}

// minNextBid computes the smallest acceptable next bid: max(reserve,
// MinBid) for the first bid, else high bid + 5%.
func minNextBid(lot *Lot) int64 {
	if lot.BidCount == 0 {
		if lot.ReservePrice > MinBid {
			return lot.ReservePrice
		}
		return MinBid
	}
	return lot.HighBid + lot.HighBid*MinIncrementBps/10000
}

// lockedTotal returns the ugnot currently locked as standing bids.
// A bid is locked while its lot is open, awaiting shipment, or awaiting
// receipt. Terminal lots (closed / settled / refunded / cancelled) lock
// nothing — their funds have moved to claimable balances.
func lockedTotal() int64 {
	var total int64
	for _, lot := range lots {
		if lot.Status == StatusOpen || lot.Status == StatusAwaitingShipment || lot.Status == StatusAwaitingReceipt {
			total += lot.HighBid
		}
	}
	return total
}

// claimableTotal returns the sum of all claimable balances.
func claimableTotal() int64 {
	var total int64
	for _, amount := range claimable {
		total += amount
	}
	return total
}

// pay sends amount ugnot from this realm to `to`.
// BankerTypeRealmSend only ever spends this realm's own balance.
func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: DenomUGNOT, Amount: amount}})
}

// lotSummary renders one lot as a multi-line human-readable summary.
func lotSummary(lot *Lot) string {
	now := runtime.ChainHeight()
	blocksLeft := lot.EndHeight - now
	if lot.Status != StatusOpen || blocksLeft < 0 {
		blocksLeft = 0
	}
	winner := "-"
	if lot.Winner != zeroAddress {
		winner = lot.Winner.String()
	}
	highBidder := "-"
	if lot.HighBidder != zeroAddress {
		highBidder = lot.HighBidder.String()
	}
	tracking := "-"
	if lot.TrackingNote != "" {
		tracking = lot.TrackingNote
	}
	return ufmt.Sprintf(
		"Lot #%d — %s\n"+
			"Asal: %s (Desa %s, %d mdpl)\n"+
			"Varietas: %s | Proses: %s | Berat: %d g\n"+
			"Cupping: %d | Panen: %d\n"+
			"Penjual: %s\n"+
			"Status: %s\n"+
			"Reserve: %d ugnot\n"+
			"Tawaran tertinggi: %d ugnot oleh %s (%d bid)\n"+
			"Pemenang: %s\n"+
			"Berakhir di blok: %d (tersisa %d blok)\n"+
			"Batas kirim: %d | Batas konfirmasi: %d\n"+
			"Resi: %s",
		lot.ID, lot.Name,
		lot.Origin, lot.Village, lot.AltitudeM,
		lot.Varietal, lot.Process, lot.WeightGrams,
		lot.CuppingScore, lot.HarvestYear,
		lot.Seller.String(),
		string(lot.Status),
		lot.ReservePrice,
		lot.HighBid, highBidder, lot.BidCount,
		winner,
		lot.EndHeight, blocksLeft,
		lot.ShipDeadline, lot.ReceiptDeadline,
		tracking,
	)
}

// lotLine renders one lot as a single summary line.
func lotLine(lot *Lot) string {
	return ufmt.Sprintf("#%d %s — %s — tawaran tertinggi %d ugnot (%d bid) — berakhir blok %d",
		lot.ID, lot.Name, string(lot.Status), lot.HighBid, lot.BidCount, lot.EndHeight)
}
