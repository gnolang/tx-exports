// Package ttl_showcase_v1 demonstrates a real multi-vertical Gno Storage Pool
// integration for ephemeral Orderbook orders, Game sessions, and Oracle caches.
// It implements both ttl_v2.Prunable and storage_if.AgedPrunable (O(log N)
// OldestExpiredAt) for Dutch-auction keeper sweeping, and optionally routes
// per-action aUSD protocol fees through storage_grants_v1 or storage_vault_v1.
package ttl_showcase_v1

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/storage_if"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/ttl_v2"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/storage_grants_v1"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/storage_vault_v1"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/ausd_v3/ausd"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

	DefaultMinTTLSec int64 = 30
	DefaultMaxTTLSec int64 = 90 * 86_400 // 90 days
	maxInt64               = uint64(9223372036854775807)
)

type showcasePrunable struct{}

var (
	showcaseSingleton = &showcasePrunable{}

	selfAddr     address
	admin        address
	pendingAdmin address
	paused       bool

	store  = ttl_v2.NewStore(DefaultMinTTLSec, DefaultMaxTTLSec)
	expIdx avl.Tree // padInt64(expiresAt) + ":" + key -> key
	keyExp avl.Tree // key -> expIdxKey (ensures O(log N) OldestExpiredAt even on overwrites)

	boundLeaseID    uint64
	routeFeeAusd    uint64 // optional per-write fee (e.g. 200_000 = 0.20 aUSD)
	useGrantsRouter bool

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
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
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

func padTs(ts int64) string {
	if ts < 0 {
		ts = 0
	}
	s := strconv.FormatInt(ts, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func idxKeyFor(expiresAt int64, fullKey string) string {
	return padTs(expiresAt) + ":" + fullKey
}

func parseIdxExpiresAt(idxKey string) (int64, bool) {
	sep := strings.Index(idxKey, ":")
	if sep <= 0 {
		return 0, false
	}
	v, err := strconv.ParseInt(idxKey[:sep], 10, 64)
	if err != nil {
		return 0, false
	}
	return v, true
}

func putTTLItem(fullKey, payload string, owner address, ttlSec, now int64) (uint64, int64) {
	if prev := keyExp.Get(fullKey); prev != nil {
		expIdx.Remove(prev.(string))
		keyExp.Remove(fullKey)
	}
	estBytes, expiresAt := store.Set(fullKey, payload, owner, ttlSec, now)
	ik := idxKeyFor(expiresAt, fullKey)
	expIdx.Set(ik, fullKey)
	keyExp.Set(fullKey, ik)
	return estBytes, expiresAt
}

func chargeAndRouteFee(cur realm, caller address) uint64 {
	if routeFeeAusd == 0 || boundLeaseID == 0 {
		return 0
	}
	amt := routeFeeAusd
	grc20reg.TransferFrom(0, cur, ausd.RegistryKey, caller, selfAddr, mustInt64(amt))
	if useGrantsRouter {
		grc20reg.Approve(0, cur, ausd.RegistryKey, storage_grants_v1.Address(), mustInt64(amt))
		storage_grants_v1.RouteProtocolRevenue(cross(cur), boundLeaseID, amt)
	} else {
		grc20reg.Approve(0, cur, ausd.RegistryKey, storage_vault_v1.Address(), mustInt64(amt))
		storage_vault_v1.TopUpRentAusd(cross(cur), boundLeaseID, amt)
	}
	totalFeesRouted += amt
	return amt
}

// ---------------------------------------------------------------- Handles & Read API

func Address() address                       { return selfAddr }
func Admin() address                         { return admin }
func IsPaused() bool                         { return paused }
func BoundLeaseID() uint64                   { return boundLeaseID }
func RouteFeeAusd() uint64                   { return routeFeeAusd }
func UseGrantsRouter() bool                  { return useGrantsRouter }
func PrunableHandle() ttl_v2.Prunable        { return showcaseSingleton }
func AgedPrunableHandle() storage_if.AgedPrunable { return showcaseSingleton }

// ---------------------------------------------------------------- Governance & Lease Wiring

func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !newAdmin.IsValid() || newAdmin == admin {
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
	storage_vault_v1.BindPrunable(cross(cur), leaseID, PrunableHandle())
	chain.Emit("ShowcaseBoundToLease", "lease_id", strconv.FormatUint(leaseID, 10))
}

// ---------------------------------------------------------------- Multi-Vertical Ephemeral State API

func PlaceTempOrder(cur realm, orderID, payload string, ttlSec int64) (uint64, int64) {
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if orderID == "" || payload == "" {
		panic(types.ErrInvalidConfig)
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	chargeAndRouteFee(cur, caller)
	estBytes, expiresAt := putTTLItem("orderbook:"+orderID, payload, caller, ttlSec, now)
	totalOrderWrites++
	chain.Emit("ShowcaseOrderPlaced", "id", orderID, "owner", caller.String(), "expires_at", strconv.FormatInt(expiresAt, 10))
	return estBytes, expiresAt
}

func OpenGameSession(cur realm, sessionID, payload string, ttlSec int64) (uint64, int64) {
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if sessionID == "" || payload == "" {
		panic(types.ErrInvalidConfig)
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	chargeAndRouteFee(cur, caller)
	estBytes, expiresAt := putTTLItem("game_session:"+sessionID, payload, caller, ttlSec, now)
	totalGameWrites++
	chain.Emit("ShowcaseGameSessionOpened", "id", sessionID, "owner", caller.String(), "expires_at", strconv.FormatInt(expiresAt, 10))
	return estBytes, expiresAt
}

func CacheOracleSnapshot(cur realm, cacheKey, payload string, ttlSec int64) (uint64, int64) {
	rejectUnexpectedSend(cur)
	if paused {
		panic(types.ErrPaused)
	}
	if cacheKey == "" || payload == "" {
		panic(types.ErrInvalidConfig)
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	chargeAndRouteFee(cur, caller)
	estBytes, expiresAt := putTTLItem("oracle_cache:"+cacheKey, payload, caller, ttlSec, now)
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
	now := time.Now().Unix()
	var keysToPrune []string
	var idxKeysToPrune []string

	expIdx.Iterate("", "", func(ik string, v interface{}) bool {
		if len(keysToPrune) >= maxItems {
			return true
		}
		expAt, ok := parseIdxExpiresAt(ik)
		if !ok || expAt > now {
			return true // sorted ascending: first non-expired ends scan in O(1)
		}
		idxKeysToPrune = append(idxKeysToPrune, ik)
		keysToPrune = append(keysToPrune, v.(string))
		return false
	})

	var pruned uint64
	var freed uint64
	for i, k := range keysToPrune {
		expIdx.Remove(idxKeysToPrune[i])
		keyExp.Remove(k)
		if f, ok := store.Delete(k); ok {
			pruned++
			freed += f
		}
	}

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
	var oldest int64
	var found bool
	expIdx.Iterate("", "", func(ik string, _ interface{}) bool {
		expAt, ok := parseIdxExpiresAt(ik)
		if ok && now >= expAt {
			oldest = expAt
			found = true
		}
		return true // inspect only the smallest timestamp entry: O(log N)
	})
	return oldest, found
}

// ---------------------------------------------------------------- Observability

func ExportShowcaseJSON() string {
	now := time.Now().Unix()
	oldestAt, hasOldest := showcaseSingleton.OldestExpiredAt(now)
	oldestStr := "0"
	if hasOldest {
		oldestStr = strconv.FormatInt(oldestAt, 10)
	}
	return `{"address":"` + selfAddr.String() + `"` +
		`,"paused":` + strconv.FormatBool(paused) +
		`,"bound_lease_id":` + strconv.FormatUint(boundLeaseID, 10) +
		`,"route_fee_ausd":` + strconv.FormatUint(routeFeeAusd, 10) +
		`,"use_grants_router":` + strconv.FormatBool(useGrantsRouter) +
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
	return "# AstroLend TTL Multi-Vertical Showcase (`ttl_showcase_v1`)\n\n" +
		"- Bound Lease ID: `" + strconv.FormatUint(boundLeaseID, 10) + "`\n" +
		"- Active Entries: `" + strconv.FormatUint(store.ActiveCount(now), 10) + "` | Expired Ready for Dutch Sweep: `" + strconv.FormatUint(store.ExpiredCount(now), 10) + "`\n" +
		"- Fees Routed (uaUSD): `" + strconv.FormatUint(totalFeesRouted, 10) + "`\n" +
		"- Pruned Count: `" + strconv.FormatUint(totalPruned, 10) + "` (`" + strconv.FormatUint(totalFreedBytes, 10) + "` bytes)\n"
}
