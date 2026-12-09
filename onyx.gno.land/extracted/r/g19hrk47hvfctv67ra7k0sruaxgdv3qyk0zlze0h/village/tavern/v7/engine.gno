package tavern

// engine.gno holds all game rules as plain (non-crossing) functions.
// They take the caller, the coins sent and the block height as arguments
// and return the payouts to make, so they can be unit-tested directly.
// deeds.gno wraps them in the public, crossing entry points.

import (
	"errors"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	Size     = 12          // the board is Size x Size plots
	NumPlots = Size * Size // 144
	Denom    = "ugnot"

	MinPrice int64 = 1_000_000       // 1 GNOT: also the fee to claim an empty plot
	MaxPrice int64 = 100_000_000_000 // 100,000 GNOT

	// Harberger tax: TaxBps of your self-assessed price per PeriodBlocks.
	// 200 bps = 2% per period. Onyx makes a block every ~3.7s, so 23,400 blocks is about a day.
	TaxBps       int64 = 200
	PeriodBlocks int64 = 23_400

	// A new deed must arrive with at least this many periods of tax prepaid.
	MinDepositPeriods int64 = 1

	// Care earns more, a little at a time. Every lot holds BaseShares of the
	// dividend pool, plus one more for each tend in the last period, up to
	// FullCareTends: a lot tended that often holds MaxShares, twice an
	// untended one. Tax is split by shares, so no coins are created: tending
	// only moves dividends from neglected lots to cared-for ones. Tends past
	// FullCareTends grow the crop but earn nothing extra.
	BaseShares    int64 = 100
	FullCareTends int64 = 100
	MaxShares     int64 = BaseShares + FullCareTends

	// A tend counts toward care only if it comes at least CareGapBlocks after
	// the lot's last counted tend (about 74 s on Onyx). Tapping faster still
	// grows the crop and the tend count, but a burst cannot buy a double
	// share: full care takes 100 tends spread over two hours or more.
	CareGapBlocks int64 = 20

	MaxLabelLen  = 24
	MaxHolders   = 50 // different lot holders a world can seat
	MaxActivity  = 20
	DefaultEmoji = "🏠"
)

// Palette is the fixed set of emoji an owner can put on a plot.
// A whitelist keeps the on-chain page free of markdown injection.
var Palette = []string{
	"🏠", "🍺", "🍷", "🧀", "🍄", "🐉", "🗡", "🛡",
	"🏰", "🌲", "🔥", "💎", "🎲", "🎻", "👑", "🐸",
	"🦉", "🌙", "⭐", "🍀", "🪙", "🌻", "🐺", "🧙",
}

type Plot struct {
	Owner       address
	Price       int64 // self-assessed price; anyone may buy at this price
	Deposit     int64 // prepaid tax escrow
	LastHeight  int64 // tax is settled up to this block
	TaxRem      int64 // tax accrued below one ugnot, in 1/PeriodBlocks ugnot
	DivSnapshot int64 // accPerPlot when dividends were last credited
	CareSnap    int64 // accPerCare when dividends were last credited
	PaidFor     int64 // what the current owner paid
	TaxPaid     int64 // tax paid by the current owner
	Acquired    int64 // block height when acquired
	Sales       int   // how many times this plot changed hands
	Emoji       string
	Label       string
	Tends       int   // times the current owner tended this plot
	LastTend    int64 // block height of the last tend (0 = never)
	Shares      int64 // its shares of the dividend pool at the last distribution
	TendDay     int64 // the period (height / PeriodBlocks) TendCur counts
	TendCur     int64 // tends in period TendDay
	TendPrev    int64 // tends in the period before it
	LastCare    int64 // block height of the last tend that counted toward care
}

type transfer struct {
	to     address
	amount int64
}

