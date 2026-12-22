// Package ttl_showcase_v2 implements a hardened multi-vertical Gno Storage Pool
// integration for ephemeral Orderbook orders, Game sessions, and Oracle caches.
// Implements ttl_v2.Prunable and storage_if.AgedPrunable directly via store.OldestExpiredAt.
package ttl_showcase_v3

import (
	"chain"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"time"

	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/nym-astro000/astrolend_beta/storage_if"
	"gno.land/p/nym-astro000/astrolend_beta/ttl_v2"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/r/nym-astro000/astrolend_beta/storage_grants_v3"
	"gno.land/r/nym-astro000/astrolend_beta/storage_vault_v3"
	"gno.land/r/nym-astro000/astrousd_beta/ausd"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"

	DefaultMinTTLSec int64 = 60
	DefaultMaxTTLSec int64 = 90 * 86_400 // 90 days
	MaxKeyLen        int   = 64
	MaxPayloadBytes  int   = 1_024
	MaxEntries       int   = 500
	MaxPruneBatch    int   = 100
	maxInt64               = uint64(9223372036854775807)
)

var (
	ErrKeyTooLong      = errors.New("ttl_showcase_v3: key exceeds MaxKeyLen")
	ErrPayloadTooLarge = errors.New("ttl_showcase_v3: payload exceeds MaxPayloadBytes")
	ErrStoreCapacity   = errors.New("ttl_showcase_v3: showcase entry limit reached")
)

type showcasePrunable struct{}

var (
	showcaseSingleton = &showcasePrunable{}

	selfAddr     address
	admin        address
	pendingAdmin address
	paused       bool

	store = ttl_v2.NewStore(DefaultMinTTLSec, DefaultMaxTTLSec)

	boundLeaseID    uint64
	routeFeeAusd    uint64
	useGrantsRouter bool
	unroutedFeesAusd uint64

	totalOrderWrites uint64
	totalGameWrites  uint64
	totalCacheWrites uint64
	totalPruned      uint64
	totalFreedBytes  uint64
	totalFeesRouted  uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() || deployer == selfAddr {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func mustInt64(v uint64) int64 {
	if v == 0 || v > maxInt64 {
		panic(types.ErrInvalidAmount)
	}
	return int64(v)
}

func validateKeyAndPayload(id, payload string) {
	if id == "" || payload == "" {
		panic(types.ErrInvalidConfig)
	}
	if len(id) > MaxKeyLen {
		panic(ErrKeyTooLong)
	}
	if len(payload) > MaxPayloadBytes {
		panic(ErrPayloadTooLarge)
	}
}

func checkWriteAllowed(fullKey string, owner address, now int64) {
	existing, active := store.Get(fullKey, now)
	if active && existing.Owner.IsValid() && existing.Owner != owner && owner != admin {
		panic(types.ErrUnauthorized)
	}
	if !active && store.TotalEntries() >= MaxEntries {
		// Opportunistically prune a small expired batch before rejecting for capacity
		store.Prune(20, now)
		if store.TotalEntries() >= MaxEntries {
			panic(ErrStoreCapacity)
		}
	}
}

func putTTLItem(fullKey, payload string, owner address, ttlSec, now int64) (uint64, int64) {
	checkWriteAllowed(fullKey, owner, now)
	return store.Set(fullKey, payload, owner, ttlSec, now)
}

func chargeAndRouteFee(cur realm, caller address) uint64 {
	if routeFeeAusd == 0 {
		return 0
	}
	amt := routeFeeAusd
	tok := grc20reg.Get(ausd.RegistryKey)
	if tok == nil {
		panic(types.ErrInvalidConfig)
	}
	pre := tok.BalanceOf(selfAddr)
	grc20reg.TransferFrom(0, cur, ausd.RegistryKey, caller, selfAddr, mustInt64(amt))
	post := tok.BalanceOf(selfAddr)
	if post < pre || uint64(post-pre) != amt {
		panic(types.ErrInvalidAmount)
	}

	if boundLeaseID > 0 && storage_vault_v3.IsLeaseActive(boundLeaseID) {
		if useGrantsRouter {
			target := storage_grants_v3.Address()
			grc20reg.Approve(0, cur, ausd.RegistryKey, target, mustInt64(amt))
			storage_grants_v3.RouteProtocolRevenue(cross(cur), boundLeaseID, amt)
			grc20reg.Approve(0, cur, ausd.RegistryKey, target, 0)
		} else {
			target := storage_vault_v3.Address()
			grc20reg.Approve(0, cur, ausd.RegistryKey, target, mustInt64(amt))
			storage_vault_v3.TopUpRentAusd(cross(cur), boundLeaseID, amt)
			grc20reg.Approve(0, cur, ausd.RegistryKey, target, 0)
		}
		totalFeesRouted += amt
	} else {
		unroutedFeesAusd += amt
	}
	return amt
}

// ---------------------------------------------------------------- Handles & Read API

func Address() address                             { return selfAddr }
func Admin() address                               { return admin }
func PendingAdmin() address                        { return pendingAdmin }
func IsPaused() bool                               { return paused }
func BoundLeaseID() uint64                         { return boundLeaseID }
func RouteFeeAusd() uint64                         { return routeFeeAusd }
func UseGrantsRouter() bool                        { return useGrantsRouter }
func UnroutedFeesAusd() uint64                     { return unroutedFeesAusd }
func PrunableHandle() ttl_v2.Prunable              { return showcaseSingleton }
func AgedPrunableHandle() storage_if.AgedPrunable  { return showcaseSingleton }

// ---------------------------------------------------------------- Governance & Lease Wiring

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !newAdmin.IsValid() || newAdmin == admin || newAdmin == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = newAdmin
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if cur.Previous().Address() != pendingAdmin || !pendingAdmin.IsValid() {
		panic(types.ErrUnauthorized)
	}
	admin = pendingAdmin
	pendingAdmin = ""
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	pendingAdmin = ""
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	paused = p
}

func SetRevenueConfig(cur realm, leaseID, feeAusd uint64, useGrants bool) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	boundLeaseID = leaseID
	routeFeeAusd = feeAusd
	useGrantsRouter = useGrants
	chain.Emit("ShowcaseRevenueConfigured", "lease_id", strconv.FormatUint(leaseID, 10), "fee_ausd", strconv.FormatUint(feeAusd, 10), "use_grants", strconv.FormatBool(useGrants))
}

