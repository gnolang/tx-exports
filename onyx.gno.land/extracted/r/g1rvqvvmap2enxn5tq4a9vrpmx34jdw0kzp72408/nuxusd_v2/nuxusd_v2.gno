// Nuxian USD is a TESTNET-ONLY prototype with a deployer-controlled mock price.
// It is not redeemable for fiat and is not audited.
package nuxusd_v2

import (
 "chain"
 "chain/banker"
 "chain/runtime/unsafe"
 "strconv"
 "time"

 "gno.land/p/nt/grc20/v0"
 "gno.land/p/nt/ufmt/v0"
 "gno.land/r/nt/grc20reg/v0"
)

const (
 unit int64 = 1_000_000 // ugnot per GNOT and microNUSD per NUSD
 bps int64 = 10_000
 openRatio int64 = 30_000 // 300%
 liquidationRatio int64 = 15_000 // 150%, including equality
 liquidationBps int64 = 10_500 // 5% incentive
 redemptionBps int64 = 9_950 // 0.5% retained by the vault
 debtCap int64 = 5_000 * unit
 maxCollateral int64 = 80_000 * unit
 maxPrice int64 = 100 * unit
 maxAge int64 = 3_600
 minDebt int64 = unit
)

type position struct {
 Collateral int64
 Debt int64
}

var (
 Token *grc20.Token
 ledger *grc20.PrivateLedger
 admin address
 positions = make(map[address]position)
 price, updatedAt int64
 activeDebt, badDebt, lockedCollateral int64
 paused bool
 tokenKey string
)

func init(cur realm) {
 admin = cur.Previous().Address()
 Token, ledger = grc20.NewToken("Nuxian USD Testnet V2", "NUSD", 6, 0, cur)
 tokenKey = grc20reg.Register(cross(cur), Token, "")
}

func require(ok bool, message string) {
 if !ok { panic(message) }
}

func checked(err error) {
 if err != nil { panic(err) }
}

func direct(cur realm) address {
 require(cur.IsCurrent(), "invalid realm context")
 caller := cur.Previous()
 require(caller.IsUserCall(), "direct wallet call required")
 return caller.Address()
}

func unpaid(cur realm) address {
 caller := direct(cur)
 require(len(unsafe.OriginSend()) == 0, "no native funds expected")
 return caller
}

func positive(s string, max int64) int64 {
 require(len(s) > 0 && len(s) <= 15, "invalid amount")
 for i := 0; i < len(s); i++ {
  require(s[i] >= '0' && s[i] <= '9', "amount must use integer base units")
 }
 n, err := strconv.ParseInt(s, 10, 64)
 require(err == nil && n > 0 && n <= max, "amount out of bounds")
 return n
}

func valued(collateral, p int64) int64 {
 // All collateral and price writes are capped, keeping their product in int64.
 return collateral * p / unit
}

func freshPrice(now int64) int64 {
 require(price > 0 && updatedAt > 0 && now >= updatedAt && now-updatedAt <= maxAge, "mock price unavailable or stale")
 return price
}

func save(owner address, v position) {
 if v.Collateral == 0 && v.Debt == 0 {
  delete(positions, owner)
 } else {
  positions[owner] = v
 }
}

func payout(cur realm, to address, amount int64) {
 require(amount > 0 && amount <= lockedCollateral, "invalid collateral payout")
 lockedCollateral -= amount
 b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
 b.SendCoins(cur.Address(), to, chain.Coins{{Denom:"ugnot", Amount:amount}})
}

func SetMockPrice(cur realm, microusdPerGnot string) {
 caller := unpaid(cur)
 require(caller == admin, "mock oracle admin only")
 price = positive(microusdPerGnot, maxPrice)
 updatedAt = time.Now().Unix()
 chain.Emit("MockPrice", "price", strconv.FormatInt(price, 10), "updatedAt", strconv.FormatInt(updatedAt, 10))
}

func SetPaused(cur realm, value bool) {
 require(unpaid(cur) == admin, "pause admin only")
 paused = value
}

func Deposit(cur realm) {
 caller := direct(cur)
 sent := unsafe.OriginSend()
 require(len(sent) == 1 && sent[0].Denom == "ugnot", "attach only ugnot with this call")
 amount := sent[0].Amount
 require(amount > 0 && amount <= maxCollateral-lockedCollateral, "collateral cap")
 v := positions[caller]
 v.Collateral += amount
 lockedCollateral += amount
 save(caller, v)
 chain.Emit("Deposit", "owner", string(caller), "ugnot", strconv.FormatInt(amount, 10))
}

func Mint(cur realm, amount string) {
 caller := unpaid(cur)
 require(!paused && badDebt == 0, "mint suspended")
 p := freshPrice(time.Now().Unix())
 n := positive(amount, debtCap)
 require(n <= debtCap-activeDebt, "issuance cap")
 v := positions[caller]
 require(v.Debt+n >= minDebt, "debt below minimum")
 require(valued(v.Collateral, p)*bps >= (v.Debt+n)*openRatio, "minimum collateral ratio is 300%")
 v.Debt += n
 activeDebt += n
 save(caller, v)
 checked(ledger.Mint(caller, n))
 chain.Emit("DebtMinted", "owner", string(caller), "amount", strconv.FormatInt(n, 10))
}

func Repay(cur realm, amount string) {
 caller := unpaid(cur)
 n := positive(amount, debtCap)
 v := positions[caller]
 require(n <= v.Debt, "repayment exceeds position debt")
 require(v.Debt == n || v.Debt-n >= minDebt, "remaining debt below minimum")
 checked(ledger.Burn(caller, n))
 v.Debt -= n
 activeDebt -= n
 save(caller, v)
 chain.Emit("DebtRepaid", "owner", string(caller), "amount", strconv.FormatInt(n, 10))
}

