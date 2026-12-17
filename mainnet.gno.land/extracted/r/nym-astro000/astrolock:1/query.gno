package astrolock

import (
	"strconv"
	"strings"
	"time"

	types "gno.land/p/nym-astro000/astrolock_types"
	"gno.land/p/nt/ufmt/v0"
)

const maxFilteredScan = 500

func GetRealmAddress() string        { return realmAddr.String() }
func GetLockCount() uint64           { return totalLocksCreated }
func GetProtocolFeeUgnot() int64     { return lockFeeUgnot }
func GetAdminAddress() string        { return admin.Owner().String() }
func GetPendingAdminAddress() string { return pendingAdmin.String() }

func GetOverviewJSON() string {
	now := time.Now().Unix()

	return ufmt.Sprintf(
		`{"contractVersion":2,"realmPath":"%s","realmAddress":"%s","admin":"%s","pendingAdmin":"%s","feeCollector":"%s","lockFeeUgnot":%d,"totalProtocolFeesUgnot":%d,"chainTime":%d,"totalLocks":%d,"activeLocks":%d,"activeLPLocks":%d,"activeGRC20Locks":%d,"activeCoinLocks":%d,"infiniteLocks":%d,"unlockableLocks":0,"totalLPLocks":%d,"totalGRC20Locks":%d,"totalCoinLocks":%d,"totalFeesClaimedCount":%d,"adapterCount":%d}`,
		types.EscapeJSON(realmPkgPath),
		types.EscapeJSON(realmAddr.String()),
		types.EscapeJSON(admin.Owner().String()),
		types.EscapeJSON(pendingAdmin.String()),
		types.EscapeJSON(feeCollector.String()),
		lockFeeUgnot,
		totalProtocolFeesUgnot,
		now,
		totalLocksCreated,
		totalActiveLocks,
		activeLPLocks,
		activeGRC20Locks,
		activeCoinLocks,
		activeInfiniteLocks,
		totalLPLocks,
		totalGRC20Locks,
		totalCoinLocks,
		totalFeesClaimedCount,
		adapters.Size(),
	)
}

func GetAdaptersJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	adapters.Iterate("", "", func(key string, val any) bool {
		a := val.(types.PositionAdapter)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(ufmt.Sprintf(
			`{"id":"%s","dexName":"%s","collectionPath":"%s","vaultAddress":"%s"}`,
			types.EscapeJSON(key),
			types.EscapeJSON(a.DEXName()),
			types.EscapeJSON(a.CollectionPath()),
			types.EscapeJSON(a.VaultAddress().String()),
		))
		return false
	})
	b.WriteString("]")
	return b.String()
}

func GetPendingAdaptersJSON() string {
	var b strings.Builder
	b.WriteString("[")
	first := true
	pendingAdapters.Iterate("", "", func(_ string, val any) bool {
		rec := val.(*pendingAdapterRecord)
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString(ufmt.Sprintf(
			`{"id":"%s","dexName":"%s","collectionPath":"%s","vaultAddress":"%s"}`,
			types.EscapeJSON(rec.adapterID),
			types.EscapeJSON(rec.dexName),
			types.EscapeJSON(rec.collectionPath),
			types.EscapeJSON(rec.vaultAddr.String()),
		))
		return false
	})
	b.WriteString("]")
	return b.String()
}

func GetLockJSON(lockID uint64) string {
	l := mustGetLock(lockID)
	return encodeLockJSON(l, time.Now().Unix())
}