func BindToVaultLease(cur realm, leaseID uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if leaseID == 0 {
		panic(types.ErrInvalidConfig)
	}
	boundLeaseID = leaseID
	storage_vault_v3.BindPrunable(cross(cur), leaseID, PrunableHandle())
	chain.Emit("ShowcaseBoundToLease", "lease_id", strconv.FormatUint(leaseID, 10))
}

func UnbindFromVaultLease(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if boundLeaseID > 0 && storage_vault_v3.IsLeaseActive(boundLeaseID) {
		storage_vault_v3.UnbindPrunable(cross(cur), boundLeaseID)
	}
	boundLeaseID = 0
}

func WithdrawUnroutedFees(cur realm, to address) uint64 {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !to.IsValid() || to == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	amt := unroutedFeesAusd
	if amt == 0 {
		return 0
	}
	unroutedFeesAusd = 0
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, mustInt64(amt))
	return amt
}

// ---------------------------------------------------------------- Multi-Vertical Ephemeral State API

func PlaceTempOrder(cur realm, orderID, payload string, ttlSec int64) (uint64, int64) {
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	validateKeyAndPayload(orderID, payload)
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	fullKey := "orderbook:" + orderID
	checkWriteAllowed(fullKey, caller, now)
	chargeAndRouteFee(cur, caller)
	estBytes, expiresAt := putTTLItem(fullKey, payload, caller, ttlSec, now)
	totalOrderWrites++
	chain.Emit("ShowcaseOrderPlaced", "id", orderID, "owner", caller.String(), "expires_at", strconv.FormatInt(expiresAt, 10))
	return estBytes, expiresAt
}

func OpenGameSession(cur realm, sessionID, payload string, ttlSec int64) (uint64, int64) {
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	validateKeyAndPayload(sessionID, payload)
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	fullKey := "game_session:" + sessionID
	checkWriteAllowed(fullKey, caller, now)
	chargeAndRouteFee(cur, caller)
	estBytes, expiresAt := putTTLItem(fullKey, payload, caller, ttlSec, now)
	totalGameWrites++
	chain.Emit("ShowcaseGameSessionOpened", "id", sessionID, "owner", caller.String(), "expires_at", strconv.FormatInt(expiresAt, 10))
	return estBytes, expiresAt
}

func CacheOracleSnapshot(cur realm, cacheKey, payload string, ttlSec int64) (uint64, int64) {
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	validateKeyAndPayload(cacheKey, payload)
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	fullKey := "oracle_cache:" + cacheKey
	checkWriteAllowed(fullKey, caller, now)
	chargeAndRouteFee(cur, caller)
	estBytes, expiresAt := putTTLItem(fullKey, payload, caller, ttlSec, now)
	totalCacheWrites++
	chain.Emit("ShowcaseOracleCached", "key", cacheKey, "owner", caller.String(), "expires_at", strconv.FormatInt(expiresAt, 10))
	return estBytes, expiresAt
}

