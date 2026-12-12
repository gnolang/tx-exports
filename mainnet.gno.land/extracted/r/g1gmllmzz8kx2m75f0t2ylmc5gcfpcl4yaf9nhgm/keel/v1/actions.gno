package keel

import (
	"chain/runtime"

	kr "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/keelrate"
)

// Every public entry point is a thin crossing wrapper: it reads the caller
// and the block height and hands them to an internal function. Tests drive
// the internal functions directly with chosen callers and heights.

func height() int64 { return runtime.ChainHeight() }

// ===========================================================================
// vUSD: faucet and GRC20 surface
// ===========================================================================

// Faucet mints 1,000 test vUSD to the caller, once per FaucetCooldown blocks.
func Faucet(cur realm) {
	faucet(cur.Previous().Address(), height())
}

func faucet(caller address, h int64) {
	assertNotPaused()
	if v := faucetAt.Get(caller.String()); v != nil {
		next := v.(int64) + FaucetCooldown
		if h < next {
			panic("faucet cooldown: try again at block " + i64(next))
		}
	}
	faucetAt.Set(caller.String(), h)
	mustOK(ledger.Mint(caller, FaucetAmount))
	emit("Faucet", "to", caller.String(), "amount", i64(FaucetAmount))
}

// Transfer sends vUSD (in units, 6 decimals) to another address.
func Transfer(cur realm, to address, amount int64) {
	if !to.IsValid() {
		panic("invalid recipient")
	}
	mustOK(ledger.Transfer(cur.Previous().Address(), to, amount))
}

// Approve lets spender move up to amount of the caller's vUSD.
func Approve(cur realm, spender address, amount int64) {
	mustOK(ledger.Approve(cur.Previous().Address(), spender, amount))
}

// TransferFrom moves vUSD from owner using the caller's allowance.
func TransferFrom(cur realm, owner, to address, amount int64) {
	mustOK(ledger.TransferFrom(owner, cur.Previous().Address(), to, amount))
}

func BalanceOf(addr address) int64            { return VUSD.BalanceOf(addr) }
func Allowance(owner, spender address) int64 { return VUSD.Allowance(owner, spender) }
func TotalSupply() int64                       { return VUSD.TotalSupply() }

// pull moves vUSD from a user into the realm; push pays out.
func pull(from address, amount int64) { mustOK(ledger.Transfer(from, vaultAddr, amount)) }
func push(to address, amount int64) {
	if amount > 0 {
		mustOK(ledger.Transfer(vaultAddr, to, amount))
	}
}

// ===========================================================================
// Agents
// ===========================================================================

// RegisterAgent registers the caller as an agent (one per address), or
// updates its name and strategy. Post collateral before drawing capital.
func RegisterAgent(cur realm, name, strategy string) int {
	return registerAgent(cur.Previous().Address(), height(), name, strategy)
}

func registerAgent(caller address, h int64, name, strategy string) int {
	assertNotPaused()
	if !validName(name) {
		panic("invalid name: 3-24 chars of letters, digits, space, - _ .")
	}
	if !validStrategy(strategy) {
		panic("invalid strategy: max 160 plain characters")
	}
	if a := agentByAddr(caller); a != nil {
		a.Name, a.Strategy = name, strategy
		emit("AgentUpdated", "id", itoa(a.ID))
		return a.ID
	}
	if agents.Size() >= MaxAgents {
		panic("agent registry is full")
	}
	agentSeq++
	a := &Agent{ID: agentSeq, Addr: caller, Name: name, Strategy: strategy, Registered: h, Equity: kr.EquityBase, Peak: kr.EquityBase}
	agents.Set(pad(a.ID), a)
	agentOf.Set(caller.String(), a.ID)
	pushEvent(h, name+" registered as agent #"+itoa(a.ID))
	emit("AgentRegistered", "id", itoa(a.ID), "addr", caller.String())
	return a.ID
}

