// Package bounty_dutch_v2 implements an escalation-bounded, byte-weighted
// Dutch-Auction Sweeper Bounty Policy (zero-vault-redeploy upgrade via SetBountyPolicy).
// Unlike v1, only the single oldest expired item escalates toward MaxBountyPerItemAusd
// (preventing 1-item batch amplification), and total payout scales down when freedBytes
// falls below pruned * targetBytesPerItem (mitigating tiny-spam-to-drain arbitrage).
package bounty_dutch_v2

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nym-astro000/astrolend_beta/fp"
	"gno.land/p/nym-astro000/astrolend_beta/storage_if"
	"gno.land/p/nym-astro000/astrolend_beta/types"
)

const (
	DefaultFallbackAdminPath = "gno.land/r/nym-astro000/astrolend_beta/governance"

	DefaultGraceSec           int64  = 300
	DefaultRampSec            int64  = 3_600
	DefaultTargetBytesPerItem uint64 = 640 // > ttl_v2 fixed 192B+addr overhead to penalize 1-byte spam (STR-H12)
	MaxGraceSec               int64  = 86_400
	MinRampSec                int64  = 60
	MaxRampSec                int64  = 7 * 86_400
	MinTargetBytesPerItem     uint64 = 32
	MaxTargetBytesPerItem     uint64 = 4_096
)

var (
	selfAddr           address
	admin              address
	pendingAdmin       address
	graceSec           int64  = DefaultGraceSec
	rampSec            int64  = DefaultRampSec
	targetBytesPerItem uint64 = DefaultTargetBytesPerItem
)

type dutchPolicy struct{}

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = chain.PackageAddress(DefaultFallbackAdminPath)
	}
	admin = deployer
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func rejectUnexpectedSend(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidAmount)
	}
}

func Address() address           { return selfAddr }
func Admin() address             { return admin }
func PendingAdmin() address      { return pendingAdmin }
func GraceSec() int64            { return graceSec }
func RampSec() int64             { return rampSec }
func TargetBytesPerItem() uint64 { return targetBytesPerItem }

func PolicyHandle() storage_if.BountyPolicy { return &dutchPolicy{} }

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("BountyPolicyAdminProposed", "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
	rejectUnexpectedSend(cur)
	if !pendingAdmin.IsValid() || cur.Previous().Address() != pendingAdmin {
		panic(types.ErrUnauthorized)
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = address("")
	chain.Emit("BountyPolicyAdminAccepted", "old", old.String(), "new", admin.String())
}

func CancelPendingAdmin(cur realm) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	pendingAdmin = address("")
}

func setParamsInternal(newGraceSec, newRampSec int64, newTargetBytes uint64) {
	if newGraceSec < 0 || newGraceSec > MaxGraceSec || newRampSec < MinRampSec || newRampSec > MaxRampSec {
		panic(types.ErrInvalidConfig)
	}
	if newTargetBytes < MinTargetBytesPerItem || newTargetBytes > MaxTargetBytesPerItem {
		panic(types.ErrInvalidConfig)
	}
	graceSec = newGraceSec
	rampSec = newRampSec
	targetBytesPerItem = newTargetBytes
	chain.Emit(
		"BountyDutchParamsSet",
		"grace_sec", strconv.FormatInt(newGraceSec, 10),
		"ramp_sec", strconv.FormatInt(newRampSec, 10),
		"target_bytes_per_item", strconv.FormatUint(newTargetBytes, 10),
	)
}

func SetParams(cur realm, newGraceSec int64, newRampSec int64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	setParamsInternal(newGraceSec, newRampSec, targetBytesPerItem)
}

func SetParamsFull(cur realm, newGraceSec int64, newRampSec int64, newTargetBytes uint64) {
	assertAdmin(cur)
	rejectUnexpectedSend(cur)
	setParamsInternal(newGraceSec, newRampSec, newTargetBytes)
}

func (p *dutchPolicy) PolicyID() string { return "dutch_v2" }

