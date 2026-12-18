// Package registry manages governance (2-step admin handover), canonical
// module routing, timelocked economic policy parameters, and fail-safe granular
// pause controls for Astro Fun on Gno.land (Onyx testnet target).
//
// Always-exit invariant: SetPaused strictly whitelists entry actions
// ("create", "buy", "arena_enroll", "perp_open"). Exit, claim, burn, and
// reduce-only risk controls can never be paused.
package registry

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	DefaultCreationFeeNormal int64 = 20_000_000     // 20 aUSD (6 decimals)
	DefaultCreationFeePromo  int64 = 5_000_000      // 5 aUSD
	MaxPromoBlocks           int64 = 302_400        // ~7 days @ 2s blocks
	DefaultGradTierStandard  int64 = 25_000_000_000 // 25,000 quote units (6 decimals)
	DefaultGradTierPro       int64 = 50_000_000_000 // 50,000 quote units (6 decimals)
	DefaultGradFeeBps        int64 = 200            // 2.00%
	MaxGradFeeBps            int64 = 500            // 5.00% hard governance cap
	DefaultMinCreatorHolders int64 = 5              // anti-self-farm threshold
	TimelockBlocks           int64 = 43_200         // ~24h @ 2s blocks
)

type feePolicyProposal struct {
	Active            bool
	ExecuteAfter      int64
	CreationFeeNormal int64
	GradFeeBps        int64
	MinCreatorHolders int64
}

var (
	inited       bool
	admin        address
	pendingAdmin address
	treasury     address

	modules avl.Tree // moduleName -> pkgPath string
	paused  avl.Tree // scope -> bool

	creationFeeNormal      int64
	creationFeePromo       int64
	promoEndHeight         int64
	gradTierStandard       int64
	gradTierPro            int64
	gradFeeBps             int64
	minCreatorClaimHolders int64

	queuedPolicy feePolicyProposal
)

// Init sets the initial EOA admin, treasury destination, and default Real-Yield parameters.
func Init(cur realm, treasuryAddr address) {
	if inited {
		panic("registry: already initialized")
	}
	if !cur.Previous().IsUserCall() {
		panic("registry: EOA only")
	}
	if !treasuryAddr.IsValid() {
		panic("registry: invalid treasury address")
	}
	admin = cur.Previous().Address()
	treasury = treasuryAddr
	modules = avl.Tree{}
	paused = avl.Tree{}

	creationFeeNormal = DefaultCreationFeeNormal
	creationFeePromo = DefaultCreationFeePromo
	promoEndHeight = 0
	gradTierStandard = DefaultGradTierStandard
	gradTierPro = DefaultGradTierPro
	gradFeeBps = DefaultGradFeeBps
	minCreatorClaimHolders = DefaultMinCreatorHolders
	queuedPolicy = feePolicyProposal{}
	inited = true

	chain.Emit("RegistryInit", "admin", admin.String(), "treasury", treasury.String())
}

func requireInit() {
	if !inited {
		panic("registry: call Init first")
	}
}

func requireAdmin(cur realm) {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("registry: EOA only")
	}
	if cur.Previous().Address() != admin {
		panic("registry: not admin")
	}
}

func isAllowedPauseScope(scope string) bool {
	switch scope {
	case "create", "buy", "arena_enroll", "perp_open":
		return true
	default:
		return false
	}
}

// ProposeAdmin begins a 2-step admin handover.
func ProposeAdmin(cur realm, newAdmin address) {
	requireAdmin(cur)
	if !newAdmin.IsValid() || newAdmin == admin {
		panic("registry: invalid new admin")
	}
	pendingAdmin = newAdmin
	chain.Emit("ProposeAdmin", "from", admin.String(), "to", newAdmin.String())
}

// AcceptAdmin completes the 2-step admin handover when called by pendingAdmin.
func AcceptAdmin(cur realm) {
	requireInit()
	if !cur.Previous().IsUserCall() {
		panic("registry: EOA only")
	}
	caller := cur.Previous().Address()
	if !pendingAdmin.IsValid() || caller != pendingAdmin {
		panic("registry: not pending admin")
	}
	old := admin
	admin = pendingAdmin
	pendingAdmin = ""
	chain.Emit("AcceptAdmin", "from", old.String(), "to", admin.String())
}