func GetLocksJSON(offset int, limit int, filterKind string, filterStatus string) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	now := time.Now().Unix()

	items := make([]*Lock, 0, limit)
	total := locks.Size()

	if filterKind == "" && filterStatus == "" {
		locks.ReverseIterateByOffset(offset, limit, func(_ string, val any) bool {
			items = append(items, val.(*Lock))
			return false
		})
	} else {
		matchedCount := 0
		scanned := 0
		locks.ReverseIterate("", "", func(_ string, val any) bool {
			scanned++
			if scanned > maxFilteredScan {
				return true
			}
			l := val.(*Lock)
			if filterKind != "" && string(l.Kind) != filterKind {
				return false
			}
			st := l.StatusAt(now)
			if filterStatus != "" {
				if filterStatus == "active" {
					if st == types.StatusWithdrawn {
						return false
					}
				} else if string(st) != filterStatus {
					return false
				}
			}
			if matchedCount >= offset && len(items) < limit {
				items = append(items, l)
			}
			matchedCount++
			return false
		})
		total = matchedCount
	}

	var b strings.Builder
	b.WriteString(`{"total":` + strconv.Itoa(total) + `,"chainTime":` + strconv.FormatInt(now, 10) + `,"items":[`)
	for i, l := range items {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(encodeLockJSON(l, now))
	}
	b.WriteString("]}")
	return b.String()
}

func GetLocksByOwnerJSON(ownerAddr string) string {
	return GetLocksByOwnerPaginatedJSON(ownerAddr, 0, 100)
}

func GetLocksByOwnerPaginatedJSON(ownerAddr string, offset int, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	now := time.Now().Unix()
	prefix := ownerAddr + ":"
	found := make([]*Lock, 0, limit)
	total := 0
	ownerLocks.ReverseIterate(prefix, prefix+"\xff", func(_ string, val any) bool {
		if total >= offset && len(found) < limit {
			id := val.(uint64)
			if lv := locks.Get(padID(id)); lv != nil {
				found = append(found, lv.(*Lock))
			}
		}
		total++
		return false
	})

	var b strings.Builder
	b.WriteString(`{"owner":"` + types.EscapeJSON(ownerAddr) + `","total":` + strconv.Itoa(total) + `,"chainTime":` + strconv.FormatInt(now, 10) + `,"items":[`)
	for i, l := range found {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(encodeLockJSON(l, now))
	}
	b.WriteString("]}")
	return b.String()
}

func GetLocksByAssetJSON(assetPath string) string {
	return GetLocksByAssetPaginatedJSON(assetPath, 0, 100)
}

func GetLocksByAssetPaginatedJSON(assetPath string, offset int, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	now := time.Now().Unix()
	prefix := assetPath + ":"
	found := make([]*Lock, 0, limit)
	total := 0
	assetLocks.ReverseIterate(prefix, prefix+"\xff", func(_ string, val any) bool {
		if total >= offset && len(found) < limit {
			id := val.(uint64)
			if lv := locks.Get(padID(id)); lv != nil {
				found = append(found, lv.(*Lock))
			}
		}
		total++
		return false
	})

	var b strings.Builder
	b.WriteString(`{"assetPath":"` + types.EscapeJSON(assetPath) + `","total":` + strconv.Itoa(total) + `,"chainTime":` + strconv.FormatInt(now, 10) + `,"items":[`)
	for i, l := range found {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(encodeLockJSON(l, now))
	}
	b.WriteString("]}")
	return b.String()
}

func safePositionInfo(adapter types.PositionAdapter, tokenID string, fallback types.PositionMeta) (meta types.PositionMeta) {
	meta = fallback
	if adapter == nil {
		return meta
	}
	defer func() {
		if r := recover(); r != nil {
			meta = fallback
		}
	}()
	live := adapter.PositionInfo(tokenID)
	if live.DEXName == "" {
		live.DEXName = fallback.DEXName
	}
	if live.PoolName == "" {
		live.PoolName = fallback.PoolName
	}
	if live.PoolKey == "" {
		live.PoolKey = fallback.PoolKey
	}
	if live.Token0 == "" {
		live.Token0 = fallback.Token0
	}
	if live.Token1 == "" {
		live.Token1 = fallback.Token1
	}
	if live.FeeTier == "" {
		live.FeeTier = fallback.FeeTier
	}
	if live.Liquidity == "" {
		live.Liquidity = fallback.Liquidity
	}
	meta = live
	return meta
}

