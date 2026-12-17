// Package ttl_demo_v2 implements "AstroBoard v2" — a hardened Gno-native expiring
// state showcase paired with gno.land/p/nym-astro000/astrolend_beta/ttl_v2 and storage_pool_v2.
//
// Security Hardening (vs ttl_demo_v1):
//   - Anti-spam non-refundable posting fee (`postFeeAusd`, default 0.20 aUSD) pulled
//     on PostEphemeral() and routed directly into storage_pool_v2.TopUpRentAusd(),
//     making Sybil sweep-bounty farming economically unprofitable.
//   - Byte-accurate UTF-8 pruning via ttl_v2 (`ExpiredCountCapped` bounded scans).
//   - Two-step ProposeAdmin / AcceptAdmin ownership transfer.
package ttl_demo_v2

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-astro000/astrolend_beta/ttl_v2"
	"gno.land/p/nym-astro000/astrolend_beta/types"
	"gno.land/r/nym-astro000/astrolend_beta/storage_pool_v2"
	"gno.land/r/nym-astro000/astrousd_beta/ausd"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"
	DefaultPostFeeAusd       uint64 = 200_000    // 0.20 aUSD anti-spam rent contribution
	MaxPostFeeAusd           uint64 = 10_000_000 // $10.00 hard cap
	MaxCategoryLen                  = 32
	MaxTitleLen                     = 80
	MaxPayloadLen                   = 2_048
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
	selfAddr         address
	admin            address
	pendingAdmin     address
	store            *ttl_v2.Store
	nextPostID       uint64
	boundLeaseID     uint64
	postFeeAusd      uint64 = DefaultPostFeeAusd
	totalFeesAusd    uint64
	unroutedFeesAusd uint64
)

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
	store = ttl_v2.NewStore(300, 30*86_400)
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func Address() address                { return selfAddr }
func Admin() address                  { return admin }
func BoundLeaseID() uint64            { return boundLeaseID }
func IsLeaseActive() bool             { return boundLeaseID > 0 && storage_pool_v2.IsLeaseActive(boundLeaseID) }
func PostFeeAusd() uint64             { return postFeeAusd }
func PrunableHandle() ttl_v2.Prunable { return &boardPrunable{} }

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func padPostID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 8 {
		return s
	}
	return strings.Repeat("0", 8-len(s)) + s
}

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	admin = pendingAdmin
	pendingAdmin = address("")
}

func SetPostFeeAusd(cur realm, feeAusd uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if feeAusd > MaxPostFeeAusd {
		panic(types.ErrInvalidConfig)
	}
	postFeeAusd = feeAusd
	chain.Emit("BoardPostFeeUpdated", "post_fee_ausd", strconv.FormatUint(feeAusd, 10))
}

// BindToLease binds AstroBoard's ttl_v2.Prunable handle to a storage_pool_v2 lease
// and forwards any pre-collected posting fees into lease rent escrow.
func BindToLease(cur realm, leaseID uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	storage_pool_v2.BindPrunable(cross(cur), leaseID, PrunableHandle())
	boundLeaseID = leaseID
	if unroutedFeesAusd > 0 && leaseID > 0 {
		amt := unroutedFeesAusd
		unroutedFeesAusd = 0
		grc20reg.Approve(0, cur, ausd.RegistryKey, storage_pool_v2.Address(), int64(amt))
		storage_pool_v2.TopUpRentAusd(cross(cur), leaseID, amt)
	}
}

// BindToStoragePool is kept as a backwards-compatible entrypoint alias for BindToLease.
func BindToStoragePool(cur realm, leaseID uint64) {
	BindToLease(cur, leaseID)
}