// World is one village: its own 144 lots, tax pool, leaderboard and activity.
// A world seats at most MaxHolders different lot holders; when every world is
// full, the next newcomer opens a new one.
type World struct {
	plots       []*Plot
	owned       int       // number of plots with an owner
	accPerPlot  int64     // cumulative dividend per lot, for its BaseShares
	accPerCare  int64     // cumulative dividend per care share (a lot's shares above BaseShares)
	shares      int64     // total shares of every owned plot
	dust        int64     // undistributed remainder, carried to the next distribution
	earned      *avl.Tree // address -> lifetime earnings here (dividends + sale profit)
	totalTax    int64
	totalFees   int64
	totalVolume int64
	totalSales  int
	totalTends  int
	txCount     int // successful calls to any public action in this world
	activity    []string
	holders     int       // different addresses holding at least one lot here
	lotsOf      *avl.Tree // address -> lots held here
	settledAt   int64     // tax is settled and paid out up to this block
}

func newWorld() *World {
	return &World{plots: make([]*Plot, NumPlots), earned: avl.NewTree(), lotsOf: avl.NewTree()}
}

var (
	worlds   []*World
	seats    *avl.Tree // address -> index of the world where it holds lots
	balances *avl.Tree // address -> dividends credited, claimable in any world
	tendsBy  *avl.Tree // address -> lifetime tends
	// wd is the world the current call or render works on. Every entry point
	// sets it with enter() before touching game state.
	wd *World
)

func init() {
	resetState()
}

func resetState() {
	worlds = []*World{newWorld()}
	seats = avl.NewTree()
	balances = avl.NewTree()
	tendsBy = avl.NewTree()
	wd = worlds[0]
}

// enter selects world w for the rest of this call. The index one past the last
// world opens a new world, but only when every existing world is full.
func enter(w int) error {
	if w < 0 || w > len(worlds) {
		return errors.New(ufmt.Sprintf("there is no world %d", w+1))
	}
	if w == len(worlds) {
		if openWorld() != w {
			return errors.New(ufmt.Sprintf("world %d has free seats: play there first", openWorld()+1))
		}
		worlds = append(worlds, newWorld())
	}
	wd = worlds[w]
	return nil
}

// view selects world w for reading, without ever creating one.
func view(w int) bool {
	if w < 0 || w >= len(worlds) {
		return false
	}
	wd = worlds[w]
	return true
}

// openWorld is where a newcomer is seated: the first world with a free seat,
// or the index of the next world if all are full.
func openWorld() int {
	for i, x := range worlds {
		if x.holders < MaxHolders {
			return i
		}
	}
	return len(worlds)
}

// seatOf is the world addr holds lots in, or -1.
func seatOf(addr address) int {
	if v := seats.Get(addr.String()); v != nil {
		return v.(int)
	}
	return -1
}

// homeWorld is where addr plays: its seat, or where a newcomer would go.
func homeWorld(addr address) int {
	if s := seatOf(addr); s >= 0 {
		return s
	}
	return openWorld()
}

func worldIndex(x *World) int {
	for i, y := range worlds {
		if y == x {
			return i
		}
	}
	return -1
}

// gainLot and loseLot keep the holder count and the seat table in step with
// who holds what in the current world.
func gainLot(addr address) {
	n := countOf(wd.lotsOf, addr)
	wd.lotsOf.Set(addr.String(), n+1)
	if n == 0 {
		wd.holders++
		seats.Set(addr.String(), worldIndex(wd))
	}
}

func loseLot(addr address) {
	n := countOf(wd.lotsOf, addr)
	if n <= 1 {
		wd.lotsOf.Remove(addr.String())
		wd.holders--
		seats.Remove(addr.String())
		return
	}
	wd.lotsOf.Set(addr.String(), n-1)
}

// ---- helpers ----

func index(x, y int) (int, error) {
	if x < 0 || y < 0 || x >= Size || y >= Size {
		return 0, errors.New(ufmt.Sprintf("plot (%d,%d) is off the board", x, y))
	}
	return y*Size + x, nil
}

func checkPrice(p int64) error {
	if p < MinPrice || p > MaxPrice {
		return errors.New("price must be between " + fmtGnot(MinPrice) + " and " + fmtGnot(MaxPrice))
	}
	return nil
}

// PeriodTax is the tax owed per period at a given price.
func PeriodTax(price int64) int64 {
	return price * TaxBps / 10_000
}

// MinDeposit is the smallest deposit a new deed must carry.
func MinDeposit(price int64) int64 {
	return PeriodTax(price) * MinDepositPeriods
}

