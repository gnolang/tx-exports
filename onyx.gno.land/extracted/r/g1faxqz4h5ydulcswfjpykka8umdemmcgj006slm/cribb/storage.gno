package cribb

import (
	"strconv"

	avl "gno.land/p/nt/avl/v0"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// MILESTONE 02 - UNAUDITED. NOT PRODUCTION READY.
// NOTE: the AVL package is documented upstream as unaudited; see SECURITY_NOTES.md.

// MaxReporters bounds the reporter registry so oracle loops have bounded gas.
const MaxReporters uint64 = 32

// MarketState is the complete, independent state of one isolated market.
// The Milestone 01 pure `Market` is embedded as field M and is never modified
// by this package except through Milestone 01 functions or by the explicit
// accounting identities documented in ARCHITECTURE.md.
type MarketState struct {
	ID            uint64
	TokenPath     string
	Creator       address
	CreatedHeight uint64
	InitialConfig pcribb.RiskConfig // frozen copy; M.Config must always equal it
	M             pcribb.Market

	// Cash is the ugnot economically belonging to this market:
	//   Cash == M.TotalSupplyAssets + M.TotalReserves - M.TotalBorrowAssets
	// (checked after every state change). Reserves are included in Cash but
	// are not lendable (see pcribb.AvailableLiquidity).
	Cash uint64

	TotalCollateral uint64 // sum of all positions' collateral (token base units)

	// Bad-debt accounting (see ARCHITECTURE.md "Bad debt").
	BadDebtAssets   uint64 // cumulative loss written off against lender claims
	ReserveAbsorbed uint64 // cumulative bad debt covered by reserves

	Paused bool

	// Oracle state (per market).
	MinQuorum     uint64
	Price         pcribb.PriceObservation // last ACCEPTED aggregated price
	HasPrice      bool
	OracleTripped bool // circuit breaker rejected a quorum price; needs recovery
}

// AuditRecord is a persisted administrative action.
type AuditRecord struct {
	Seq      uint64
	Height   uint64
	Actor    address
	Action   string
	MarketID uint64
	Subject  address
	Detail   string
}

// Env is everything an operation needs from the chain, passed explicitly so the
// accounting engine is deterministic and testable without chain state.
type Env struct {
	Caller address
	Self   address // the realm's own address
	Height uint64
	Bank   NativeBank
	// Tokens resolves collateral tokens for THIS call only. It is supplied by
	// the chain adapter (newEnv, from productionResolver(cur) in production)
	// and is never stored in package or engine state. A nil Tokens fails
	// closed (see Env.resolver).
	Tokens TokenResolver
}

// Engine holds all persistent realm state.
type Engine struct {
	admin        address
	pendingAdmin address

	markets      *avl.Tree // padID -> MarketState
	positions    *avl.Tree // padID/addr -> pcribb.Position
	tokenIndex   *avl.Tree // token path -> market id (uint64)
	reporters    *avl.Tree // addr -> registration height (uint64)
	observations *avl.Tree // padID/addr -> pcribb.PriceObservation
	audit        *avl.Tree // padSeq -> AuditRecord

	nextMarketID uint64
	nextAuditSeq uint64
	totalCash    uint64 // sum of MarketState.Cash over all markets
	locked       bool   // reentrancy lock
}

func newEngine(admin address) *Engine {
	return &Engine{
		admin:        admin,
		markets:      avl.NewTree(),
		positions:    avl.NewTree(),
		tokenIndex:   avl.NewTree(),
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

// avlGet adapts the Gno v1.8.0 avl.Tree API, where Get returns a single value
// (nil when the key is absent), to the (value, found) form used by this
// package. Has is consulted so presence never depends on the stored value.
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

// snapshot captures exactly the state one operation may change, so a failed
// external call can be undone explicitly (in addition to the VM's own
// rollback, whose behaviour is an unverified assumption).
type snapshot struct {
	ms        MarketState
	owner     address
	pos       pcribb.Position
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

// checkMarket verifies the per-market accounting identities. It is run after
// every state change; a failure aborts the operation.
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

// positionDebt is the ugnot a position owes, rounded UP, capped at the
// market's total borrow assets; the last borrower owes exactly the remainder.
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

// checkNativeBacking requires the realm's real ugnot balance to cover the
// accounted cash of ALL markets plus any coins about to be sent out.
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
