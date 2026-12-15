package vault

import (
	"chain"
	"chain/runtime"
	"time"

	"gno.land/p/nt/grc20/v0"
	vmath "gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/math/v0"
	"gno.land/p/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/values/v0"
	"gno.land/r/nt/grc20reg/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/claim_escrow/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/deposit_escrow/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_idle/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/strategy_simulated/v0"
	"gno.land/r/g1659xq29p3zahq8kyusvc0qd5jrs9n4cmsge3as/vaultforge/test_asset/vfusd/v0"
)

type request struct {
	id, epoch                                              int64
	kind                                                   string
	controller                                             address
	original, pending, floor, refunded, refundable         int64
	claimShares, claimAssets, claimedShares, claimedAssets int64
	createdAt, createdHeight                               int64
	fulfilled, lastSettledEpoch                            int64
	cancelled                                              bool
}

var asset *grc20.Token
var assetID string
var shares *grc20.Token
var shareLedger *grc20.PrivateLedger
var shareRegistryKey string
var deployer, configAuthority, keeper, guardian address
var initialized, financialLocked, riskPaused bool
var phase = "UNINITIALIZED"
var policyVersion int64 = 1
var epoch, openedAt, cutoffAt int64
var lockedSeed, donatedShares, pendingRedeemShares, depositClaimShares int64
var pendingAssets, fundedClaims int64
var lastRealizedBacking, checkpointHeight int64
var nextRequestID int64
var requests = make(map[int64]*request)
var controllerRequests = make(map[address][]int64)
var batchIDs []int64
var epochControllers = make(map[address]bool)
var controllerCount int
var depositIDs = make(map[address]int64)
var redeemIDs = make(map[address]int64)

func init(cur realm) {
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != vfusd.GetOperator() {
		panic("vault: issuer deployer must initialize package directly")
	}
	deployer = cur.Previous().Address()
	configAuthority, keeper, guardian = deployer, deployer, deployer
	asset, assetID = vfusd.GetToken(), vfusd.GetTokenID()
	shares, shareLedger = grc20.NewToken("VaultForge vault shares", "vfSHARE", values.Decimals, 0, cur)
	shareRegistryKey = grc20reg.Register(cross(cur), shares, "")
}

func Address() address                       { return chain.PackageAddress(values.CorePath) }
func GetAssetID() string                     { return assetID }
func GetShareID() string                     { return shares.ID() }
func GetShareRegistryKey() string            { return shareRegistryKey }
func TotalSupply() int64                     { return shares.TotalSupply() }
func BalanceOf(owner address) int64          { return shares.BalanceOf(owner) }
func Allowance(owner, spender address) int64 { return shares.Allowance(owner, spender) }

func reservedShares() int64 {
	return vmath.Add(vmath.Add(lockedSeed, donatedShares), vmath.Add(pendingRedeemShares, depositClaimShares))
}

// Unsolicited shares sent through the canonical registry can bypass wrappers.
// They become permanently locked donations before the next financial action.
func reconcileShares() {
	actual, expected := shares.BalanceOf(Address()), reservedShares()
	if actual < expected {
		panic("vault: protected share shortfall")
	}
	if actual > expected {
		donatedShares = vmath.Add(donatedShares, vmath.Sub(actual, expected))
		chain.Emit("ShareDonationLocked", "amount", decimal(actual-expected))
	}
}

func begin() {
	if financialLocked {
		panic("vault: financial operation locked")
	}
	financialLocked = true
	reconcileShares()
}

func finish() {
	if shares.BalanceOf(Address()) != reservedShares() || shares.TotalSupply() < reservedShares() {
		panic("vault: share bucket mismatch")
	}
	if pendingAssets != deposit_escrow.Liability() || fundedClaims != claim_escrow.Liability() {
		panic("vault: asset liability mismatch")
	}
	if idleAllocated != strategy_idle.Principal() || simulatedAllocated != strategy_simulated.Principal() {
		panic("vault: allocation mismatch")
	}
	financialLocked = false
}

func requireInitialized() {
	if !initialized {
		panic("vault: not initialized")
	}
}

func requireOpen() {
	requireInitialized()
	if phase != "OPEN" || time.Now().Unix() < openedAt || time.Now().Unix() >= cutoffAt {
		panic("vault: request window closed")
	}
}

func requireAdmission() {
	requireOpen()
	if riskPaused {
		panic("vault: risk paused")
	}
	if !deposit_escrow.IsSolvent() || !claim_escrow.IsSolvent() {
		panic("vault: impaired escrow")
	}
	if activeEstimate() <= 0 {
		panic("vault: active capital insolvent")
	}
}

func Initialize(cur realm) {
	if cur.Previous().Address() != configAuthority {
		panic("vault: config authority only")
	}
	begin()
	if initialized || asset.ID() != assetID || asset.BalanceOf(Address()) != 0 || shares.TotalSupply() != 0 {
		panic("vault: invalid bootstrap state")
	}
	if hasExposure() {
		panic("vault: bootstrap has strategy funds")
	}
	if pendingAssets != 0 || fundedClaims != 0 || deposit_escrow.Liability() != 0 || claim_escrow.Liability() != 0 {
		panic("vault: bootstrap has obligations")
	}
	before := asset.BalanceOf(Address())
	if err := asset.RealmTeller(0, cur).TransferFrom(0, cur, cur.Previous().Address(), Address(), values.Seed); err != nil {
		panic(err)
	}
	if vmath.Sub(asset.BalanceOf(Address()), before) != values.Seed {
		panic("vault: bootstrap receipt mismatch")
	}
	if err := shareLedger.Mint(Address(), values.Seed); err != nil {
		panic(err)
	}
	lockedSeed, lastRealizedBacking = values.Seed, values.Seed
	initialized, phase, epoch = true, "OPEN", 1
	openedAt = time.Now().Unix()
	cutoffAt = vmath.Add(openedAt, values.EpochSeconds)
	checkpointHeight = runtime.ChainHeight()
	finish()
	chain.Emit("VaultInitialized", "epoch", decimal(epoch), "seed", decimal(values.Seed))
}

func getRequest(id int64) *request {
	r := requests[id]
	if r == nil {
		panic("vault: unknown request")
	}
	return r
}

func controlled(cur realm, id int64) *request {
	r := getRequest(id)
	if cur.Previous().Address() != r.controller {
		panic("vault: controller only")
	}
	return r
}

func newRequest(controller address, kind string) *request {
	if !controller.IsValid() || controller == Address() || controller == deposit_escrow.Address() || controller == claim_escrow.Address() {
		panic("vault: invalid controller")
	}
	if !epochControllers[controller] {
		if controllerCount >= values.MaxControllers {
			panic("vault: controller capacity reached")
		}
		epochControllers[controller] = true
		controllerCount++
	}
	if len(batchIDs) >= 2*values.MaxControllers {
		panic("vault: request capacity reached")
	}
	nextRequestID = vmath.Add(nextRequestID, 1)
	r := &request{id: nextRequestID, epoch: epoch, kind: kind, controller: controller, createdAt: time.Now().Unix(), createdHeight: runtime.ChainHeight()}
	requests[r.id] = r
	controllerRequests[controller] = append(controllerRequests[controller], r.id)
	batchIDs = append(batchIDs, r.id)
	return r
}