// owedTax is the tax accrued on p between its last settlement and height h,
// capped at the plot's deposit, and the fraction of a ugnot left over (in
// 1/PeriodBlocks ugnot), which the next settlement carries on. Carrying it
// means settling often costs exactly as much as settling rarely.
func owedTax(p *Plot, h int64) (int64, int64) {
	blocks := h - p.LastHeight
	if blocks <= 0 {
		return 0, p.TaxRem
	}
	pt := PeriodTax(p.Price)
	if pt <= 0 {
		return 0, p.TaxRem
	}
	// If the deposit is surely exhausted, take all of it.
	if blocks/PeriodBlocks >= p.Deposit/pt+1 {
		return p.Deposit, 0
	}
	// Whole periods, then the part period with the carried remainder: no
	// product here can overflow.
	part := pt*(blocks%PeriodBlocks) + p.TaxRem
	tax := pt*(blocks/PeriodBlocks) + part/PeriodBlocks
	if tax >= p.Deposit {
		return p.Deposit, 0
	}
	return tax, part % PeriodBlocks
}

// blocksLeft estimates how many blocks the deposit covers at the current price.
func blocksLeft(p *Plot) int64 {
	pt := PeriodTax(p.Price)
	if pt <= 0 {
		return 0
	}
	return p.Deposit * PeriodBlocks / pt
}

func addTo(t *avl.Tree, addr address, amt int64) {
	if amt == 0 {
		return
	}
	cur := getFrom(t, addr)
	t.Set(addr.String(), cur+amt)
}

