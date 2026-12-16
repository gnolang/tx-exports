// Package bounty_dutch_v1 implements a pluggable Dynamic Dutch-Auction Sweeper
// Bounty Policy for storage_vault_v1. Expired entries pay baseBounty during the grace
// window and linearly escalate up to maxBountyPerItem over rampSec, always bounded
// by the lease's MaxBountySweepAusd cap and overflow-safe fixed-point arithmetic.
package bounty_dutch_v1

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/fp"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/storage_if"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrolend_v3/types"
)

const (
	DefaultInitialAdmin = address("g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x")

	DefaultGraceSec int64 = 300   // 5 minutes at base bounty
	DefaultRampSec  int64 = 3_600 // 60 minutes linear ramp to maxBountyPerItem
	MaxGraceSec     int64 = 86_400
	MinRampSec      int64 = 60
	MaxRampSec      int64 = 7 * 86_400
)

var (
	selfAddr     address
	admin        address
	pendingAdmin address
	graceSec     int64 = DefaultGraceSec
	rampSec      int64 = DefaultRampSec
)

type dutchPolicy struct{}

func init(cur realm) {
	selfAddr = cur.Address()
	deployer := cur.Previous().Address()
	if !deployer.IsValid() {
		deployer = DefaultInitialAdmin
	}
	admin = deployer
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(types.ErrUnauthorized)
	}
}

func Address() address      { return selfAddr }
func Admin() address        { return admin }
func PendingAdmin() address { return pendingAdmin }
func GraceSec() int64       { return graceSec }
func RampSec() int64        { return rampSec }

func PolicyHandle() storage_if.BountyPolicy { return &dutchPolicy{} }

func ProposeAdmin(cur realm, candidate address) {
	assertAdmin(cur)
	if !candidate.IsValid() || candidate == selfAddr {
		panic(types.ErrInvalidConfig)
	}
	pendingAdmin = candidate
	chain.Emit("BountyPolicyAdminProposed", "candidate", candidate.String())
}

func AcceptAdmin(cur realm) {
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
	pendingAdmin = address("")
}

func SetParams(cur realm, newGraceSec int64, newRampSec int64) {
	assertAdmin(cur)
	if len(unsafe.OriginSend()) > 0 {
		panic(types.ErrInvalidConfig)
	}
	if newGraceSec < 0 || newGraceSec > MaxGraceSec || newRampSec < MinRampSec || newRampSec > MaxRampSec {
		panic(types.ErrInvalidConfig)
	}
	graceSec = newGraceSec
	rampSec = newRampSec
	chain.Emit("BountyDutchParamsSet", "grace_sec", strconv.FormatInt(newGraceSec, 10), "ramp_sec", strconv.FormatInt(newRampSec, 10))
}

func (p *dutchPolicy) PolicyID() string { return "dutch_v1" }

func (p *dutchPolicy) QuoteSweepBounty(
	cfg storage_if.BountyConfig,
	pruned uint64,
	_ uint64,
	oldestExpiredAt int64,
	now int64,
) uint64 {
	if pruned == 0 || cfg.BaseBountyPerItemAusd == 0 || cfg.MaxBountySweepAusd == 0 {
		return 0
	}
	maxItem := cfg.MaxBountyPerItemAusd
	if maxItem < cfg.BaseBountyPerItemAusd {
		maxItem = cfg.BaseBountyPerItemAusd
	}

	perItem := cfg.BaseBountyPerItemAusd
	if oldestExpiredAt > 0 && now > oldestExpiredAt && maxItem > cfg.BaseBountyPerItemAusd {
		overdue := now - oldestExpiredAt
		if overdue > graceSec {
			elapsed := overdue - graceSec
			if elapsed >= rampSec {
				perItem = maxItem
			} else {
				delta := maxItem - cfg.BaseBountyPerItemAusd
				inc, ok := fp.MulDivDown(delta, uint64(elapsed), uint64(rampSec))
				if ok {
					if next, okAdd := fp.AddU64(cfg.BaseBountyPerItemAusd, inc); okAdd {
						perItem = fp.MinU64(next, maxItem)
					}
				}
			}
		}
	}

	gross, okM := fp.MulU64(pruned, perItem)
	if !okM || gross > cfg.MaxBountySweepAusd {
		return cfg.MaxBountySweepAusd
	}
	return gross
}

func (p *dutchPolicy) ExportPolicyJSON() string {
	return ExportPolicyJSON()
}

func ExportPolicyJSON() string {
	return `{"policy_id":"dutch_v1","address":` + strconv.Quote(selfAddr.String()) +
		`,"grace_sec":` + strconv.FormatInt(graceSec, 10) +
		`,"ramp_sec":` + strconv.FormatInt(rampSec, 10) + `}`
}

func Render(_ string) string {
	return "# AstroLend Dutch-Auction Sweeper Policy (`bounty_dutch_v1`)\n\n" +
		"- Policy ID: `dutch_v1`\n" +
		"- Grace Window: `" + strconv.FormatInt(graceSec, 10) + "s`\n" +
		"- Escalation Ramp: `" + strconv.FormatInt(rampSec, 10) + "s`\n"
}
