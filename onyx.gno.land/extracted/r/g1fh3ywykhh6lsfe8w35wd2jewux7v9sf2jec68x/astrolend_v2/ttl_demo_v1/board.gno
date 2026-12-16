// Package ttl_demo_v1 implements "AstroBoard" — a live Gno-native expiring state
// showcase demonstrating gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/ttl paired with storage_pool_v1.
// Ephemeral limit orders, game sessions, and temporary bulletins carry explicit TTLs;
// once expired, permissionless SweepLease() calls physically delete them on-chain
// (bytes_delta < 0), unlocking GNOT storage deposits and earning aUSD sweeper bounties.
package ttl_demo_v1

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/ttl"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v2/storage_pool_v1"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")
	MaxCategoryLen      = 32
	MaxTitleLen         = 80
	MaxPayloadLen       = 2_048
)

type boardPrunable struct{}

func (b *boardPrunable) PruneExpired(cur realm, maxItems int) (uint64, uint64) {
	return PruneExpired(cur, maxItems)
}

func (b *boardPrunable) ExpiredCount(now int64) uint64 {
	return ExpiredCount(now)
}

func (b *boardPrunable) StatsJSON(now int64) string {
	return StatsJSON(now)
}

var (
	selfAddr     address
	admin        address
	store        *ttl.Store
	nextPostID   uint64
	boundLeaseID uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
	store = ttl.NewStore(300, 30*86_400)
}

func Address() address      { return selfAddr }
func Admin() address        { return admin }
func BoundLeaseID() uint64  { return boundLeaseID }
func PrunableHandle() ttl.Prunable { return &boardPrunable{} }

func padPostID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 8 {
		return s
	}
	return strings.Repeat("0", 8-len(s)) + s
}

// PostEphemeral stores an expiring bulletin/order/session entry on-chain.
// Returns the deterministic key e.g. "p-00000001".
func PostEphemeral(cur realm, category, title, payload string, ttlSec int64) string {
	if category == "" || len(category) > MaxCategoryLen || title == "" || len(title) > MaxTitleLen || len(payload) > MaxPayloadLen {
		panic(types.ErrInvalidConfig)
	}
	now := time.Now().Unix()
	caller := cur.Previous().Address()
	nextPostID++
	key := "p-" + padPostID(nextPostID)

	packed := `{"category":` + strconv.Quote(category) +
		`,"title":` + strconv.Quote(title) +
		`,"body":` + strconv.Quote(payload) + `}`

	estBytes, expiresAt := store.Set(key, packed, caller, ttlSec, now)
	chain.Emit(
		"EphemeralEntryPosted",
		"key", key,
		"author", caller.String(),
		"est_bytes", strconv.FormatUint(estBytes, 10),
		"expires_at", strconv.FormatInt(expiresAt, 10),
	)
	return key
}

// PruneExpired physically removes up to maxItems expired AVL entries (bytes_delta < 0).
func PruneExpired(cur realm, maxItems int) (prunedCount uint64, freedBytes uint64) {
	prunedCount, freedBytes = store.Prune(maxItems, time.Now().Unix())
	if prunedCount > 0 {
		chain.Emit(
			"EphemeralStatePruned",
			"caller", cur.Previous().Address().String(),
			"pruned", strconv.FormatUint(prunedCount, 10),
			"freed_bytes", strconv.FormatUint(freedBytes, 10),
		)
	}
	return prunedCount, freedBytes
}

func ExpiredCount(now int64) uint64 {
	return store.ExpiredCount(now)
}

func StatsJSON(now int64) string {
	return store.StatsJSON(now)
}

// BindToStoragePool binds AstroBoard's Prunable handle to a storage_pool_v1 Lease.
func BindToStoragePool(cur realm, leaseID uint64) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
	storage_pool_v1.BindPrunable(cross(cur), leaseID, PrunableHandle())
	boundLeaseID = leaseID
}

// ExportBoardJSON returns live stats and bounded recent entries for off-chain indexers & Web UI.
func ExportBoardJSON() string {
	now := time.Now().Unix()
	exp := store.ExpiredCount(now)
	tot := uint64(store.TotalEntries())
	act := uint64(0)
	if tot > exp {
		act = tot - exp
	}

	entries := store.ListEntries(0, 50)
	var b strings.Builder
	b.WriteString(`{"address":` + strconv.Quote(selfAddr.String()) +
		`,"bound_lease_id":` + strconv.FormatUint(boundLeaseID, 10) +
		`,"total_entries":` + strconv.FormatUint(tot, 10) +
		`,"active_entries":` + strconv.FormatUint(act, 10) +
		`,"expired_entries":` + strconv.FormatUint(exp, 10) +
		`,"stored_bytes":` + strconv.FormatUint(store.TotalStoredBytes(), 10) +
		`,"total_pruned":` + strconv.FormatUint(store.TotalPrunedCount(), 10) +
		`,"total_freed_bytes":` + strconv.FormatUint(store.TotalFreedBytes(), 10) +
		`,"entries":[`)

	for i, e := range entries {
		if i > 0 {
			b.WriteByte(',')
		}
		isExp := now >= e.ExpiresAt
		b.WriteString(`{"key":` + strconv.Quote(e.Key) +
			`,"owner":` + strconv.Quote(e.Owner.String()) +
			`,"payload":` + strconv.Quote(e.Payload) +
			`,"created_at":` + strconv.FormatInt(e.CreatedAt, 10) +
			`,"expires_at":` + strconv.FormatInt(e.ExpiresAt, 10) +
			`,"est_bytes":` + strconv.FormatUint(e.EstBytes, 10) +
			`,"expired":` + strconv.FormatBool(isExp) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func Render(_ string) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("# AstroBoard — Expiring State Showcase (`ttl_demo_v1`)\n\n")
	b.WriteString("- Bound Storage Lease ID: `" + strconv.FormatUint(boundLeaseID, 10) + "`\n")
	b.WriteString("- Active Entries: `" + strconv.FormatUint(store.ActiveCount(now), 10) + "`\n")
	b.WriteString("- Reclaimable Expired Entries: `" + strconv.FormatUint(store.ExpiredCount(now), 10) + "`\n")
	b.WriteString("- Total Pruned: `" + strconv.FormatUint(store.TotalPrunedCount(), 10) + "` (`" + strconv.FormatUint(store.TotalFreedBytes(), 10) + " bytes` freed)\n")
	return b.String()
}