func getFrom(t *avl.Tree, addr address) int64 {
	v := t.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func logf(format string, args ...any) {
	line := ufmt.Sprintf(format, args...)
	wd.activity = append([]string{line}, wd.activity...)
	if len(wd.activity) > MaxActivity {
		wd.activity = wd.activity[:MaxActivity]
	}
}

// ---- dividend accounting ----

// sharesAt is how many shares of the pool p holds at height h.
func sharesAt(p *Plot, h int64) int64 {
	r := recentTends(p, h)
	if r > FullCareTends {
		r = FullCareTends
	}
	return BaseShares + r
}

// recentTends estimates p's tends over the last period at height h. It keeps
// two counts, this period's and the one before, and weighs the earlier one by
// how much of it still lies within the last period, so care fades smoothly
// over a day instead of vanishing at once.
func recentTends(p *Plot, h int64) int64 {
	day := h / PeriodBlocks
	var cur, prev int64
	switch p.TendDay {
	case day:
		cur, prev = p.TendCur, p.TendPrev
	case day - 1:
		prev = p.TendCur
	default:
		return 0
	}
	return cur + prev*(PeriodBlocks-h%PeriodBlocks)/PeriodBlocks
}

// countTend records one tend at height h in p's period counts.
func countTend(p *Plot, h int64) {
	day := h / PeriodBlocks
	switch p.TendDay {
	case day:
	case day - 1:
		p.TendPrev, p.TendCur = p.TendCur, 0
	default:
		p.TendPrev, p.TendCur = 0, 0
	}
	p.TendDay = day
	p.TendCur++
}

// tendedAt reports whether p was tended within the last period before h.
func tendedAt(p *Plot, h int64) bool {
	return p.LastTend > 0 && h-p.LastTend <= PeriodBlocks
}

// careOf is the care shares p holds: its shares above BaseShares.
func careOf(p *Plot) int64 {
	return p.Shares - BaseShares
}

// unclaimedIn is what plot p of world w has earned since it was last credited.
func unclaimedIn(w *World, p *Plot) int64 {
	return (w.accPerPlot - p.DivSnapshot) + (w.accPerCare-p.CareSnap)*careOf(p)
}

// refreshShares brings every owned plot's shares up to date at height h.
// A plot whose shares change is credited first at its old shares. Dividends
// only move at a distribution, and this runs before each one, so every
// distribution is split by the shares each plot holds at that moment.
func refreshShares(h int64) {
	for _, p := range wd.plots {
		if p == nil {
			continue
		}
		if s := sharesAt(p, h); s != p.Shares {
			creditDividends(p)
			wd.shares += s - p.Shares
			p.Shares = s
		}
	}
}

// distribute splits amount (plus any carried dust) among owned plots by
// their shares at height h.
func distribute(amount, h int64) {
	refreshShares(h)
	total := amount + wd.dust
	if wd.owned == 0 {
		wd.dust = total
		return
	}
	// Two exact pools: the lots' base shares, paid per lot, and the care
	// shares above them, paid per care share. Each gets its part of total by
	// shares; the base pool's remainder goes to the care pool, and what is
	// left below one ugnot a share waits as dust. With no care at all this is
	// the harberger package's split exactly.
	owned := int64(wd.owned)
	care := wd.shares - BaseShares*owned
	base := total
	if care > 0 {
		base = total * (BaseShares * owned) / wd.shares
	}
	per := base / owned
	wd.accPerPlot += per
	rest := total - per*owned
	if care > 0 {
		pc := rest / care
		wd.accPerCare += pc
		rest -= pc * care
	}
	wd.dust = rest
}

// placePlot puts a new holder's plot on the board with its starting shares.
func placePlot(i int, p *Plot, h int64) {
	p.Shares = sharesAt(p, h)
	p.DivSnapshot = wd.accPerPlot
	p.CareSnap = wd.accPerCare
	wd.plots[i] = p
	wd.owned++
	wd.shares += p.Shares
}

// removePlot takes plot i off the board, crediting what it has earned.
func removePlot(i int) {
	p := wd.plots[i]
	creditDividends(p)
	wd.shares -= p.Shares
	wd.plots[i] = nil
	wd.owned--
}

// unclaimedOf is what plot p has earned since it was last credited.
func unclaimedOf(p *Plot) int64 {
	return unclaimedIn(wd, p)
}

// creditDividends moves a plot's unclaimed dividends to its owner's balance.
func creditDividends(p *Plot) {
	pending := unclaimedOf(p)
	if pending > 0 {
		addTo(balances, p.Owner, pending)
		addTo(wd.earned, p.Owner, pending)
	}
	p.DivSnapshot = wd.accPerPlot
	p.CareSnap = wd.accPerCare
}

// settleAll charges every owned plot its tax up to height h, forecloses plots
// whose deposit ran out, and distributes the tax to the remaining owners.
func settleAll(h int64) {
	var collected int64
	for i, p := range wd.plots {
		if p == nil {
			continue
		}
		tax, rem := owedTax(p, h)
		p.TaxRem = rem
		p.Deposit -= tax
		p.TaxPaid += tax
		if h > p.LastHeight {
			p.LastHeight = h
		}
		collected += tax
		if p.Deposit <= 0 {
			logf("🔨 (%d,%d) foreclosed from %s: deposit ran out", i%Size, i/Size, shortAddr(p.Owner))
			loseLot(p.Owner)
			removePlot(i)
		}
	}
	wd.totalTax += collected
	distribute(collected, h)
	if h > wd.settledAt {
		wd.settledAt = h
	}
}

func ownedPlot(caller address, i int) (*Plot, error) {
	p := wd.plots[i]
	if p == nil {
		return nil, errors.New("this plot has no owner")
	}
	if p.Owner != caller {
		return nil, errors.New("you do not own this plot")
	}
	return p, nil
}

// ---- actions ----

// buy claims an empty plot (for MinPrice, paid to all holders) or buys an owned
// plot at its owner's price. Whatever is sent above the cost becomes the deposit.
// maxCost is the most the buyer will pay: if the owner raised the price before
// this buy landed, it fails instead of taking the buyer's deposit.
func buy(caller address, x, y int, newPrice, maxCost, sent, h int64) ([]transfer, error) {
	i, err := index(x, y)
	if err != nil {
		return nil, err
	}
	if err := checkPrice(newPrice); err != nil {
		return nil, err
	}
	settleAll(h)

	p := wd.plots[i]
	cost := MinPrice
	if p != nil {
		if p.Owner == caller {
			return nil, errors.New("you already own this plot: use SetPrice to change its price")
		}
		cost = p.Price
	}
	if cost > maxCost {
		return nil, errors.New("the price is now " + fmtGnot(cost) + ", above your limit of " + fmtGnot(maxCost))
	}
	// One world at a time, and at most MaxHolders holders per world.
	if s := seatOf(caller); s >= 0 && worlds[s] != wd {
		return nil, errors.New(ufmt.Sprintf("your lots are in world %d: you hold lots in one world at a time", s+1))
	}
	if countOf(wd.lotsOf, caller) == 0 && wd.holders >= MaxHolders {
		sellerLeaves := p != nil && countOf(wd.lotsOf, p.Owner) == 1
		if !sellerLeaves {
			return nil, errors.New(ufmt.Sprintf("this world is full (%d holders): newcomers play in world %d", MaxHolders, openWorld()+1))
		}
	}
	need := cost + MinDeposit(newPrice)
	if sent < need {
		return nil, errors.New("send at least " + fmtGnot(need) + " (cost " + fmtGnot(cost) +
			" + deposit " + fmtGnot(MinDeposit(newPrice)) + ")")
	}

	var out []transfer
	sales := 0
	if p == nil {
		// Land fee goes to everyone already holding a plot.
		distribute(cost, h)
		wd.totalFees += cost
		logf("🌱 %s claimed (%d,%d) and priced it at %s", shortAddr(caller), x, y, fmtGnot(newPrice))
	} else {
		out = append(out, transfer{p.Owner, cost + p.Deposit})
		if profit := cost - p.PaidFor; profit > 0 {
			addTo(wd.earned, p.Owner, profit)
		}
		sales = p.Sales + 1
		wd.totalSales++
		loseLot(p.Owner)
		removePlot(i)
		logf("💰 %s bought (%d,%d) from %s for %s", shortAddr(caller), x, y, shortAddr(p.Owner), fmtGnot(cost))
	}
	wd.totalVolume += cost
	gainLot(caller)

	placePlot(i, &Plot{
		Owner:      caller,
		Price:      newPrice,
		Deposit:    sent - cost,
		LastHeight: h,
		PaidFor:    cost,
		Acquired:   h,
		Sales:      sales,
		Emoji:      DefaultEmoji,
	}, h)
	return out, nil
}

func setPrice(caller address, x, y int, newPrice, h int64) error {
	i, err := index(x, y)
	if err != nil {
		return err
	}
	if err := checkPrice(newPrice); err != nil {
		return err
	}
	settleAll(h)
	p, err := ownedPlot(caller, i)
	if err != nil {
		return err
	}
	old := p.Price
	p.Price = newPrice
	logf("🏷 %s repriced (%d,%d): %s → %s", shortAddr(caller), x, y, fmtGnot(old), fmtGnot(newPrice))
	return nil
}

func topUp(caller address, x, y int, sent, h int64) error {
	i, err := index(x, y)
	if err != nil {
		return err
	}
	if sent <= 0 {
		return errors.New("send some ugnot to add to the deposit")
	}
	settleAll(h)
	p, err := ownedPlot(caller, i)
	if err != nil {
		return err
	}
	p.Deposit += sent
	return nil
}

func withdraw(caller address, x, y int, amount, h int64) ([]transfer, error) {
	i, err := index(x, y)
	if err != nil {
		return nil, err
	}
	settleAll(h)
	p, err := ownedPlot(caller, i)
	if err != nil {
		return nil, err
	}
	if amount <= 0 || amount >= p.Deposit {
		return nil, errors.New("amount must be above 0 and below your deposit of " + fmtGnot(p.Deposit) +
			" (use Abandon to take it all and give up the plot)")
	}
	p.Deposit -= amount
	return []transfer{{caller, amount}}, nil
}

func abandon(caller address, x, y int, h int64) ([]transfer, error) {
	i, err := index(x, y)
	if err != nil {
		return nil, err
	}
	settleAll(h)
	p, err := ownedPlot(caller, i)
	if err != nil {
		return nil, err
	}
	refund := p.Deposit
	loseLot(caller)
	removePlot(i)
	logf("🚪 %s abandoned (%d,%d)", shortAddr(caller), x, y)
	if refund <= 0 {
		return nil, nil
	}
	return []transfer{{caller, refund}}, nil
}

func decorate(caller address, x, y int, emoji, label string, h int64) error {
	i, err := index(x, y)
	if err != nil {
		return err
	}
	if !validEmoji(emoji) {
		return errors.New("emoji must be one of: " + strings.Join(Palette, " "))
	}
	settleAll(h)
	p, err := ownedPlot(caller, i)
	if err != nil {
		return err
	}
	p.Emoji = emoji
	p.Label = sanitizeLabel(label)
	return nil
}

// tend is the fast action: the owner works their plot, which grows it and,
// if CareGapBlocks have passed since its last counted tend, adds a share of
// the dividend pool, up to FullCareTends (the shares update at the next
// distribution). It moves no coins of its own.
//
// The first tend in a block settles the tax owed so far and pays it out at
// the shares every lot held while it built up. Without that, tax waits until
// the next payout and is split by the shares held then, so a burst of tends
// just before a payout would take a double share of a whole quiet stretch.
// Later tends in the same block skip the settle, so tapping stays cheap.
func tend(caller address, x, y int, h int64) error {
	i, err := index(x, y)
	if err != nil {
		return err
	}
	if _, err := ownedPlot(caller, i); err != nil {
		return err
	}
	if wd.settledAt < h {
		settleAll(h)
	}
	// settling may have foreclosed the lot
	p, err := ownedPlot(caller, i)
	if err != nil {
		return err
	}
	p.Tends++
	p.LastTend = h
	if p.LastCare == 0 || h-p.LastCare >= CareGapBlocks {
		countTend(p, h)
		p.LastCare = h
	}
	wd.totalTends++
	addCount(tendsBy, caller, 1)
	return nil
}

func addCount(t *avl.Tree, addr address, n int) {
	cur := 0
	if v := t.Get(addr.String()); v != nil {
		cur = v.(int)
	}
	t.Set(addr.String(), cur+n)
}

func countOf(t *avl.Tree, addr address) int {
	if v := t.Get(addr.String()); v != nil {
		return v.(int)
	}
	return 0
}

// claim pays out every dividend the caller has earned. Dividends from lots
// already lost were credited when they were lost; the rest come from the
// caller's current world.
func claim(caller address, h int64) ([]transfer, error) {
	if s := seatOf(caller); s >= 0 {
		wd = worlds[s]
		settleAll(h)
		for _, p := range wd.plots {
			if p != nil && p.Owner == caller {
				creditDividends(p)
			}
		}
	}
	amt := getFrom(balances, caller)
	if amt <= 0 {
		return nil, errors.New("nothing to claim yet")
	}
	balances.Set(caller.String(), int64(0))
	return []transfer{{caller, amt}}, nil
}

// pendingFor estimates what caller could claim right now, without changing state.
// It ignores tax not yet settled, so the real amount after the next action may
// be slightly higher.
func pendingFor(addr address) int64 {
	total := getFrom(balances, addr)
	s := seatOf(addr)
	if s < 0 {
		return total
	}
	for _, p := range worlds[s].plots {
		if p != nil && p.Owner == addr {
			total += unclaimedIn(worlds[s], p)
		}
	}
	return total
}

// ---- text helpers ----

func validEmoji(e string) bool {
	for _, p := range Palette {
		if p == e {
			return true
		}
	}
	return false
}

func sanitizeLabel(s string) string {
	out := ""
	n := 0
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == ' ' || r == '-' || r == '.' || r == '!' || r == '?' || r == '\''
		if !ok {
			continue
		}
		out += string(r)
		n++
		if n >= MaxLabelLen {
			break
		}
	}
	return strings.TrimSpace(out)
}

func fmtGnot(ugnot int64) string {
	neg := ""
	if ugnot < 0 {
		neg = "-"
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return ufmt.Sprintf("%s%d GNOT", neg, whole)
	}
	fs := ufmt.Sprintf("%d", frac)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	fs = strings.TrimRight(fs, "0")
	return ufmt.Sprintf("%s%d.%s GNOT", neg, whole, fs)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}