// SetTreasury updates the protocol treasury recipient address.
func SetTreasury(cur realm, next address) {
	requireAdmin(cur)
	if !next.IsValid() {
		panic("registry: invalid treasury")
	}
	treasury = next
	chain.Emit("SetTreasury", "treasury", treasury.String())
}

// SetModule registers a canonical Astro Fun realm path.
func SetModule(cur realm, name, pkgPath string) {
	requireAdmin(cur)
	name = strings.TrimSpace(name)
	pkgPath = strings.TrimSpace(pkgPath)
	if name == "" || len(name) > 32 {
		panic("registry: invalid module name")
	}
	if len(pkgPath) == 0 || len(pkgPath) > 200 || !strings.HasPrefix(pkgPath, "gno.land/") {
		panic("registry: invalid package path")
	}
	modules.Set(name, pkgPath)
	chain.Emit("SetModule", "name", name, "pkg", pkgPath)
}

// GetModule returns the registered package path for a module name, or "".
func GetModule(name string) string {
	requireInit()
	v, ok := modules.Get(name)
	if !ok {
		return ""
	}
	s, _ := v.(string)
	return s
}

// ListModules returns newline-separated "name|path" entries.
func ListModules() string {
	requireInit()
	out := ""
	modules.Iterate("", "", func(key string, value any) bool {
		p, _ := value.(string)
		if out != "" {
			out += "\n"
		}
		out += key + "|" + p
		return false
	})
	return out
}

// SetPaused toggles granular entry circuit breakers; exit/claim flows cannot be paused.
func SetPaused(cur realm, scope string, flag bool) {
	requireAdmin(cur)
	scope = strings.TrimSpace(scope)
	if !isAllowedPauseScope(scope) {
		panic("registry: always-exit invariant forbids pausing scope " + scope)
	}
	paused.Set(scope, flag)
	chain.Emit("SetPaused", "scope", scope, "paused", strconv.FormatBool(flag))
}

// IsPaused reports whether an entry scope is currently paused.
func IsPaused(scope string) bool {
	if !inited {
		return false
	}
	v, ok := paused.Get(scope)
	if !ok {
		return false
	}
	b, _ := v.(bool)
	return b
}

// StartCreationPromo activates a discounted creation fee bounded by MaxPromoBlocks (~7d).
func StartCreationPromo(cur realm, promoFee, durationBlocks int64) {
	requireAdmin(cur)
	if promoFee < 0 || promoFee > creationFeeNormal {
		panic("registry: invalid promo fee")
	}
	if durationBlocks <= 0 || durationBlocks > MaxPromoBlocks {
		panic("registry: promo duration exceeds MaxPromoBlocks")
	}
	creationFeePromo = promoFee
	promoEndHeight = runtime.ChainHeight() + durationBlocks
	chain.Emit("StartCreationPromo", "fee", strconv.FormatInt(promoFee, 10), "endHeight", strconv.FormatInt(promoEndHeight, 10))
}

// EndCreationPromo terminates any active creation promo immediately.
func EndCreationPromo(cur realm) {
	requireAdmin(cur)
	promoEndHeight = 0
	chain.Emit("EndCreationPromo", "height", strconv.FormatInt(runtime.ChainHeight(), 10))
}

// CurrentCreationFee returns the active creation fee in quote smallest units.
func CurrentCreationFee() int64 {
	requireInit()
	if promoEndHeight > 0 && runtime.ChainHeight() < promoEndHeight {
		return creationFeePromo
	}
	return creationFeeNormal
}

