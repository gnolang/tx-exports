package idox_treasury_v2

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"

	guard "gno.land/p/g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne/guard_v2"
	"gno.land/p/nt/ufmt/v0"
)

type Split struct {
	Label  string
	Target address
	Bps    int64 // out of 10000 (100%)
}

var (
	admin         address
	realmAddr     address
	fw            *guard.Firewall
	splits        []Split
	minSweepUgnot int64
	totalSwept    int64
	sweepCount    int64
)

func init(cur realm) {
	realmAddr = cur.Address()
	admin = cur.Previous().Address()
	if admin == "" {
		admin = cur.Address()
	}
	minSweepUgnot = 1_000_000 // 1 GNOT default floor
	fw = guard.NewFirewall(guard.Limits{
		MaxSinglePayout:  50_000_000,  // 50 GNOT max per sweep
		WindowSpendLimit: 200_000_000, // 200 GNOT rolling 24h cap
		WindowBlocks:     43200,
		CooldownBlocks:   10,
	})
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("unauthorized: treasury admin only")
	}
}

// SetAdmin transfers control (e.g. to dao_station or a multisig realm).
var pendingAdmin address

// SetAdmin initiates a 2-step transfer (kept for backwards compatibility).
func SetAdmin(cur realm, newAdmin address) {
	ProposeAdmin(cur, newAdmin)
}

func ProposeAdmin(cur realm, candidate address) {
	requireAdmin(cur)
	if !candidate.IsValid() {
		panic("invalid admin address")
	}
	pendingAdmin = candidate
}

func CancelAdminTransfer(cur realm) {
	requireAdmin(cur)
	pendingAdmin = ""
}

func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("unauthorized: caller is not pending admin")
	}
	admin = pendingAdmin
	pendingAdmin = ""
}

func Admin() address        { return admin }
func PendingAdmin() address { return pendingAdmin }

// SetSplits configures percentage sleeves in basis points (must sum to 10000).
// Example: labels="grants_pool,eco_reserve,agent_gas", targets="g1...,g1...,g1...", bps="5000,3000,2000"
func SetSplits(cur realm, labelsCSV, targetsCSV, bpsCSV string) {
	requireAdmin(cur)
	labels := strings.Split(labelsCSV, ",")
	targets := strings.Split(targetsCSV, ",")
	bpsStrs := strings.Split(bpsCSV, ",")
	if len(labels) == 0 || len(labels) != len(targets) || len(labels) != len(bpsStrs) {
		panic("mismatched split arrays")
	}

	next := make([]Split, 0, len(labels))
	var sum int64
	for i := range labels {
		lbl := strings.TrimSpace(labels[i])
		tgt := address(strings.TrimSpace(targets[i]))
		bps, err := strconv.ParseInt(strings.TrimSpace(bpsStrs[i]), 10, 64)
		if lbl == "" || !tgt.IsValid() || err != nil || bps <= 0 {
			panic("invalid split entry")
		}
		sum += bps
		next = append(next, Split{Label: lbl, Target: tgt, Bps: bps})
	}
	if sum != 10000 {
		panic("splits must sum to 10000 bps (100%)")
	}
	splits = next
}

func SetMinSweep(cur realm, minUgnot int64) {
	requireAdmin(cur)
	if minUgnot <= 0 {
		panic("minSweepUgnot must be positive")
	}
	minSweepUgnot = minUgnot
}

func SetPaused(cur realm, paused bool) {
	requireAdmin(cur)
	fw.SetPaused(paused)
}

func SetGuardian(cur realm, guardian address) {
	requireAdmin(cur)
	fw.SetGuardian(guardian)
}

func TriggerEmergencyPause(cur realm, durationBlocks int64) int64 {
	caller := cur.Previous().Address()
	return fw.TriggerEmergencyPause(caller, durationBlocks)
}

func UpdateLimits(cur realm, maxSingle, windowLimit, windowBlocks, cooldown int64) {
	requireAdmin(cur)
	fw = guard.NewFirewall(guard.Limits{
		MaxSinglePayout:  maxSingle,
		WindowSpendLimit: windowLimit,
		WindowBlocks:     windowBlocks,
		CooldownBlocks:   cooldown,
	})
}

// Sweep routes the entire accumulated ugnot balance through the guardrails and splits.
func Sweep(cur realm) int64 {
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
	return SweepAmount(cur, bal)
}

// SweepAmount routes a bounded slice of the realm balance (useful if balance > MaxSinglePayout).
func SweepAmount(cur realm, amount int64) int64 {
	if len(splits) == 0 {
		panic("treasury splits not configured")
	}
	if amount < minSweepUgnot {
		panic("balance below min sweep threshold")
	}
	bal := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
	if amount > bal {
		panic("requested amount exceeds treasury balance")
	}

	// Enforce p/guard spend caps, rolling window, cooldown, and pause switch.
	fw.CheckAndRecord(amount)

	rb := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	var sent int64
	for i, s := range splits {
		share := (amount * s.Bps) / 10000
		if i == len(splits)-1 {
			share = amount - sent // assign any integer rounding dust to final sleeve
		}
		if share > 0 {
			rb.SendCoins(cur.Address(), s.Target, chain.Coins{chain.NewCoin("ugnot", share)})
			sent += share
		}
	}

	totalSwept += sent
	sweepCount++
	chain.Emit(
		"treasury_sweep",
		"amount_ugnot", strconv.FormatInt(sent, 10),
		"sweep_count", strconv.FormatInt(sweepCount, 10),
	)
	return sent
}

func Render(path string) string {
	bal := banker.NewReadonlyBanker().GetCoin(realmAddr, "ugnot")

	if path == "json/guard" {
		return fw.RenderJSON()
	}
	if path == "json/state" {
		items := make([]string, 0, len(splits))
		for _, s := range splits {
			items = append(items, ufmt.Sprintf(
				`{"label":"%s","target":"%s","bps":%d}`,
				s.Label, s.Target.String(), s.Bps,
			))
		}
		return ufmt.Sprintf(
			`{"address":"%s","admin":"%s","balance_ugnot":%d,"min_sweep_ugnot":%d,"total_swept_ugnot":%d,"sweep_count":%d,"splits":[%s],"guard":%s}`,
			realmAddr.String(), admin.String(), bal, minSweepUgnot, totalSwept, sweepCount,
			strings.Join(items, ","), fw.RenderJSON(),
		)
	}

	out := "# IDOX x402 Treasury Router\n\n"
	out += ufmt.Sprintf("- **PayTo Address (`-pay-to`):** `%s`\n", realmAddr.String())
	out += ufmt.Sprintf("- **Admin / Governance:** `%s`\n", admin.String())
	out += ufmt.Sprintf("- **Pending Balance:** %d ugnot (Min Sweep: %d ugnot)\n", bal, minSweepUgnot)
	out += ufmt.Sprintf("- **Lifetime Swept:** %d ugnot (%d sweeps)\n\n", totalSwept, sweepCount)
	out += "## Configured Splits\n\n"
	if len(splits) == 0 {
		out += "_No splits configured yet._\n"
	} else {
		for _, s := range splits {
			out += ufmt.Sprintf("- **%s:** `%s` (%.2f%%)\n", s.Label, s.Target.String(), float64(s.Bps)/100.0)
		}
	}
	return out
}
