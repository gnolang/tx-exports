package vigil

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// StatsJSON returns protocol-wide accounting metrics as JSON for RPC clients.
func StatsJSON() string {
	var b strings.Builder
	b.WriteString(`{"totalVaultsCreated":`)
	b.WriteString(strconv.FormatUint(totalVaultsCreated, 10))
	b.WriteString(`,"totalVaultsSettled":`)
	b.WriteString(strconv.FormatUint(totalVaultsSettled, 10))
	b.WriteString(`,"totalVaultsClosed":`)
	b.WriteString(strconv.FormatUint(totalVaultsClosed, 10))
	b.WriteString(`,"totalValueLockedUgnot":`)
	b.WriteString(strconv.FormatInt(totalValueLocked, 10))
	b.WriteString(`,"totalDistributedUgnot":`)
	b.WriteString(strconv.FormatInt(totalDistributed, 10))
	b.WriteString(`,"totalKeeperPaidUgnot":`)
	b.WriteString(strconv.FormatInt(totalKeeperPaid, 10))
	b.WriteString(`,"totalCheckIns":`)
	b.WriteString(strconv.FormatUint(totalCheckIns, 10))
	b.WriteString(`,"totalVetoes":`)
	b.WriteString(strconv.FormatUint(totalVetoes, 10))
	b.WriteString(`,"chainTimeUnix":`)
	b.WriteString(strconv.FormatInt(time.Now().Unix(), 10))
	b.WriteString(`}`)
	return b.String()
}

// GetVaultJSON serializes a single vault (including current status and capsule) as JSON.
func GetVaultJSON(id uint64) string {
	rec := get(id)
	if rec == nil {
		return "null"
	}
	return encodeVaultJSON(rec, time.Now().Unix(), true)
}

// ListVaultsJSON returns up to limit vaults (newest first) as a JSON array.
func ListVaultsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	now := time.Now().Unix()

	var b strings.Builder
	b.WriteString(`[`)
	count := 0
	seen := 0
	vaults.ReverseIterate("", "", func(_ string, v any) bool {
		if seen < offset {
			seen++
			return false
		}
		if count >= limit {
			return true
		}
		if count > 0 {
			b.WriteString(`,`)
		}
		b.WriteString(encodeVaultJSON(v.(*VaultRecord), now, false))
		count++
		seen++
		return false
	})
	b.WriteString(`]`)
	return b.String()
}

// ListByOwnerJSON returns all vaults owned by addr as a JSON array.
func ListByOwnerJSON(owner address) string {
	return listByPrefix(byOwner, owner.String()+":")
}

// ListByHeirJSON returns all vaults where addr is a designated heir as a JSON array.
func ListByHeirJSON(heir address) string {
	return listByPrefix(byHeir, heir.String()+":")
}

func listByPrefix(index *avl.Tree, prefix string) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`[`)
	count := 0
	index.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		if !strings.HasPrefix(k, prefix) {
			return true
		}
		idKey := strings.TrimPrefix(k, prefix)
		v := vaults.Get(idKey)
		if v == nil {
			return false
		}
		if count > 0 {
			b.WriteString(`,`)
		}
		b.WriteString(encodeVaultJSON(v.(*VaultRecord), now, false))
		count++
		return count >= 50
	})
	b.WriteString(`]`)
	return b.String()
}