func QuoteLiveItemBounty(cfg storage_if.BountyConfig, oldestExpiredAt, now int64) uint64 {
	if cfg.BaseBountyPerItemAusd == 0 || cfg.MaxBountySweepAusd == 0 {
		return 0
	}
	maxItem := cfg.MaxBountyPerItemAusd
	if maxItem < cfg.BaseBountyPerItemAusd {
		maxItem = cfg.BaseBountyPerItemAusd
	}
	oldestItem := cfg.BaseBountyPerItemAusd
	if oldestExpiredAt > 0 && now > oldestExpiredAt && maxItem > cfg.BaseBountyPerItemAusd {
		overdue := now - oldestExpiredAt
		if overdue > graceSec {
			elapsed := overdue - graceSec
			if elapsed >= rampSec {
				oldestItem = maxItem
			} else {
				delta := maxItem - cfg.BaseBountyPerItemAusd
				inc, ok := fp.MulDivDown(delta, uint64(elapsed), uint64(rampSec))
				if ok {
					if next, okAdd := fp.AddU64(cfg.BaseBountyPerItemAusd, inc); okAdd {
						oldestItem = fp.MinU64(next, maxItem)
					}
				}
			}
		}
	}
	if oldestItem > cfg.MaxBountySweepAusd {
		return cfg.MaxBountySweepAusd
	}
	return oldestItem
}

func (p *dutchPolicy) QuoteSweepBounty(
	cfg storage_if.BountyConfig,
	pruned uint64,
	freedBytes uint64,
	oldestExpiredAt int64,
	now int64,
) uint64 {
	if pruned == 0 || cfg.BaseBountyPerItemAusd == 0 || cfg.MaxBountySweepAusd == 0 {
		return 0
	}
	// STR-H12 fix: unconditionally return 0 when freedBytes == 0 (never bypass byte scaling for pruned==1).
	if targetBytesPerItem > 0 && freedBytes == 0 {
		return 0
	}
	oldestItem := QuoteLiveItemBounty(cfg, oldestExpiredAt, now)

	var gross uint64
	if pruned == 1 {
		gross = oldestItem
	} else {
		rest, okR := fp.MulU64(pruned-1, cfg.BaseBountyPerItemAusd)
		if !okR {
			gross = cfg.MaxBountySweepAusd
		} else {
			sum, okAdd := fp.AddU64(oldestItem, rest)
			if !okAdd {
				gross = cfg.MaxBountySweepAusd
			} else {
				gross = sum
			}
		}
	}

	if targetBytesPerItem > 0 {
		targetTotal, okT := fp.MulU64(pruned, targetBytesPerItem)
		if okT && targetTotal > 0 && freedBytes < targetTotal {
			scaled, okS := fp.MulDivDown(gross, freedBytes, targetTotal)
			if !okS {
				return 0
			}
			gross = scaled
		}
	}

	if gross > cfg.MaxBountySweepAusd {
		return cfg.MaxBountySweepAusd
	}
	return gross
}

func (p *dutchPolicy) ExportPolicyJSON() string {
	return ExportPolicyJSON()
}

func ExportPolicyJSON() string {
	return `{"policy_id":"dutch_v2","address":` + strconv.Quote(selfAddr.String()) +
		`,"grace_sec":` + strconv.FormatInt(graceSec, 10) +
		`,"ramp_sec":` + strconv.FormatInt(rampSec, 10) +
		`,"target_bytes_per_item":` + strconv.FormatUint(targetBytesPerItem, 10) + `}`
}

func Render(_ string) string {
	return "# AstroLend Dutch-Auction Sweeper Policy (`bounty_dutch_v2`)\n\n" +
		"- Policy ID: `dutch_v2`\n" +
		"- Grace Window: `" + strconv.FormatInt(graceSec, 10) + "s`\n" +
		"- Escalation Ramp: `" + strconv.FormatInt(rampSec, 10) + "s`\n" +
		"- Target Bytes/Item: `" + strconv.FormatUint(targetBytesPerItem, 10) + "`\n"
}