// QueueFeePolicy schedules a timelocked update (TimelockBlocks ~24h).
func QueueFeePolicy(cur realm, nextCreationNormal, nextGradFeeBps, nextMinCreatorHolders int64) {
	requireAdmin(cur)
	if nextCreationNormal <= 0 {
		panic("registry: creation fee must be positive")
	}
	if nextGradFeeBps < 0 || nextGradFeeBps > MaxGradFeeBps {
		panic("registry: grad fee exceeds governance cap")
	}
	if nextMinCreatorHolders <= 0 {
		panic("registry: min creator holders must be positive")
	}
	execAfter := runtime.ChainHeight() + TimelockBlocks
	queuedPolicy = feePolicyProposal{
		Active:            true,
		ExecuteAfter:      execAfter,
		CreationFeeNormal: nextCreationNormal,
		GradFeeBps:        nextGradFeeBps,
		MinCreatorHolders: nextMinCreatorHolders,
	}
	chain.Emit("QueueFeePolicy", "executeAfter", strconv.FormatInt(execAfter, 10))
}

// ExecuteFeePolicy applies the queued fee policy once TimelockBlocks have elapsed.
func ExecuteFeePolicy(cur realm) {
	requireAdmin(cur)
	if !queuedPolicy.Active {
		panic("registry: no queued policy")
	}
	if runtime.ChainHeight() < queuedPolicy.ExecuteAfter {
		panic("registry: timelock not elapsed")
	}
	creationFeeNormal = queuedPolicy.CreationFeeNormal
	gradFeeBps = queuedPolicy.GradFeeBps
	minCreatorClaimHolders = queuedPolicy.MinCreatorHolders
	queuedPolicy = feePolicyProposal{}
	chain.Emit("ExecuteFeePolicy", "creationFee", strconv.FormatInt(creationFeeNormal, 10), "gradFeeBps", strconv.FormatInt(gradFeeBps, 10))
}

// IsAdmin checks whether addr is the current active admin.
func IsAdmin(addr address) bool {
	return inited && addr.IsValid() && addr == admin
}

func Admin() address {
	requireInit()
	return admin
}

func PendingAdmin() address {
	requireInit()
	return pendingAdmin
}

func Treasury() address {
	requireInit()
	return treasury
}

func Inited() bool {
	return inited
}

func GradTierTarget(pro bool) int64 {
	requireInit()
	if pro {
		return gradTierPro
	}
	return gradTierStandard
}

func GradFeeBps() int64 {
	requireInit()
	return gradFeeBps
}

func MinCreatorClaimHolders() int64 {
	requireInit()
	return minCreatorClaimHolders
}

func CreationSplitBps() (treasuryBps, arenaBps int64) {
	return 7000, 3000
}

func GradSplitBps() (keeperBps, insuranceBps, treasuryBps int64) {
	return 5000, 3000, 2000
}

func Render(path string) string {
	_ = path
	if !inited {
		return "# Astro Fun Registry\n\n> Not initialized.\n"
	}
	out := "# Astro Fun Registry (`onyx-1` target)\n\n"
	out += "- Admin: `" + admin.String() + "`\n"
	out += "- Treasury: `" + treasury.String() + "`\n"
	out += "- Creation Fee: `" + strconv.FormatInt(CurrentCreationFee(), 10) + "`\n"
	out += "- Graduation Fee (bps): `" + strconv.FormatInt(gradFeeBps, 10) + "`\n"
	out += "- Min Creator Claim Holders: `" + strconv.FormatInt(minCreatorClaimHolders, 10) + "`\n\n"
	out += "## Registered Modules\n\n"
	modules.Iterate("", "", func(key string, value any) bool {
		p, _ := value.(string)
		out += "- **" + key + "**: `" + p + "`\n"
		return false
	})
	return out
}

func resetForTest() {
	inited = false
	admin = ""
	pendingAdmin = ""
	treasury = ""
	modules = avl.Tree{}
	paused = avl.Tree{}
	creationFeeNormal = 0
	creationFeePromo = 0
	promoEndHeight = 0
	gradTierStandard = 0
	gradTierPro = 0
	gradFeeBps = 0
	minCreatorClaimHolders = 0
	queuedPolicy = feePolicyProposal{}
}
