package astrolock

import (
	"strconv"
	"strings"
	"time"

	types "gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolock_types"
	"gno.land/p/nt/ufmt/v0"
)

func GetRealmAddress() string   { return realmAddr.String() }
func GetLockCount() uint64      { return totalLocksCreated }
func GetProtocolFeeUgnot() int64 { return lockFeeUgnot }
func GetAdminAddress() string   { return admin.Owner().String() }

func GetOverviewJSON() string {
	now := time.Now().Unix()
	var activeLP, activeGRC20, activeCoin, infiniteCount, unlockableCount uint64

	locks.Iterate("", "", func(_ string, val any) bool {
		l := val.(*Lock)
		st := l.StatusAt(now)
		if st == types.StatusWithdrawn {
			return false
		}
		switch l.Kind {
		case types.AssetLPPosition:
			activeLP++
		case types.AssetGRC20:
			activeGRC20++
		case types.AssetCoin:
			activeCoin++
		}
		if st == types.StatusInfinite {
			infiniteCount++
		}
		if st == types.StatusUnlockable {
			unlockableCount++
		}
		return false
	})

	return ufmt.Sprintf(
		`{"realmPath":"%s","realmAddress":"%s","admin":"%s","feeCollector":"%s","lockFeeUgnot":%d,"chainTime":%d,"totalLocks":%d,"activeLocks":%d,"activeLPLocks":%d,"activeGRC20Locks":%d,"activeCoinLocks":%d,"infiniteLocks":%d,"unlockableLocks":%d,"totalLPLocks":%d,"totalGRC20Locks":%d,"totalCoinLocks":%d,"totalFeesClaimedCount":%d,"adapterCount":%d}`,
		types.EscapeJSON(realmPkgPath),
		types.EscapeJSON(realmAddr.String()),
		types.EscapeJSON(admin.Owner().String()),
		types.EscapeJSON(feeCollector.String()),
		lockFeeUgnot,
		now,
		totalLocksCreated,
		totalActiveLocks,
		activeLP,
		activeGRC20,
		activeCoin,
		infiniteCount,
		unlockableCount,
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
	pendingAdapters.Iterate("", "", func(key string, val any) bool {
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

	matched := make([]*Lock, 0)
	locks.ReverseIterate("", "", func(_ string, val any) bool {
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
		matched = append(matched, l)
		return false
	})

	total := len(matched)
	end := offset + limit
	if offset > total {
		offset = total
	}
	if end > total {
		end = total
	}

	var b strings.Builder
	b.WriteString(`{"total":` + strconv.Itoa(total) + `,"chainTime":` + strconv.FormatInt(now, 10) + `,"items":[`)
	for i := offset; i < end; i++ {
		if i > offset {
			b.WriteString(",")
		}
		b.WriteString(encodeLockJSON(matched[i], now))
	}
	b.WriteString("]}")
	return b.String()
}

func GetLocksByOwnerJSON(ownerAddr string) string {
	now := time.Now().Unix()
	prefix := ownerAddr + ":"
	found := make([]*Lock, 0)
	ownerLocks.ReverseIterate(prefix, prefix+"\xff", func(_ string, val any) bool {
		id := val.(uint64)
		if lv := locks.Get(padID(id)); lv != nil {
			found = append(found, lv.(*Lock))
		}
		return false
	})

	var b strings.Builder
	b.WriteString(`{"owner":"` + types.EscapeJSON(ownerAddr) + `","chainTime":` + strconv.FormatInt(now, 10) + `,"items":[`)
	for i, l := range found {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(encodeLockJSON(l, now))
	}
	b.WriteString("]}")
	return b.String()
}

func encodeLockJSON(l *Lock, now int64) string {
	status := l.StatusAt(now)
	vested := l.VestedAmountAt(now)
	claimable := l.ClaimableAmountAt(now)
	remaining := l.RemainingAmount()

	positionJSON := "null"
	if l.Kind == types.AssetLPPosition {
		if val := adapters.Get(l.AdapterID); val != nil {
			meta := val.(types.PositionAdapter).PositionInfo(l.TokenID)
			positionJSON = ufmt.Sprintf(
				`{"dexName":"%s","poolName":"%s","poolKey":"%s","token0":"%s","token1":"%s","feeTier":"%s","tickLower":%d,"tickUpper":%d,"liquidity":"%s","unclaimed0":"%s","unclaimed1":"%s"}`,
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
			)
		}
	}

	return ufmt.Sprintf(
		`{"id":%d,"kind":"%s","status":"%s","owner":"%s","creator":"%s","feeRecipient":"%s","adapterId":"%s","assetPath":"%s","tokenId":"%s","tokenName":"%s","tokenSymbol":"%s","tokenDecimals":%d,"amount":"%d","withdrawnAmount":"%d","vestedAmount":"%d","claimableAmount":"%d","remainingAmount":"%d","createdAt":%d,"startTime":%d,"cliffTime":%d,"unlockAt":%d,"isVesting":%t,"infiniteLock":%t,"cooldownSeconds":%d,"cooldownTriggeredAt":%d,"withdrawn":%t,"withdrawnAt":%d,"feeClaimCount":%d,"lastFeeClaimedAt":%d,"lastFeeSummary":"%s","title":"%s","description":"%s","parentLockId":%d,"position":%s}`,
		l.ID,
		string(l.Kind),
		string(status),
		types.EscapeJSON(l.Owner.String()),
		types.EscapeJSON(l.Creator.String()),
		types.EscapeJSON(l.FeeRecipient.String()),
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