func encodeVaultJSON(rec *VaultRecord, now int64, includeCapsule bool) string {
	sw := rec.Switch
	st := sw.StatusAt(now)
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(strconv.FormatUint(rec.ID, 10))
	b.WriteString(`,"title":`)
	b.WriteString(jsonString(rec.Title))
	b.WriteString(`,"status":`)
	b.WriteString(jsonString(st.String()))
	b.WriteString(`,"progressPct":`)
	b.WriteString(strconv.Itoa(sw.ProgressPct(now)))
	b.WriteString(`,"remainingSec":`)
	b.WriteString(strconv.FormatInt(sw.RemainingSec(now), 10))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonString(sw.Owner.String()))
	b.WriteString(`,"guardian":`)
	b.WriteString(jsonString(sw.Guardian.String()))
	b.WriteString(`,"guardianUsed":`)
	b.WriteString(strconv.FormatBool(sw.GuardianUsed))
	b.WriteString(`,"balanceUgnot":`)
	b.WriteString(strconv.FormatInt(rec.Balance, 10))
	b.WriteString(`,"totalDepositedUgnot":`)
	b.WriteString(strconv.FormatInt(rec.TotalDeposited, 10))
	b.WriteString(`,"heartbeatSec":`)
	b.WriteString(strconv.FormatInt(sw.HeartbeatSec, 10))
	b.WriteString(`,"graceSec":`)
	b.WriteString(strconv.FormatInt(sw.GraceSec, 10))
	b.WriteString(`,"effectiveGraceSec":`)
	b.WriteString(strconv.FormatInt(sw.EffectiveGraceSec(), 10))
	b.WriteString(`,"keeperBps":`)
	b.WriteString(strconv.FormatInt(sw.KeeperBps, 10))
	b.WriteString(`,"createdAt":`)
	b.WriteString(strconv.FormatInt(rec.CreatedAt, 10))
	b.WriteString(`,"lastCheckIn":`)
	b.WriteString(strconv.FormatInt(sw.LastCheckIn, 10))
	b.WriteString(`,"heartbeatDeadline":`)
	b.WriteString(strconv.FormatInt(sw.HeartbeatDeadline(), 10))
	b.WriteString(`,"graceStartedAt":`)
	b.WriteString(strconv.FormatInt(sw.GraceStartedAt, 10))
	b.WriteString(`,"graceDeadline":`)
	b.WriteString(strconv.FormatInt(sw.GraceDeadline(), 10))
	b.WriteString(`,"graceTriggeredBy":`)
	b.WriteString(jsonString(sw.GraceTriggeredBy.String()))
	b.WriteString(`,"settledAt":`)
	b.WriteString(strconv.FormatInt(rec.SettledAt, 10))
	b.WriteString(`,"settledBy":`)
	b.WriteString(jsonString(rec.SettledBy.String()))
	b.WriteString(`,"keeperBountyPaidUgnot":`)
	b.WriteString(strconv.FormatInt(rec.KeeperBountyPaid, 10))
	b.WriteString(`,"hasCapsule":`)
	b.WriteString(strconv.FormatBool(rec.HasCapsule))
	b.WriteString(`,"capsuleBytes":`)
	b.WriteString(strconv.Itoa(rec.CapsuleBytes))
	b.WriteString(`,"capsulePurged":`)
	b.WriteString(strconv.FormatBool(rec.CapsulePurged))
	b.WriteString(`,"shardThreshold":`)
	b.WriteString(strconv.Itoa(rec.ShardThreshold))
	b.WriteString(`,"shardsStored":`)
	b.WriteString(strconv.Itoa(rec.ShardsStored))
	b.WriteString(`,"shardsPurged":`)
	b.WriteString(strconv.Itoa(rec.ShardsPurged))
	b.WriteString(`,"tokens":[`)
	for i, t := range rec.Tokens {
		if i > 0 {
			b.WriteString(`,`)
		}
		b.WriteString(`{"symbol":`)
		b.WriteString(jsonString(t.Symbol))
		b.WriteString(`,"decimals":`)
		b.WriteString(strconv.Itoa(t.Decimals))
		b.WriteString(`,"balance":`)
		b.WriteString(strconv.FormatInt(t.Balance, 10))
		b.WriteString(`}`)
	}
	b.WriteString(`]`)
	if includeCapsule {
		capVal := ""
		if v := capsules.Get(seqid.ID(rec.ID).String()); v != nil {
			capVal = v.(string)
		}
		b.WriteString(`,"capsule":`)
		b.WriteString(jsonString(capVal))
	}
	b.WriteString(`,"heirs":[`)
	for i, h := range sw.Heirs {
		if i > 0 {
			b.WriteString(`,`)
		}
		b.WriteString(`{"addr":`)
		b.WriteString(jsonString(h.Addr.String()))
		b.WriteString(`,"bps":`)
		b.WriteString(strconv.FormatInt(h.Bps, 10))
		b.WriteString(`}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func jsonString(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				const hex = "0123456789abcdef"
				b.WriteByte(hex[c>>4])
				b.WriteByte(hex[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