func SeedDemoBatch(cur realm, orderTTL, gameTTL, cacheTTL int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	now := time.Now().Unix()
	tag := strconv.FormatInt(now, 10)
	putTTLItem("orderbook:demo_"+tag, `{"pair":"GNOT/aUSD","side":"bid","px":"2.00"}`, admin, orderTTL, now)
	putTTLItem("game_session:demo_"+tag, `{"room":"arena-01","players":4,"round":7}`, admin, gameTTL, now)
	putTTLItem("oracle_cache:demo_"+tag, `{"feed":"GNOT/USD","usd8":"200000000"}`, admin, cacheTTL, now)
	totalOrderWrites++
	totalGameWrites++
	totalCacheWrites++
}

// ---------------------------------------------------------------- ttl_v2.Prunable & storage_if.AgedPrunable

func (p *showcasePrunable) PruneExpired(_ realm, maxItems int) (uint64, uint64) {
	if maxItems <= 0 {
		maxItems = 50
	}
	if maxItems > MaxPruneBatch {
		maxItems = MaxPruneBatch
	}
	now := time.Now().Unix()
	pruned, freed := store.Prune(maxItems, now)
	totalPruned += pruned
	totalFreedBytes += freed
	if pruned > 0 {
		chain.Emit("ShowcaseExpiredPruned", "pruned", strconv.FormatUint(pruned, 10), "freed_bytes", strconv.FormatUint(freed, 10))
	}
	return pruned, freed
}

func (p *showcasePrunable) ExpiredCount(now int64) uint64 {
	return store.ExpiredCount(now)
}

func (p *showcasePrunable) StatsJSON(now int64) string {
	return store.StatsJSON(now)
}

func (p *showcasePrunable) OldestExpiredAt(now int64) (int64, bool) {
	ts := store.OldestExpiredAt(now)
	return ts, ts > 0
}

// ---------------------------------------------------------------- Observability

func ExportShowcaseJSON() string {
	now := time.Now().Unix()
	oldestAt, hasOldest := showcaseSingleton.OldestExpiredAt(now)
	oldestStr := "0"
	if hasOldest {
		oldestStr = strconv.FormatInt(oldestAt, 10)
	}
	return `{"address":` + strconv.Quote(selfAddr.String()) +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"bound_lease_id":` + strconv.FormatUint(boundLeaseID, 10) +
		`,"route_fee_ausd":` + strconv.FormatUint(routeFeeAusd, 10) +
		`,"use_grants_router":` + strconv.FormatBool(useGrantsRouter) +
		`,"unrouted_fees_ausd":` + strconv.FormatUint(unroutedFeesAusd, 10) +
		`,"total_entries":` + strconv.Itoa(store.TotalEntries()) +
		`,"expired_count":` + strconv.FormatUint(store.ExpiredCount(now), 10) +
		`,"active_count":` + strconv.FormatUint(store.ActiveCount(now), 10) +
		`,"stored_bytes":` + strconv.FormatUint(store.TotalStoredBytes(), 10) +
		`,"oldest_expired_at":` + oldestStr +
		`,"total_order_writes":` + strconv.FormatUint(totalOrderWrites, 10) +
		`,"total_game_writes":` + strconv.FormatUint(totalGameWrites, 10) +
		`,"total_cache_writes":` + strconv.FormatUint(totalCacheWrites, 10) +
		`,"total_pruned":` + strconv.FormatUint(totalPruned, 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(totalFreedBytes, 10) +
		`,"total_fees_routed":` + strconv.FormatUint(totalFeesRouted, 10) + `}`
}

func Render(path string) string {
	_ = path
	now := time.Now().Unix()
	return "# AstroLend TTL Multi-Vertical Showcase v2 (`ttl_showcase_v2`)\n\n" +
		"- Bound Lease ID: `" + strconv.FormatUint(boundLeaseID, 10) + "`\n" +
		"- Active Entries: `" + strconv.FormatUint(store.ActiveCount(now), 10) + "` | Expired Ready for Dutch Sweep: `" + strconv.FormatUint(store.ExpiredCount(now), 10) + "`\n" +
		"- Fees Routed (uaUSD): `" + strconv.FormatUint(totalFeesRouted, 10) + "`\n" +
		"- Pruned Count: `" + strconv.FormatUint(totalPruned, 10) + "` (`" + strconv.FormatUint(totalFreedBytes, 10) + "` bytes)\n"
}