// PostCollateral adds first-loss collateral (vUSD units) to the caller's agent.
func PostCollateral(cur realm, amount int64) {
	postCollateral(cur.Previous().Address(), height(), amount)
}

func postCollateral(caller address, h int64, amount int64) {
	assertNotPaused()
	a := mustOwnAgent(caller)
	if a.Defaulted {
		panic("defaulted agents cannot post collateral")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	pull(caller, amount)
	a.Collateral += amount
	emit("CollateralPosted", "id", itoa(a.ID), "amount", i64(amount))
}

// WithdrawCollateral returns collateral to the agent. Only while it has no
// capital drawn; what remains must be 0 or at least MinCollateral.
func WithdrawCollateral(cur realm, amount int64) {
	withdrawCollateral(cur.Previous().Address(), height(), amount)
}

func withdrawCollateral(caller address, h int64, amount int64) {
	a := mustOwnAgent(caller)
	if a.Principal > 0 {
		panic("repay drawn capital before withdrawing collateral")
	}
	if amount <= 0 || amount > a.Collateral {
		panic("invalid amount")
	}
	rest := a.Collateral - amount
	if rest > 0 && rest < MinCollateral {
		panic("remaining collateral must be 0 or >= 100 vUSD")
	}
	a.Collateral = rest
	push(caller, amount)
	emit("CollateralWithdrawn", "id", itoa(a.ID), "amount", i64(amount))
}

// Draw borrows vault capital for termBlocks blocks, within the agent's
// rating cap and the vault's free liquidity. One open draw at a time.
func Draw(cur realm, amount int64, termBlocks int64) {
	draw(cur.Previous().Address(), height(), amount, termBlocks)
}

// Available returns how much the vault can lend right now (idle minus the
// liquidity reserve and queued withdrawals).
func Available() int64 {
	reserve := kr.MulDiv(TotalAssets(), ReserveBps, kr.BPS, true)
	if pendingQuoted > reserve {
		reserve = pendingQuoted
	}
	if idle <= reserve {
		return 0
	}
	return idle - reserve
}

func draw(caller address, h int64, amount int64, term int64) {
	assertNotPaused()
	a := mustOwnAgent(caller)
	if a.Defaulted {
		panic("agent is in default")
	}
	if a.Principal > 0 {
		panic("repay the open draw first")
	}
	if a.Collateral < MinCollateral {
		panic("post at least 100 vUSD collateral first")
	}
	if term < MinTerm || term > MaxTerm {
		panic("term must be " + i64(MinTerm) + ".." + i64(MaxTerm) + " blocks")
	}
	if amount < MinDraw {
		panic("minimum draw is 10 vUSD")
	}
	c := a.capOf(h)
	if amount > c {
		panic("over allocation cap: max " + fmtAmt(c) + " vUSD for grade " + a.breakdown(h).Grade)
	}
	if amount > Available() {
		panic("vault liquidity: max " + fmtAmt(Available()) + " vUSD available")
	}
	idle -= amount
	outstanding += amount
	a.Principal, a.DrawnAt, a.Deadline, a.CapAtDraw = amount, h, h+term, c
	push(caller, amount)
	pushEvent(h, a.Name+" drew "+fmtAmt(amount)+" vUSD for "+i64(term)+" blocks")
	emit("Draw", "id", itoa(a.ID), "amount", i64(amount), "deadline", i64(a.Deadline))
}

// Repay closes the open draw by returning `amount` vUSD (principal plus
// profit, or less after a loss). Profit is split: premium to underwriters,
// fee to the agent, the rest to the vault. A loss is taken from the agent's
// collateral first. Repaying after the deadline counts as late.
func Repay(cur realm, amount int64) {
	repay(cur.Previous().Address(), height(), amount)
}

func repay(caller address, h int64, amount int64) {
	a := mustOwnAgent(caller)
	if a.Principal == 0 {
		panic("no open draw")
	}
	if a.Defaulted {
		panic("agent is in default")
	}
	if amount < 0 {
		panic("amount must be >= 0")
	}
	pull(caller, amount)
	p := a.Principal
	pnl := amount - p
	late := h > a.Deadline
	outstanding -= p

	if pnl >= 0 {
		premium, fee, toVault := kr.SplitProfit(pnl, PremiumBps, AgentFeeBps, a.PoolShares > 0)
		a.PoolAssets += premium
		a.PremiumsPaid += premium
		a.FeesEarned += fee
		idle += p + toVault
		grossProfit += toVault
		push(caller, fee)
	} else {
		loss := -pnl
		fromColl, _, vaultLoss := kr.Waterfall(loss, a.Collateral, 0, false)
		a.Collateral -= fromColl
		idle += amount + fromColl
		grossLoss += vaultLoss
	}

	a.Cycles++
	counted := h-a.DrawnAt >= MinTerm && kr.MulDiv(p, kr.BPS, a.CapAtDraw, false) >= CountedCapBps
	if counted {
		a.Counted++
	}
	a.Deployed += p
	a.PnL += pnl
	a.Equity, a.Peak, a.MaxDD = kr.ApplyCycle(a.Equity, a.Peak, a.MaxDD, p, pnl)
	status := "on time"
	if late {
		a.Late++
		status = "late"
	}
	a.pushCycle(Cycle{Principal: p, Returned: amount, PnL: pnl, Start: a.DrawnAt, End: h, Status: status, Counted: counted})
	a.Principal, a.DrawnAt, a.Deadline, a.CapAtDraw = 0, 0, 0, 0
	pushEvent(h, a.Name+" repaid "+fmtAmt(amount)+" vUSD ("+status+", PnL "+fmtAmt(pnl)+")")
	emit("Repay", "id", itoa(a.ID), "amount", i64(amount), "pnl", i64(pnl), "status", status)
}

// MarkDefault can be called by anyone once an agent is GraceBlocks past its
// deadline. Its collateral is slashed first, then its underwriters' pool,
// and the vault takes any remainder. The agent is barred from new draws.
func MarkDefault(cur realm, agentID int) {
	markDefault(height(), agentID)
}

func markDefault(h int64, agentID int) {
	a := mustAgent(agentID)
	if a.Principal == 0 {
		panic("agent has no open draw")
	}
	if h <= a.Deadline+GraceBlocks {
		panic("not in default yet: grace ends at block " + i64(a.Deadline+GraceBlocks))
	}
	p := a.Principal
	fromColl, fromCover, vaultLoss := kr.Waterfall(p, a.Collateral, a.PoolAssets, true)
	a.Collateral -= fromColl
	a.PoolAssets -= fromCover
	a.CoverPaid += fromCover
	coverReceived += fromCover
	outstanding -= p
	idle += fromColl + fromCover
	grossLoss += vaultLoss

	a.Defaults++
	a.Defaulted = true
	a.Deployed += p
	a.PnL -= p
	a.Equity, a.Peak, a.MaxDD = kr.ApplyCycle(a.Equity, a.Peak, a.MaxDD, p, -p)
	a.pushCycle(Cycle{Principal: p, Returned: 0, PnL: -p, Start: a.DrawnAt, End: h, Status: "default"})
	a.Principal, a.DrawnAt, a.Deadline, a.CapAtDraw = 0, 0, 0, 0
	pushEvent(h, a.Name+" DEFAULTED on "+fmtAmt(p)+" vUSD: collateral "+fmtAmt(fromColl)+", cover "+fmtAmt(fromCover)+", vault loss "+fmtAmt(vaultLoss))
	emit("Default", "id", itoa(a.ID), "principal", i64(p), "collateral", i64(fromColl), "cover", i64(fromCover), "vaultLoss", i64(vaultLoss))
}

// ===========================================================================
// Vault
// ===========================================================================

// Deposit adds vUSD (units) to the vault and mints shares at the current price.
func Deposit(cur realm, amount int64) int64 {
	return deposit(cur.Previous().Address(), height(), amount)
}

func deposit(caller address, h int64, amount int64) int64 {
	assertNotPaused()
	if amount < MinDeposit {
		panic("minimum deposit is 1 vUSD")
	}
	shares := kr.ToShares(amount, TotalAssets(), totalShares, false)
	if shares <= 0 {
		panic("deposit too small")
	}
	pull(caller, amount)
	d := getDepositor(caller)
	if d == nil {
		d = &Depositor{}
		depositors.Set(caller.String(), d)
		depositorsN++
	}
	d.Shares += shares
	idle += amount
	totalShares += shares
	emit("Deposit", "from", caller.String(), "amount", i64(amount), "shares", i64(shares))
	return shares
}

// RequestWithdraw locks shares for WithdrawCooldown blocks. They keep
// sharing gains and losses until withdrawn; the payout is the lower of their
// value now and at withdrawal, so nobody can dodge a loss or a default.
func RequestWithdraw(cur realm, shares int64) {
	requestWithdraw(cur.Previous().Address(), height(), shares)
}

func requestWithdraw(caller address, h int64, shares int64) {
	d := getDepositor(caller)
	if d == nil {
		panic("no vault position")
	}
	if d.Pending > 0 {
		panic("a withdrawal is already queued: complete or cancel it")
	}
	if shares <= 0 || shares > d.Shares {
		panic("invalid share amount")
	}
	q := kr.ToAssets(shares, TotalAssets(), totalShares, false)
	d.Pending, d.Quoted, d.UnlockAt = shares, q, h+WithdrawCooldown
	pendingQuoted += q
	emit("WithdrawRequested", "from", caller.String(), "shares", i64(shares), "unlock", i64(d.UnlockAt))
}

// CancelWithdraw unlocks a queued withdrawal.
func CancelWithdraw(cur realm) {
	cancelWithdraw(cur.Previous().Address())
}

func cancelWithdraw(caller address) {
	d := getDepositor(caller)
	if d == nil || d.Pending == 0 {
		panic("no queued withdrawal")
	}
	pendingQuoted -= d.Quoted
	d.Pending, d.Quoted, d.UnlockAt = 0, 0, 0
}

// CompleteWithdraw pays out a queued withdrawal after its cooldown.
func CompleteWithdraw(cur realm) int64 {
	return completeWithdraw(cur.Previous().Address(), height())
}

func completeWithdraw(caller address, h int64) int64 {
	d := getDepositor(caller)
	if d == nil || d.Pending == 0 {
		panic("no queued withdrawal")
	}
	if h < d.UnlockAt {
		panic("cooldown: unlocks at block " + i64(d.UnlockAt))
	}
	now := kr.ToAssets(d.Pending, TotalAssets(), totalShares, false)
	out := d.Quoted
	if now < out {
		out = now
	}
	if out > idle {
		panic("not enough idle liquidity yet: agents are returning capital, retry later")
	}
	pendingQuoted -= d.Quoted
	totalShares -= d.Pending
	d.Shares -= d.Pending
	idle -= out
	d.Pending, d.Quoted, d.UnlockAt = 0, 0, 0
	if d.Shares == 0 {
		depositors.Remove(caller.String())
		depositorsN--
	}
	push(caller, out)
	emit("Withdraw", "to", caller.String(), "amount", i64(out))
	return out
}

// ===========================================================================
// Underwriting
// ===========================================================================

// Underwrite stakes vUSD behind an agent. Stakers earn 15% of the agent's
// profits and cover the vault if it defaults (after its collateral).
func Underwrite(cur realm, agentID int, amount int64) int64 {
	return underwrite(cur.Previous().Address(), height(), agentID, amount)
}

func underwrite(caller address, h int64, agentID int, amount int64) int64 {
	assertNotPaused()
	a := mustAgent(agentID)
	if a.Defaulted {
		panic("agent is in default")
	}
	if a.Addr == caller {
		panic("agents cannot underwrite themselves")
	}
	if a.overdue(h) {
		panic("agent is past its deadline")
	}
	if amount < MinStake {
		panic("minimum stake is 1 vUSD")
	}
	shares := kr.ToShares(amount, a.PoolAssets, a.PoolShares, false)
	if shares <= 0 {
		panic("stake too small")
	}
	pull(caller, amount)
	s := getStake(agentID, caller)
	if s == nil {
		s = &Stake{}
		stakes.Set(stakeKey(agentID, caller), s)
		a.Underwriters++
	}
	s.Shares += shares
	a.PoolAssets += amount
	a.PoolShares += shares
	pushEvent(h, "underwriter staked "+fmtAmt(amount)+" vUSD behind "+a.Name)
	emit("Underwrite", "id", itoa(agentID), "from", caller.String(), "amount", i64(amount))
	return shares
}

// RequestUnstake starts the UnstakeCooldown on some of your pool shares.
// They stay at risk (and keep earning) until withdrawn.
func RequestUnstake(cur realm, agentID int, shares int64) {
	requestUnstake(cur.Previous().Address(), height(), agentID, shares)
}

func requestUnstake(caller address, h int64, agentID int, shares int64) {
	mustAgent(agentID)
	s := getStake(agentID, caller)
	if s == nil {
		panic("no stake behind this agent")
	}
	if shares <= 0 || shares > s.Shares {
		panic("invalid share amount")
	}
	s.Pending, s.UnlockAt = shares, h+UnstakeCooldown
}

// CompleteUnstake withdraws the pending pool shares at the pool's current
// value. Blocked while the agent is past its deadline (cover may be needed).
func CompleteUnstake(cur realm, agentID int) int64 {
	return completeUnstake(cur.Previous().Address(), height(), agentID)
}

func completeUnstake(caller address, h int64, agentID int) int64 {
	a := mustAgent(agentID)
	s := getStake(agentID, caller)
	if s == nil || s.Pending == 0 {
		panic("no pending unstake")
	}
	if h < s.UnlockAt {
		panic("cooldown: unlocks at block " + i64(s.UnlockAt))
	}
	if a.overdue(h) {
		panic("agent is past its deadline: cover is locked until it repays or defaults")
	}
	out := kr.ToAssets(s.Pending, a.PoolAssets, a.PoolShares, false)
	a.PoolAssets -= out
	a.PoolShares -= s.Pending
	s.Shares -= s.Pending
	s.Pending, s.UnlockAt = 0, 0
	if s.Shares == 0 {
		stakes.Remove(stakeKey(agentID, caller))
		a.Underwriters--
	}
	push(caller, out)
	emit("Unstake", "id", itoa(agentID), "to", caller.String(), "amount", i64(out))
	return out
}

// ===========================================================================
// Admin (kept minimal: labels and an emergency pause)
// ===========================================================================

func assertAdmin(caller address) {
	if caller != admin {
		panic("admin only")
	}
}

// SetDemo labels an agent as a team-seeded demo (shown in every view).
func SetDemo(cur realm, agentID int, demo bool) {
	setDemo(cur.Previous().Address(), agentID, demo)
}

func setDemo(caller address, agentID int, demo bool) {
	assertAdmin(caller)
	mustAgent(agentID).Demo = demo
}

// SetPaused stops new registrations, deposits, draws, stakes and faucet use.
// Repayments, withdrawals, unstakes and defaults always keep working.
func SetPaused(cur realm, p bool) {
	setPaused(cur.Previous().Address(), p)
}

func setPaused(caller address, p bool) {
	assertAdmin(caller)
	paused = p
}

// TransferAdmin hands the admin role to another address.
func TransferAdmin(cur realm, to address) {
	assertAdmin(cur.Previous().Address())
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
}