func UnbindLease(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	// Clear local lease binding cleanly; caller can also detach on storage_pool_v2 if needed.
	if boundLeaseID > 0 && storage_pool_v2.IsLeaseActive(boundLeaseID) {
		revive(func() {
			storage_pool_v2.UnbindPrunable(cross(cur), boundLeaseID)
		})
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
	grc20reg.Transfer(0, cur, ausd.RegistryKey, to, int64(amt))
	return amt
}

// PostEphemeral collects postFeeAusd (forwarded directly into the bound storage lease's
// rent/bounty escrow) and stores an expiring bulletin/order/session entry on-chain.
func PostEphemeral(cur realm, category, title, payload string, ttlSec int64) string {
	rejectUnexpectedSend(cur)
	if category == "" || len(category) > MaxCategoryLen || title == "" || len(title) > MaxTitleLen || len(payload) > MaxPayloadLen {
		panic(types.ErrInvalidConfig)
	}
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic(types.ErrUnauthorized)
	}

	if postFeeAusd > 0 {
		tok := grc20reg.MustGet(ausd.RegistryKey)
		pre := tok.BalanceOf(selfAddr)
		grc20reg.TransferFrom(0, cur, ausd.RegistryKey, caller, selfAddr, int64(postFeeAusd))
		post := tok.BalanceOf(selfAddr)
		if post < pre || uint64(post-pre) != postFeeAusd {
			panic(types.ErrInvalidAmount)
		}
		totalFeesAusd += postFeeAusd
		if boundLeaseID > 0 && storage_pool_v2.IsLeaseActive(boundLeaseID) {
			grc20reg.Approve(0, cur, ausd.RegistryKey, storage_pool_v2.Address(), int64(postFeeAusd))
			storage_pool_v2.TopUpRentAusd(cross(cur), boundLeaseID, postFeeAusd)
		} else {
			unroutedFeesAusd += postFeeAusd
		}
	}

	now := time.Now().Unix()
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
		"fee_ausd", strconv.FormatUint(postFeeAusd, 10),
	)
	return key
}

// PruneExpired physically deletes up to maxItems expired AVL entries (bytes_delta < 0).
func PruneExpired(cur realm, maxItems int) (prunedCount uint64, freedBytes uint64) {
	rejectUnexpectedSend(cur)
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
	exp, _ := store.ExpiredCountCapped(now, ttl_v2.MaxScanCap)
	return exp
}

func StatsJSON(now int64) string {
	return store.StatsJSON(now)
}

func ExportBoardJSON() string {
	now := time.Now().Unix()
	exp, capped := store.ExpiredCountCapped(now, ttl_v2.MaxScanCap)
	tot := uint64(store.TotalEntries())
	act := uint64(0)
	if tot > exp {
		act = tot - exp
	}

	entries := store.ListEntries(0, 50)
	var b strings.Builder
	b.WriteString(`{"address":` + strconv.Quote(selfAddr.String()) +
		`,"bound_lease_id":` + strconv.FormatUint(boundLeaseID, 10) +
		`,"post_fee_ausd":` + strconv.FormatUint(postFeeAusd, 10) +
		`,"total_fees_ausd":` + strconv.FormatUint(totalFeesAusd, 10) +
		`,"total_entries":` + strconv.FormatUint(tot, 10) +
		`,"active_entries":` + strconv.FormatUint(act, 10) +
		`,"expired_entries":` + strconv.FormatUint(exp, 10) +
		`,"expired_capped":` + strconv.FormatBool(capped) +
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
	exp, _ := store.ExpiredCountCapped(now, ttl_v2.MaxScanCap)
	tot := uint64(store.TotalEntries())
	act := uint64(0)
	if tot > exp {
		act = tot - exp
	}
	var b strings.Builder
	b.WriteString("# AstroBoard v2 — Expiring State Showcase (`ttl_demo_v2`)\n\n")
	b.WriteString("- Bound Storage Lease ID: `" + strconv.FormatUint(boundLeaseID, 10) + "`\n")
	b.WriteString("- Anti-Spam Post Fee: `" + strconv.FormatUint(postFeeAusd, 10) + " uaUSD`\n")
	b.WriteString("- Active Entries: `" + strconv.FormatUint(act, 10) + "`\n")
	b.WriteString("- Reclaimable Expired Entries: `" + strconv.FormatUint(exp, 10) + "`\n")
	b.WriteString("- Total Pruned: `" + strconv.FormatUint(store.TotalPrunedCount(), 10) + "` (`" + strconv.FormatUint(store.TotalFreedBytes(), 10) + " bytes` freed)\n")
	return b.String()
}
