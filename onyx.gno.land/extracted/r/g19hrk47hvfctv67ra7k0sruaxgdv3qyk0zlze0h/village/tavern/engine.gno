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

	MaxLabelLen  = 24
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
	DivSnapshot int64 // accPerPlot when dividends were last credited
	PaidFor     int64 // what the current owner paid
	TaxPaid     int64 // tax paid by the current owner
	Acquired    int64 // block height when acquired
	Sales       int   // how many times this plot changed hands
	Emoji       string
	Label       string
	Tends       int   // times the current owner tended this plot
	LastTend    int64 // block height of the last tend (0 = never)
}

type transfer struct {
	to     address
	amount int64
}

var (
	plots       []*Plot
	owned       int   // number of plots with an owner
	accPerPlot  int64 // cumulative dividend paid per owned plot
	dust        int64 // undistributed remainder, carried to the next distribution
	balances    *avl.Tree
	earned      *avl.Tree // address -> lifetime earnings (dividends + sale profit)
	totalTax    int64
	totalFees   int64
	totalVolume int64
	totalSales  int
	totalTends  int
	txCount     int       // successful calls to any public action
	tendsBy     *avl.Tree // address -> lifetime tends
	activity    []string
)

func init() {
	resetState()
}

func resetState() {
	plots = make([]*Plot, NumPlots)
	owned = 0
	accPerPlot = 0
	dust = 0
	balances = avl.NewTree()
	earned = avl.NewTree()
	totalTax = 0
	totalFees = 0
	totalVolume = 0
	totalSales = 0
	totalTends = 0
	txCount = 0
	tendsBy = avl.NewTree()
	activity = nil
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
// capped at the plot's deposit.
func owedTax(p *Plot, h int64) int64 {
	blocks := h - p.LastHeight
	if blocks <= 0 {
		return 0
	}
	pt := PeriodTax(p.Price)
	if pt <= 0 {
		return 0
	}
	// Guard against overflow: if the deposit is surely exhausted, take all of it.
	if blocks/PeriodBlocks >= p.Deposit/pt+1 {
		return p.Deposit
	}
	tax := pt * blocks / PeriodBlocks
	if tax > p.Deposit {
		tax = p.Deposit
	}
	return tax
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
	activity = append([]string{line}, activity...)
	if len(activity) > MaxActivity {
		activity = activity[:MaxActivity]
	}
}

// ---- dividend accounting ----

// distribute shares amount (plus any carried dust) equally among owned plots.
func distribute(amount int64) {
	total := amount + dust
	if owned == 0 {
		dust = total
		return
	}
	share := total / int64(owned)
	accPerPlot += share
	dust = total - share*int64(owned)
}

// creditDividends moves a plot's unclaimed dividends to its owner's balance.
func creditDividends(p *Plot) {
	pending := accPerPlot - p.DivSnapshot
	if pending > 0 {
		addTo(balances, p.Owner, pending)
		addTo(earned, p.Owner, pending)
	}
	p.DivSnapshot = accPerPlot
}

// settleAll charges every owned plot its tax up to height h, forecloses plots
// whose deposit ran out, and distributes the tax to the remaining owners.
func settleAll(h int64) {
	var collected int64
	for i, p := range plots {
		if p == nil {
			continue
		}
		tax := owedTax(p, h)
		p.Deposit -= tax
		p.TaxPaid += tax
		if h > p.LastHeight {
			p.LastHeight = h
		}
		collected += tax
		if p.Deposit <= 0 {
			creditDividends(p)
			logf("🔨 (%d,%d) foreclosed from %s: deposit ran out", i%Size, i/Size, shortAddr(p.Owner))
			plots[i] = nil
			owned--
		}
	}
	totalTax += collected
	distribute(collected)
}

func ownedPlot(caller address, i int) (*Plot, error) {
	p := plots[i]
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
func buy(caller address, x, y int, newPrice, sent, h int64) ([]transfer, error) {
	i, err := index(x, y)
	if err != nil {
		return nil, err
	}
	if err := checkPrice(newPrice); err != nil {
		return nil, err
	}
	settleAll(h)

	p := plots[i]
	cost := MinPrice
	if p != nil {
		if p.Owner == caller {
			return nil, errors.New("you already own this plot: use SetPrice to change its price")
		}
		cost = p.Price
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
		distribute(cost)
		totalFees += cost
		owned++
		logf("🌱 %s claimed (%d,%d) and priced it at %s", shortAddr(caller), x, y, fmtGnot(newPrice))
	} else {
		creditDividends(p)
		out = append(out, transfer{p.Owner, cost + p.Deposit})
		if profit := cost - p.PaidFor; profit > 0 {
			addTo(earned, p.Owner, profit)
		}
		sales = p.Sales + 1
		totalSales++
		logf("💰 %s bought (%d,%d) from %s for %s", shortAddr(caller), x, y, shortAddr(p.Owner), fmtGnot(cost))
	}
	totalVolume += cost

	plots[i] = &Plot{
		Owner:       caller,
		Price:       newPrice,
		Deposit:     sent - cost,
		LastHeight:  h,
		DivSnapshot: accPerPlot,
		PaidFor:     cost,
		Acquired:    h,
		Sales:       sales,
		Emoji:       DefaultEmoji,
	}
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
	creditDividends(p)
	refund := p.Deposit
	plots[i] = nil
	owned--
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

// tend is the fast action: the owner works their plot, which grows it.
// It moves no coins and does not settle tax, so it stays cheap to call often.
func tend(caller address, x, y int, h int64) error {
	i, err := index(x, y)
	if err != nil {
		return err
	}
	p, err := ownedPlot(caller, i)
	if err != nil {
		return err
	}
	p.Tends++
	p.LastTend = h
	totalTends++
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

// claim pays out every dividend the caller has earned.
func claim(caller address, h int64) ([]transfer, error) {
	settleAll(h)
	for _, p := range plots {
		if p != nil && p.Owner == caller {
			creditDividends(p)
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
	for _, p := range plots {
		if p != nil && p.Owner == addr {
			total += accPerPlot - p.DivSnapshot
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