func encodeLockJSON(l *Lock, now int64) string {
	status := l.StatusAt(now)
	vested := l.VestedAmountAt(now)
	claimable := l.ClaimableAmountAt(now)
	remaining := l.RemainingAmount()

	positionJSON := "null"
	if l.Kind == types.AssetLPPosition {
		var meta types.PositionMeta
		if l.Withdrawn {
			meta = l.positionSnapshot
			meta.Unclaimed0 = "0"
			meta.Unclaimed1 = "0"
		} else {
			var adapter types.PositionAdapter = l.adapter
			if adapter == nil {
				if val := adapters.Get(l.AdapterID); val != nil {
					adapter = val.(types.PositionAdapter)
				}
			}
			meta = safePositionInfo(adapter, l.TokenID, l.positionSnapshot)
		}
		positionJSON = ufmt.Sprintf(
			`{"dexName":"%s","poolName":"%s","poolKey":"%s","token0":"%s","token1":"%s","feeTier":"%s","tickLower":%d,"tickUpper":%d,"liquidity":"%s","unclaimed0":"%s","unclaimed1":"%s","burned":%t}`,
			types.EscapeJSON(meta.DEXName),
			types.EscapeJSON(meta.PoolName),
			types.EscapeJSON(meta.PoolKey),
			types.EscapeJSON(meta.Token0),
			types.EscapeJSON(meta.Token1),
			types.EscapeJSON(meta.FeeTier),
			meta.TickLower,
			meta.TickUpper,
			types.EscapeJSON(meta.Liquidity),
			types.EscapeJSON(meta.Unclaimed0),
			types.EscapeJSON(meta.Unclaimed1),
			meta.Burned,
		)
	}

	return ufmt.Sprintf(
		`{"id":%d,"kind":"%s","status":"%s","owner":"%s","creator":"%s","feeRecipient":"%s","pendingOwner":"%s","adapterId":"%s","assetPath":"%s","tokenId":"%s","tokenName":"%s","tokenSymbol":"%s","tokenDecimals":%d,"amount":"%d","withdrawnAmount":"%d","vestedAmount":"%d","claimableAmount":"%d","remainingAmount":"%d","createdAt":%d,"startTime":%d,"cliffTime":%d,"unlockAt":%d,"isVesting":%t,"infiniteLock":%t,"cooldownSeconds":%d,"cooldownTriggeredAt":%d,"withdrawn":%t,"withdrawnAt":%d,"feeClaimCount":%d,"lastFeeClaimedAt":%d,"lastFeeSummary":"%s","title":"%s","description":"%s","parentLockId":%d,"position":%s}`,
		l.ID,
		string(l.Kind),
		string(status),
		types.EscapeJSON(l.Owner.String()),
		types.EscapeJSON(l.Creator.String()),
		types.EscapeJSON(l.FeeRecipient.String()),
		types.EscapeJSON(l.pendingOwner.String()),
		types.EscapeJSON(l.AdapterID),
		types.EscapeJSON(l.AssetPath),
		types.EscapeJSON(l.TokenID),
		types.EscapeJSON(l.TokenName),
		types.EscapeJSON(l.TokenSymbol),
		l.TokenDecimals,
		l.Amount,
		l.WithdrawnAmount,
		vested,
		claimable,
		remaining,
		l.CreatedAt,
		l.StartTime,
		l.CliffTime,
		l.UnlockAt,
		l.IsVesting,
		l.InfiniteLock,
		l.CooldownSeconds,
		l.CooldownTriggeredAt,
		l.Withdrawn,
		l.WithdrawnAt,
		l.FeeClaimCount,
		l.LastFeeClaimedAt,
		types.EscapeJSON(l.LastFeeSummary),
		types.EscapeJSON(l.Title),
		types.EscapeJSON(l.Description),
		l.ParentLockID,
		positionJSON,
	)
}
