// Package harberger runs a market of lots held under a Harberger tax.
//
// Each lot's holder names its price and pays tax on that price, per period
// of blocks, from a deposit they prepay. Anyone may buy a held lot at its
// price at any time. The tax, and the fee for claiming an empty lot, are
// shared equally among the lots that are held, as dividends.
//
// A Market moves no coins itself. Each action takes the caller, the coins
// they sent and the block height, and returns the payouts the realm should
// make, so a realm decides how coins move and tests can run without a chain.
// Tax is settled lazily: each action first charges every lot up to the
// current block, and lots whose deposit runs out are foreclosed.
//
// Dividends use a running "dividend per lot" counter, so paying every
// holder is one addition rather than a loop over holders.
//
//	m := harberger.New(harberger.DefaultConfig(), 144)
//	out, err := m.Buy(caller, lot, newPrice, sent, height)
//	// pay each harberger.Transfer in out with the banker
//
// Owes reports everything the market is liable for; a realm holding the
// market's coins should always hold exactly that much. Tavern Deeds
// (gno.land/r/g19hrk47hvfctv67ra7k0sruaxgdv3qyk0zlze0h/village/tavern) is a
// game built on these rules.
package harberger

import (
	"errors"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Config sets a market's rules. Amounts are in the coin's smallest unit
// (ugnot for GNOT).
type Config struct {
	TaxBps            int64 // tax per period, in basis points of the price (200 = 2%)
	PeriodBlocks      int64 // blocks in one tax period
	MinPrice          int64 // lowest price a holder may name
	MaxPrice          int64 // highest price a holder may name; also guards the tax maths against overflow
	ClaimFee          int64 // cost of an empty lot, shared by the lots already held
	MinDepositPeriods int64 // periods of tax a new holder must prepay
}

// DefaultConfig is what Tavern Deeds uses: 2% a period of 23,400 blocks
// (about a day on the Onyx testnet), prices from 1 to 100,000 GNOT, a
// 1 GNOT claim fee and one period of tax prepaid.
func DefaultConfig() Config {
	return Config{
		TaxBps:            200,
		PeriodBlocks:      23_400,
		MinPrice:          1_000_000,
		MaxPrice:          100_000_000_000,
		ClaimFee:          1_000_000,
		MinDepositPeriods: 1,
	}
}

func (c Config) validate() error {
	switch {
	case c.TaxBps <= 0 || c.TaxBps > 10_000:
		return errors.New("harberger: TaxBps must be between 1 and 10000")
	case c.PeriodBlocks <= 0:
		return errors.New("harberger: PeriodBlocks must be positive")
	case c.MinPrice <= 0 || c.MaxPrice < c.MinPrice:
		return errors.New("harberger: need 0 < MinPrice <= MaxPrice")
	case c.MaxPrice > 1_000_000_000_000_000:
		return errors.New("harberger: MaxPrice is too large for the tax maths")
	case c.ClaimFee < 0 || c.MinDepositPeriods < 0:
		return errors.New("harberger: ClaimFee and MinDepositPeriods cannot be negative")
	}
	return nil
}

// Lot is one held lot. Read it with Market.Lot; change it only through the
// market's actions.
type Lot struct {
	Owner       address
	Price       int64 // the holder's price; anyone may buy at it
	Deposit     int64 // prepaid tax
	LastHeight  int64 // tax is settled up to this block
	TaxRem      int64 // tax accrued below one unit, in 1/PeriodBlocks units
	DivSnapshot int64 // dividend-per-lot counter when this lot's dividends were last credited
	PaidFor     int64 // what the holder paid for it
	TaxPaid     int64 // tax the holder has paid on it
	Acquired    int64 // block it changed to this holder
	Sales       int   // times it has changed hands by sale
}

// Transfer is a payout the realm should make.
type Transfer struct {
	To     address
	Amount int64
}

// Reason says why a lot changed hands.
type Reason int

const (
	Claimed    Reason = iota // an empty lot was claimed
	Bought                   // a held lot was bought at its price
	Abandoned                // the holder gave it up
	Foreclosed               // its deposit ran out
)

// Market is a set of lots under one set of rules.
type Market struct {
	cfg      Config
	lots     []*Lot
	held     int
	acc      int64     // cumulative dividend paid per held lot
	dust     int64     // undistributed remainder, carried to the next distribution
	balances *avl.Tree // address -> dividends credited and not yet claimed
	earned   *avl.Tree // address -> lifetime dividends and sale profit
	stats    Stats

	// OnChange, if set, is called whenever a lot changes holder: from is
	// empty for a claim, and to is empty when it is abandoned or foreclosed.
	// Use it to keep the realm's own records (holder counts, activity) in step.
	OnChange func(lot int, from, to address, why Reason)
}

// Stats are a market's running totals.
type Stats struct {
	TotalTax    int64 // tax collected
	TotalFees   int64 // claim fees collected
	TotalVolume int64 // coins paid for lots, fees and sales
	TotalSales  int   // lots bought from a holder
}

// New makes a market of n empty lots. It panics on an invalid config, as
// that is a programming error in the realm that calls it.
func New(cfg Config, n int) *Market {
	if err := cfg.validate(); err != nil {
		panic(err.Error())
	}
	if n <= 0 {
		panic("harberger: a market needs at least one lot")
	}
	return &Market{cfg: cfg, lots: make([]*Lot, n), balances: avl.NewTree(), earned: avl.NewTree()}
}

// ---- reading ----

func (m *Market) Config() Config { return m.cfg }
func (m *Market) Size() int      { return len(m.lots) }
func (m *Market) Held() int      { return m.held }
func (m *Market) Stats() Stats   { return m.stats }

// DividendPerLot is the running dividend counter: what one lot held since
// the market opened would have earned.
func (m *Market) DividendPerLot() int64 { return m.acc }

// Lot returns a copy of lot i, or nil if it is empty or out of range.
func (m *Market) Lot(i int) *Lot {
	if i < 0 || i >= len(m.lots) || m.lots[i] == nil {
		return nil
	}
	c := *m.lots[i]
	return &c
}

// PeriodTax is the tax owed per period at a price.
func (m *Market) PeriodTax(price int64) int64 {
	return price * m.cfg.TaxBps / 10_000
}

// MinDeposit is the smallest deposit a new holder must bring at a price.
func (m *Market) MinDeposit(price int64) int64 {
	return m.PeriodTax(price) * m.cfg.MinDepositPeriods
}

// Cost is what it takes to get lot i now: the claim fee if it is empty,
// otherwise its price. It ignores tax not yet settled, which never changes
// a held lot's price.
func (m *Market) Cost(i int) int64 {
	if i >= 0 && i < len(m.lots) && m.lots[i] != nil {
		return m.lots[i].Price
	}
	return m.cfg.ClaimFee
}

// OwedTax is the tax lot i has accrued since it was last settled, as of
// block h, capped at its deposit.
func (m *Market) OwedTax(i int, h int64) int64 {
	if i < 0 || i >= len(m.lots) || m.lots[i] == nil {
		return 0
	}
	tax, _ := m.owedTax(m.lots[i], h)
	return tax
}

// BlocksLeft is how many blocks lot i's deposit covers at its price.
func (m *Market) BlocksLeft(i int) int64 {
	if i < 0 || i >= len(m.lots) || m.lots[i] == nil {
		return 0
	}
	p := m.lots[i]
	pt := m.PeriodTax(p.Price)
	if pt <= 0 {
		return 0
	}
	return p.Deposit * m.cfg.PeriodBlocks / pt
}

// Unclaimed is the dividend lot i has earned and not yet credited.
func (m *Market) Unclaimed(i int) int64 {
	if i < 0 || i >= len(m.lots) || m.lots[i] == nil {
		return 0
	}
	return m.acc - m.lots[i].DivSnapshot
}

// Pending is what addr could claim now: credited dividends plus those still
// on its lots. Tax not yet settled is not included.
func (m *Market) Pending(addr address) int64 {
	total := getFrom(m.balances, addr)
	for _, p := range m.lots {
		if p != nil && p.Owner == addr {
			total += m.acc - p.DivSnapshot
		}
	}
	return total
}

// Earned is addr's lifetime dividends and sale profit in this market.
func (m *Market) Earned(addr address) int64 { return getFrom(m.earned, addr) }

// Owes is everything the market is liable for: deposits, credited and
// uncredited dividends, and dust. A realm holding the market's coins should
// always hold exactly this much.
func (m *Market) Owes() int64 {
	total := m.dust
	for _, p := range m.lots {
		if p != nil {
			total += p.Deposit + (m.acc - p.DivSnapshot)
		}
	}
	m.balances.Iterate("", "", func(_ string, v any) bool {
		total += v.(int64)
		return false
	})
	return total
}

// ---- actions ----

// Settle charges every held lot its tax up to block h, forecloses lots whose
// deposit runs out, and shares the tax among the remaining holders. Every
// action calls it first; call it directly to settle without acting.
func (m *Market) Settle(h int64) {
	var collected int64
	for i, p := range m.lots {
		if p == nil {
			continue
		}
		tax, rem := m.owedTax(p, h)
		p.TaxRem = rem
		p.Deposit -= tax
		p.TaxPaid += tax
		if h > p.LastHeight {
			p.LastHeight = h
		}
		collected += tax
		if p.Deposit <= 0 {
			m.credit(p)
			m.lots[i] = nil
			m.held--
			m.changed(i, p.Owner, "", Foreclosed)
		}
	}
	m.stats.TotalTax += collected
	m.distribute(collected)
}

// Buy claims empty lot i for the claim fee, or buys it from its holder at
// their price. Whatever is sent above the cost becomes the deposit, which
// must cover MinDeposit(newPrice). The seller is paid the price plus their
// remaining deposit. maxCost is the most the buyer will pay: if the holder
// raised the price before the buy landed, it fails instead.
func (m *Market) Buy(caller address, i int, newPrice, maxCost, sent, h int64) ([]Transfer, error) {
	if err := m.check(i); err != nil {
		return nil, err
	}
	if err := m.checkPrice(newPrice); err != nil {
		return nil, err
	}
	m.Settle(h)
	p := m.lots[i]
	cost := m.cfg.ClaimFee
	if p != nil {
		if p.Owner == caller {
			return nil, errors.New("you already hold this lot: change its price instead")
		}
		cost = p.Price
	}
	if cost > maxCost {
		return nil, errors.New("the price is now " + Format(cost) + ", above your limit of " + Format(maxCost))
	}
	need := cost + m.MinDeposit(newPrice)
	if sent < need {
		return nil, errors.New("send at least " + Format(need) + " (cost " + Format(cost) +
			" + deposit " + Format(m.MinDeposit(newPrice)) + ")")
	}
	var out []Transfer
	sales := 0
	if p == nil {
		// the claim fee goes to everyone already holding a lot
		m.distribute(cost)
		m.stats.TotalFees += cost
		m.held++
	} else {
		m.credit(p)
		out = append(out, Transfer{p.Owner, cost + p.Deposit})
		if profit := cost - p.PaidFor; profit > 0 {
			addTo(m.earned, p.Owner, profit)
		}
		sales = p.Sales + 1
		m.stats.TotalSales++
	}
	m.stats.TotalVolume += cost
	m.lots[i] = &Lot{
		Owner:       caller,
		Price:       newPrice,
		Deposit:     sent - cost,
		LastHeight:  h,
		DivSnapshot: m.acc,
		PaidFor:     cost,
		Acquired:    h,
		Sales:       sales,
	}
	if p == nil {
		m.changed(i, "", caller, Claimed)
	} else {
		m.changed(i, p.Owner, caller, Bought)
	}
	return out, nil
}

// SetPrice changes the price of a lot the caller holds.
func (m *Market) SetPrice(caller address, i int, newPrice, h int64) error {
	if err := m.check(i); err != nil {
		return err
	}
	if err := m.checkPrice(newPrice); err != nil {
		return err
	}
	m.Settle(h)
	p, err := m.holderLot(caller, i)
	if err != nil {
		return err
	}
	p.Price = newPrice
	return nil
}

// TopUp adds sent coins to the deposit of a lot the caller holds.
func (m *Market) TopUp(caller address, i int, sent, h int64) error {
	if err := m.check(i); err != nil {
		return err
	}
	if sent <= 0 {
		return errors.New("send some coins to add to the deposit")
	}
	m.Settle(h)
	p, err := m.holderLot(caller, i)
	if err != nil {
		return err
	}
	p.Deposit += sent
	return nil
}

// Withdraw takes part of a lot's deposit back. To take all of it, Abandon.
func (m *Market) Withdraw(caller address, i int, amount, h int64) ([]Transfer, error) {
	if err := m.check(i); err != nil {
		return nil, err
	}
	m.Settle(h)
	p, err := m.holderLot(caller, i)
	if err != nil {
		return nil, err
	}
	if amount <= 0 || amount >= p.Deposit {
		return nil, errors.New("amount must be above 0 and below your deposit of " + Format(p.Deposit) +
			" (abandon the lot to take it all)")
	}
	p.Deposit -= amount
	return []Transfer{{caller, amount}}, nil
}

// Abandon gives up a lot the caller holds and refunds its deposit.
func (m *Market) Abandon(caller address, i int, h int64) ([]Transfer, error) {
	if err := m.check(i); err != nil {
		return nil, err
	}
	m.Settle(h)
	p, err := m.holderLot(caller, i)
	if err != nil {
		return nil, err
	}
	m.credit(p)
	refund := p.Deposit
	m.lots[i] = nil
	m.held--
	m.changed(i, caller, "", Abandoned)
	if refund <= 0 {
		return nil, nil
	}
	return []Transfer{{caller, refund}}, nil
}

// Claim pays out every dividend the caller has earned in this market.
func (m *Market) Claim(caller address, h int64) ([]Transfer, error) {
	m.Settle(h)
	for _, p := range m.lots {
		if p != nil && p.Owner == caller {
			m.credit(p)
		}
	}
	amt := getFrom(m.balances, caller)
	if amt <= 0 {
		return nil, errors.New("nothing to claim yet")
	}
	m.balances.Remove(caller.String())
	return []Transfer{{caller, amt}}, nil
}

// ---- internals ----

func (m *Market) check(i int) error {
	if i < 0 || i >= len(m.lots) {
		return errors.New(ufmt.Sprintf("there is no lot %d", i))
	}
	return nil
}

func (m *Market) checkPrice(p int64) error {
	if p < m.cfg.MinPrice || p > m.cfg.MaxPrice {
		return errors.New("price must be between " + Format(m.cfg.MinPrice) + " and " + Format(m.cfg.MaxPrice))
	}
	return nil
}

func (m *Market) holderLot(caller address, i int) (*Lot, error) {
	p := m.lots[i]
	if p == nil {
		return nil, errors.New("this lot has no holder")
	}
	if p.Owner != caller {
		return nil, errors.New("you do not hold this lot")
	}
	return p, nil
}

// owedTax is the tax accrued on p up to block h, capped at its deposit, and
// the fraction of a unit left over (in 1/PeriodBlocks units) for the next
// settlement. Carrying it means settling often costs the same as rarely.
func (m *Market) owedTax(p *Lot, h int64) (int64, int64) {
	blocks := h - p.LastHeight
	if blocks <= 0 {
		return 0, p.TaxRem
	}
	pt := m.PeriodTax(p.Price)
	if pt <= 0 {
		return 0, p.TaxRem
	}
	pb := m.cfg.PeriodBlocks
	// if the deposit is surely gone, take all of it without multiplying
	if blocks/pb >= p.Deposit/pt+1 {
		return p.Deposit, 0
	}
	// whole periods, then the part period with the carried remainder
	part := pt*(blocks%pb) + p.TaxRem
	tax := pt*(blocks/pb) + part/pb
	if tax >= p.Deposit {
		return p.Deposit, 0
	}
	return tax, part % pb
}

// distribute shares amount, plus carried dust, equally among held lots.
func (m *Market) distribute(amount int64) {
	total := amount + m.dust
	if m.held == 0 {
		m.dust = total
		return
	}
	share := total / int64(m.held)
	m.acc += share
	m.dust = total - share*int64(m.held)
}

// credit moves a lot's uncredited dividends to its holder's balance.
func (m *Market) credit(p *Lot) {
	if pending := m.acc - p.DivSnapshot; pending > 0 {
		addTo(m.balances, p.Owner, pending)
		addTo(m.earned, p.Owner, pending)
	}
	p.DivSnapshot = m.acc
}

func (m *Market) changed(i int, from, to address, why Reason) {
	if m.OnChange != nil {
		m.OnChange(i, from, to, why)
	}
}

func addTo(t *avl.Tree, a address, amt int64) {
	if amt != 0 {
		t.Set(a.String(), getFrom(t, a)+amt)
	}
}

func getFrom(t *avl.Tree, a address) int64 {
	if v := t.Get(a.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// Format writes an amount of ugnot as GNOT, e.g. "1.25 GNOT".
func Format(ugnot int64) string {
	neg := ""
	if ugnot < 0 {
		neg = "-"
		ugnot = -ugnot
	}
	whole, frac := ugnot/1_000_000, ugnot%1_000_000
	if frac == 0 {
		return ufmt.Sprintf("%s%d GNOT", neg, whole)
	}
	fs := ufmt.Sprintf("%d", frac)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	for len(fs) > 0 && fs[len(fs)-1] == '0' {
		fs = fs[:len(fs)-1]
	}
	return ufmt.Sprintf("%s%d.%s GNOT", neg, whole, fs)
}