func Withdraw(cur realm, amount string) {
 caller := unpaid(cur)
 n := positive(amount, maxCollateral)
 v := positions[caller]
 require(n <= v.Collateral, "insufficient collateral")
 if v.Debt > 0 {
  require(!paused && badDebt == 0, "withdrawal with debt suspended")
  p := freshPrice(time.Now().Unix())
  require(valued(v.Collateral-n, p)*bps >= v.Debt*openRatio, "minimum collateral ratio is 300%")
 }
 v.Collateral -= n
 save(caller, v)
 payout(cur, caller, n)
 chain.Emit("Withdraw", "owner", string(caller), "ugnot", strconv.FormatInt(n, 10))
}

func Redeem(cur realm, vault address, amount string) {
 caller := unpaid(cur)
 require(!paused && badDebt == 0, "redemption suspended")
 p := freshPrice(time.Now().Unix())
 n := positive(amount, debtCap)
 v := positions[vault]
 require(caller != vault, "repay your own vault")
 require(n <= v.Debt, "redemption exceeds position debt")
 require(v.Debt == n || v.Debt-n >= minDebt, "remaining debt below minimum")
 require(valued(v.Collateral, p)*bps > v.Debt*liquidationRatio, "vault is eligible only for liquidation")
 out := n*redemptionBps*(unit/bps)/p
 require(out > 0 && out <= v.Collateral, "redemption amount cannot be settled")
 checked(ledger.Burn(caller, n))
 v.Debt -= n
 v.Collateral -= out
 activeDebt -= n
 save(vault, v)
 payout(cur, caller, out)
 chain.Emit("Redeem", "vault", string(vault), "amount", strconv.FormatInt(n, 10), "ugnot", strconv.FormatInt(out, 10))
}

// liquidationQuote caps the burn at the debt that collateral can cover with the
// configured incentive. In an underwater full close, the residual is recorded
// explicitly; its NUSD stays in circulation until someone burns it to recapitalize.
func liquidationQuote(v position, p, maximum int64) (int64, int64, int64) {
 n := maximum
 if n > v.Debt { n = v.Debt }
 cover := valued(v.Collateral, p)*bps/liquidationBps
 if cover < v.Debt {
  require(n >= cover, "underwater vault must close in full")
  return cover, v.Collateral, v.Debt-cover
 }
 require(v.Debt == n || v.Debt-n >= minDebt, "remaining debt below minimum")
 return n, n*liquidationBps*(unit/bps)/p, 0
}

func Liquidate(cur realm, vault address, amount string) {
 caller := unpaid(cur)
 require(!paused, "liquidation suspended")
 p := freshPrice(time.Now().Unix())
 maxBurn := positive(amount, debtCap)
 v := positions[vault]
 require(caller != vault, "cannot self-liquidate")
 require(v.Debt > 0 && valued(v.Collateral,p)*bps <= v.Debt*liquidationRatio, "vault is not liquidatable")
 burn, out, loss := liquidationQuote(v, p, maxBurn)
 require(out > 0 && out <= v.Collateral, "liquidation amount cannot be settled")
 if burn > 0 { checked(ledger.Burn(caller, burn)) }
 v.Debt -= burn+loss
 v.Collateral -= out
 activeDebt -= burn+loss
 badDebt += loss
 save(vault, v)
 payout(cur, caller, out)
 chain.Emit("Liquidate", "vault", string(vault), "burn", strconv.FormatInt(burn, 10), "ugnot", strconv.FormatInt(out,10), "badDebt", strconv.FormatInt(loss,10))
}

func CoverBadDebt(cur realm, amount string) {
 caller := unpaid(cur)
 n := positive(amount, debtCap)
 require(n <= badDebt, "amount exceeds bad debt")
 checked(ledger.Burn(caller, n))
 badDebt -= n
 chain.Emit("CoverBadDebt", "amount", strconv.FormatInt(n, 10))
}

// GnoSwap uses the canonical registry key <realm>.NUSD, not the token ID.
func TokenKey() string { return tokenKey }

func TotalSupply() int64 { return Token.TotalSupply() }
func BalanceOf(owner address) int64 { return Token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return Token.Allowance(owner, spender) }
func Transfer(cur realm, to address, amount int64) {
 require(cur.IsCurrent(), "invalid realm context")
 checked(ledger.CallerTeller().Transfer(0, cur, to, amount))
}
func Approve(cur realm, spender address, amount int64) {
 require(cur.IsCurrent(), "invalid realm context")
 checked(ledger.CallerTeller().Approve(0, cur, spender, amount))
}
func TransferFrom(cur realm, from, to address, amount int64) {
 require(cur.IsCurrent(), "invalid realm context")
 checked(ledger.CallerTeller().TransferFrom(0, cur, from, to, amount))
}

func GetPosition(owner address) string {
 v := positions[owner]
 return ufmt.Sprintf(`{"collateral":"%d","debt":"%d","balance":"%d"}`,v.Collateral,v.Debt,Token.BalanceOf(owner))
}

func Market() string {
 return ufmt.Sprintf(`{"price":"%d","updatedAt":"%d","maxAge":"%d","cap":"%d","debt":"%d","badDebt":"%d","collateral":"%d","admin":"%s","paused":%t,"totalSupply":"%d"}`,price,updatedAt,maxAge,debtCap,activeDebt,badDebt,lockedCollateral,admin,paused,Token.TotalSupply())
}

func Render(path string) string {
 if path == "market.json" { return Market() }
 return "# Nuxian USD | Onyx prototype\n\nTESTNET ONLY. This token uses a mock price and has no fiat redemption.\n\n```json\n"+Market()+"\n```"
}
