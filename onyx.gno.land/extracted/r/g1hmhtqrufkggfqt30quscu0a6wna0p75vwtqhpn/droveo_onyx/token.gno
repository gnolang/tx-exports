// DROVEO Onyx Testnet release candidate.
package droveo_onyx

import (
    "errors"
    "chain/runtime"
    "gno.land/p/nt/grc20/v0"
)

const (
    atomicUnit int64 = 1000000
    lifetimeCap int64 = 100000000 * atomicUnit
    genesisAmount int64 = 9712000 * atomicUnit
    scheduledCap int64 = 90288000 * atomicUnit
    targetStart int64 = 1798761600
    testGenesisOwner address = "g1hmhtqrufkggfqt30quscu0a6wna0p75vwtqhpn"
)

var (
    token *grc20.Token
    ledger *grc20.PrivateLedger
    lifetimeMinted int64
    totalBurned int64
    genesisDone bool
)

func init(cur realm) {
    if runtime.ChainID() != "onyx-1" || !cur.IsCurrent() || cur.PkgPath() != "gno.land/r/g1hmhtqrufkggfqt30quscu0a6wna0p75vwtqhpn/droveo_onyx" {
        panic("unexpected DROVEO test chain or realm")
    }
    if !testGenesisOwner.IsValid() || !settlementRolesValid(cur.Address()) {
        panic("invalid DROVEO test roles")
    }
    token, ledger = grc20.NewToken("DROVEO ONYX TEST", "TDROVO", 6, 0, cur)
    if err := mintGenesis(); err != nil { panic(err) }
}

func mintGenesis() error {
    if genesisDone || lifetimeMinted != 0 || token.TotalSupply() != 0 {
        return errors.New("genesis already initialized")
    }
    if genesisAmount <= 0 || genesisAmount > lifetimeCap-lifetimeMinted {
        return errors.New("genesis cap exceeded")
    }
    if err := ledger.Mint(testGenesisOwner, genesisAmount); err != nil { return err }
    lifetimeMinted += genesisAmount
    genesisDone = true
    return nil
}

func GetName() string { return token.GetName() }
func GetSymbol() string { return token.GetSymbol() }
func GetDecimals() int { return token.GetDecimals() }
func TokenID() string { return token.ID() }
func TotalSupply() int64 { return token.TotalSupply() }
func BalanceOf(who address) int64 { return token.BalanceOf(who) }
func Allowance(owner, spender address) int64 { return token.Allowance(owner, spender) }
func LifetimeCap() int64 { return lifetimeCap }
func LifetimeMinted() int64 { return lifetimeMinted }
func TotalBurned() int64 { return totalBurned }
func RemainingLifetimeCapacity() int64 { return lifetimeCap-lifetimeMinted }
func ScheduledCap() int64 { return scheduledCap }
func TargetStartUTC() int64 { return effectiveStartUTC }
func Transfer(cur realm, to address, amount int64) error {
    if amount <= 0 { return errors.New("positive amount required") }
    return ledger.CallerTeller().Transfer(0, cur, to, amount)
}
func Approve(cur realm, spender address, amount int64) error {
    return ledger.CallerTeller().Approve(0, cur, spender, amount)
}
func TransferFrom(cur realm, owner, to address, amount int64) error {
    if amount <= 0 { return errors.New("positive amount required") }
    return ledger.CallerTeller().TransferFrom(0, cur, owner, to, amount)
}
func Burn(cur realm, amount int64) error {
    if !cur.IsCurrent() { return errors.New("invalid realm") }
    if amount <= 0 { return errors.New("positive amount required") }
    if err := ledger.Burn(cur.Previous().Address(), amount); err != nil { return err }
    totalBurned += amount
    return nil
}
