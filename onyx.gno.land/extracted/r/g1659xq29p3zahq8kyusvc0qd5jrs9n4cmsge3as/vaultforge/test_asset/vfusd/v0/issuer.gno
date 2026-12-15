package vfusd

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/grc20/v0"
	vaultmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var token *grc20.Token
var ledger *grc20.PrivateLedger
var operator address
var registryKey string
var lifetimeIssued int64
var initialTestIssued int64
var publicIssued = make(map[address]int64)
var lastGrant = make(map[address]int64)

func init(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("vfUSD: issuer must be initialized by direct deployer")
	}
	operator = cur.Previous().Address()
	token, ledger = grc20.NewToken("VaultForge test USD", "vfUSD", values.Decimals, 0, cur)
	registryKey = grc20reg.Register(cross(cur), token, "")
}

func GetToken() *grc20.Token                 { return token }
func GetOperator() address                   { return operator }
func GetTokenID() string                     { return token.ID() }
func GetDecimals() int                       { return token.GetDecimals() }
func GetRegistryKey() string                 { return registryKey }
func TotalSupply() int64                     { return token.TotalSupply() }
func BalanceOf(owner address) int64          { return token.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return token.Allowance(owner, spender) }
func LifetimeIssued() int64                  { return lifetimeIssued }
func InitialTestIssued() int64               { return initialTestIssued }
func PublicIssued(owner address) int64       { return publicIssued[owner] }

func protectedRecipient(recipient address) bool {
	return recipient == chain.PackageAddress(values.CorePath) ||
		recipient == chain.PackageAddress(values.DepositEscrowPath) ||
		recipient == chain.PackageAddress(values.ClaimEscrowPath) ||
		recipient == chain.PackageAddress(values.IdleStrategyPath) ||
		recipient == chain.PackageAddress(values.SimulatedStrategyPath) ||
		recipient == chain.PackageAddress(values.SimulationLossSinkPath)
}

func nextPublicGrant(total, issued, previous, now int64, hadPrevious bool) (int64, int64) {
	if now < 0 || (hadPrevious && (previous < 0 || now < previous || now-previous < values.FaucetCooldown)) {
		panic("vfUSD: faucet cooldown")
	}
	newIssued := vaultmath.Add(issued, values.FaucetGrant)
	newTotal := vaultmath.Add(total, values.FaucetGrant)
	if newIssued > values.PerAddressIssuanceCap || newTotal > values.GlobalIssuanceCap {
		panic("vfUSD: lifetime issuance cap")
	}
	return newTotal, newIssued
}

func nextInitialGrant(total, initial, amount int64) (int64, int64) {
	if amount <= 0 {
		panic("vfUSD: positive issuance required")
	}
	newTotal, newInitial := vaultmath.Add(total, amount), vaultmath.Add(initial, amount)
	if newTotal > values.GlobalIssuanceCap || newInitial > values.InitialTestSubCap {
		panic("vfUSD: initial/test issuance cap")
	}
	return newTotal, newInitial
}

func Faucet(cur realm) {
	recipient := cur.Previous().Address()
	if protectedRecipient(recipient) {
		panic("vfUSD: protected mint recipient")
	}
	now := time.Now().Unix()
	previous, hadPrevious := lastGrant[recipient]
	newTotal, newIssued := nextPublicGrant(lifetimeIssued, publicIssued[recipient], previous, now, hadPrevious)
	if err := ledger.Mint(recipient, values.FaucetGrant); err != nil {
		panic(err)
	}
	lifetimeIssued, publicIssued[recipient], lastGrant[recipient] = newTotal, newIssued, now
	chain.Emit("FaucetGrant", "receiver", string(recipient), "amount", strconv.FormatInt(values.FaucetGrant, 10), "lifetime", strconv.FormatInt(newTotal, 10))
}

// GrantInitial has a fixed recipient: the deployer who must fund the bootstrap
// through an explicit allowance-backed transfer. It cannot mint into custody.
func GrantInitial(cur realm, amount int64) {
	if cur.Previous().Address() != operator {
		panic("vfUSD: operator only")
	}
	newTotal, newInitial := nextInitialGrant(lifetimeIssued, initialTestIssued, amount)
	if protectedRecipient(operator) {
		panic("vfUSD: protected mint recipient")
	}
	if err := ledger.Mint(operator, amount); err != nil {
		panic(err)
	}
	lifetimeIssued, initialTestIssued = newTotal, newInitial
	chain.Emit("InitialTestGrant", "receiver", string(operator), "amount", strconv.FormatInt(amount, 10), "lifetime", strconv.FormatInt(newTotal, 10))
}

func Transfer(cur realm, to address, amount int64) {
	if err := ledger.CallerTeller().Transfer(0, cur, to, amount); err != nil {
		panic(err)
	}
}

func Approve(cur realm, spender address, amount int64) {
	if err := ledger.CallerTeller().Approve(0, cur, spender, amount); err != nil {
		panic(err)
	}
}

func TransferFrom(cur realm, from, to address, amount int64) {
	if err := ledger.CallerTeller().TransferFrom(0, cur, from, to, amount); err != nil {
		panic(err)
	}
}

func GetFaucetViewJSON(controller address) string {
	if !controller.IsValid() {
		panic("vfUSD: invalid controller")
	}
	return "{\"schemaVersion\":1,\"localOnly\":false,\"symbol\":\"vfUSD\",\"decimals\":6,\"testAsset\":true," +
		"\"lifetimeIssued\":\"" + strconv.FormatInt(lifetimeIssued, 10) + "\",\"initialTestIssued\":\"" + strconv.FormatInt(initialTestIssued, 10) +
		"\",\"simulationIssued\":\"" + strconv.FormatInt(simulationIssued, 10) + "\",\"publicIssued\":\"" + strconv.FormatInt(publicIssued[controller], 10) + "\",\"balance\":\"" + strconv.FormatInt(token.BalanceOf(controller), 10) + "\"}"
}

func Render(path string) string {
	return "# vfUSD — local test asset\n\nSix decimals. No dollar backing.\n\nLifetime issued base units: " + strconv.FormatInt(lifetimeIssued, 10)
}
