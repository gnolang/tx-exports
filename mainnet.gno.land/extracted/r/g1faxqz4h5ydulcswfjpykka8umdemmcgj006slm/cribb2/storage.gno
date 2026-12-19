package cribb2

import (
	"strconv"

	avl "gno.land/p/nt/avl/v0"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

const MaxReporters uint64 = 32

type MarketState struct {
	ID  uint64
	TokenPath string
	Creator address
	CreatedHeight uint64
	InitialConfig pcribb.RiskConfig
	M  pcribb.Market
	Cash uint64

	TotalCollateral uint64

	BadDebtAssets   uint64
	ReserveAbsorbed uint64

	Paused bool

	MinQuorum  uint64
	Price pcribb.PriceObservation
	HasPrice bool
	OracleTripped bool
}

type AuditRecord struct {
	Seq      uint64
	Height   uint64
	Actor    address
	Action   string
	MarketID uint64
	Subject  address
	Detail   string
}

type Env struct {
	Caller address
	Self   address
	Height uint64
	Bank   NativeBank
	Tokens TokenResolver
}

type Engine struct {
	admin        address
	pendingAdmin address

	markets *avl.Tree
	positions *avl.Tree
	tokenIndex *avl.Tree
	marketIndex *avl.Tree
	reporters *avl.Tree
	observations *avl.Tree
	audit *avl.Tree

	nextMarketID uint64
	nextAuditSeq uint64
	totalCash    uint64
	locked  bool
}

func newEngine(admin address) *Engine {
	return &Engine{
		admin:        admin,
		markets:      avl.NewTree(),
		positions:    avl.NewTree(),
		tokenIndex:   avl.NewTree(),
		marketIndex:  avl.NewTree(),
		reporters:    avl.NewTree(),
		observations: avl.NewTree(),
		audit:        avl.NewTree(),
		nextMarketID: 1,
		nextAuditSeq: 1,
	}
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func posKey(id uint64, a address) string { return padID(id) + "/" + string(a) }

func avlGet(t *avl.Tree, key string) (any, bool) {
	if !t.Has(key) {
		return nil, false
	}
	return t.Get(key), true
}

func (e *Engine) getMarket(id uint64) (MarketState, bool) {
	v, ok := avlGet(e.markets, padID(id))
	if !ok {
		return MarketState{}, false
	}
	return v.(MarketState), true
}

func (e *Engine) loadMarket(id uint64) (MarketState, error) {
	ms, ok := e.getMarket(id)
	if !ok {
		return MarketState{}, ErrUnknownMarket
	}
	return ms, nil
}

func (e *Engine) setMarket(ms MarketState) { e.markets.Set(padID(ms.ID), ms) }

func (e *Engine) getPos(id uint64, a address) pcribb.Position {
	v, ok := avlGet(e.positions, posKey(id, a))
	if !ok {
		return pcribb.Position{}
	}
	return v.(pcribb.Position)
}

func (e *Engine) setPos(id uint64, a address, p pcribb.Position) {
	if p == (pcribb.Position{}) {
		e.positions.Remove(posKey(id, a))
		return
	}
	e.positions.Set(posKey(id, a), p)
}

type snapshot struct {
	ms MarketState
	owner address
	pos pcribb.Position
	totalCash uint64
}

func (e *Engine) snap(ms MarketState, owner address, pos pcribb.Position) snapshot {
	return snapshot{ms: ms, owner: owner, pos: pos, totalCash: e.totalCash}
}

func (e *Engine) restore(s snapshot) {
	e.setMarket(s.ms)
	e.setPos(s.ms.ID, s.owner, s.pos)
	e.totalCash = s.totalCash
}

func (e *Engine) enter() error {
	if e.locked {
		return ErrReentrant
	}
	e.locked = true
	return nil
}

func (e *Engine) exit() { e.locked = false }

func (e *Engine) record(env Env, action string, marketID uint64, subject address, detail string) {
	rec := AuditRecord{
		Seq:      e.nextAuditSeq,
		Height:   env.Height,
		Actor:    env.Caller,
		Action:   action,
		MarketID: marketID,
		Subject:  subject,
		Detail:   detail,
	}
	e.audit.Set(padID(rec.Seq), rec)
	e.nextAuditSeq++
}

func (e *Engine) requireAdmin(env Env) error {
	if env.Caller != e.admin {
		return ErrNotAdmin
	}
	return nil
}

func checkMarket(ms MarketState) error {
	m := ms.M
	if m.Config != ms.InitialConfig {
		return ErrInvariant
	}
	sr, err := pcribb.SafeAdd(m.TotalSupplyAssets, m.TotalReserves)
	if err != nil {
		return ErrInvariant
	}
	if sr < m.TotalBorrowAssets {
		return ErrInvariant
	}
	if ms.Cash != sr-m.TotalBorrowAssets {
		return ErrInvariant
	}
	return nil
}

func positionDebt(m pcribb.Market, shares uint64) (uint64, error) {
	if shares == 0 {
		return 0, nil
	}
	if shares == m.TotalBorrowShares {
		return m.TotalBorrowAssets, nil
	}
	d, err := pcribb.DebtAssets(m, shares)
	if err != nil {
		return 0, err
	}
	if d > m.TotalBorrowAssets {
		d = m.TotalBorrowAssets
	}
	return d, nil
}

func (e *Engine) accrue(ms *MarketState, now uint64) error {
	m, err := pcribb.AccrueInterest(ms.M, now)
	if err != nil {
		return err
	}
	ms.M = m
	return nil
}

func (e *Engine) checkNativeBacking(env Env, newTotalCash, outgoing uint64) error {
	need, err := pcribb.SafeAdd(newTotalCash, outgoing)
	if err != nil {
		return ErrSolvency
	}
	if env.Bank.Balance() < need {
		return ErrSolvency
	}
	return nil
}

func u64s(v uint64) string { return strconv.FormatUint(v, 10) }
