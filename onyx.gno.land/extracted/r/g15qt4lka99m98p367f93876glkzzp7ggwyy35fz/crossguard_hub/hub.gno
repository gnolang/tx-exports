// Package hub is the CrossGuard Ecosystem Registry & Telemetry Command Center.
//
// Any Gno.land CodeRealm protected by `p/crossguard` can self-register via a
// crossing call (`hub.RegisterRealm(cross, ...)`). Because identity is derived
// strictly from `cur.Previous().PkgPath()`, registrations and telemetry events
// are cryptographically unforgeable across realms.
package crossguard_hub

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mdalert/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

const maxGlobalFeed = 40

// RealmProfile stores live security posture for a registered protected Realm.
type RealmProfile struct {
	PkgPath       string
	RealmAddr     address
	DisplayName   string
	Description   string
	MaxPerTx      int64
	MaxPerWindow  int64
	WindowSec     int64
	Paused        bool
	AllowedCount  uint64
	BlockedCount  uint64
	VolumeAllowed int64
	VolumeBlocked int64
	RegisteredAt  int64
	LastUpdatedAt int64
}

// TelemetryEvent records a single cross-realm firewall decision reported by a protected Realm.
type TelemetryEvent struct {
	ID          uint64
	Timestamp   int64
	BlockHeight int64
	RealmPath   string
	RealmName   string
	Allowed     bool
	Reason      string
	CallerClass string
	Amount      int64
	Memo        string
}

var (
	realms             = avl.NewTree() // pkgPath -> *RealmProfile
	feed               = make([]TelemetryEvent, 0)
	nextEventID        uint64
	totalAllowedGlobal uint64
	totalBlockedGlobal uint64
	totalVolAllowed    int64
	totalVolBlocked    int64
	router             *mux.Router
)

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("integrate", renderIntegrate)
	router.HandleFunc("security", renderSecurity)
}

var (
	ErrCodeRealmRequired = errors.New("crossguard_hub: only deployed CodeRealms can register via cross-call")
	ErrRealmNotFound     = errors.New("crossguard_hub: realm not registered")
)

// RegisterRealm registers or updates the calling CodeRealm in CrossGuard Hub.
// Must be called from a deployed CodeRealm via `hub.RegisterRealm(cross(cur), ...)`.
func RegisterRealm(
	cur realm,
	displayName string,
	description string,
	maxPerTx int64,
	maxPerWindow int64,
	windowSec int64,
) error {
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() {
		return ErrCodeRealmRequired
	}
	pkgPath := prev.PkgPath()
	now := time.Now().Unix()

	if strings.TrimSpace(displayName) == "" {
		displayName = pkgPath
	}

	if v := realms.Get(pkgPath); v != nil {
		rp := v.(*RealmProfile)
		rp.DisplayName = displayName
		rp.Description = description
		rp.MaxPerTx = maxPerTx
		rp.MaxPerWindow = maxPerWindow
		rp.WindowSec = windowSec
		rp.LastUpdatedAt = now
	} else {
		rp := &RealmProfile{
			PkgPath:       pkgPath,
			RealmAddr:     prev.Address(),
			DisplayName:   displayName,
			Description:   description,
			MaxPerTx:      maxPerTx,
			MaxPerWindow:  maxPerWindow,
			WindowSec:     windowSec,
			RegisteredAt:  now,
			LastUpdatedAt: now,
		}
		realms.Set(pkgPath, rp)
	}

	chain.Emit(
		"CrossGuardRealmRegistered",
		"realm", pkgPath,
		"name", displayName,
		"max_per_tx", strconv.FormatInt(maxPerTx, 10),
		"max_per_window", strconv.FormatInt(maxPerWindow, 10),
	)
	return nil
}

// RecordTelemetry appends an unforgeable firewall verdict reported by a registered CodeRealm.
func RecordTelemetry(
	cur realm,
	allowed bool,
	reason string,
	callerClass string,
	amount int64,
	paused bool,
	memo string,
) error {
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() {
		return ErrCodeRealmRequired
	}
	pkgPath := prev.PkgPath()
	v := realms.Get(pkgPath)
	if v == nil {
		return ErrRealmNotFound
	}
	rp := v.(*RealmProfile)
	now := time.Now().Unix()
	rp.Paused = paused
	rp.LastUpdatedAt = now

	if allowed {
		rp.AllowedCount++
		totalAllowedGlobal++
		if amount > 0 {
			rp.VolumeAllowed += amount
			totalVolAllowed += amount
		}
	} else {
		rp.BlockedCount++
		totalBlockedGlobal++
		if amount > 0 {
			rp.VolumeBlocked += amount
			totalVolBlocked += amount
		}
	}

	nextEventID++
	ev := TelemetryEvent{
		ID:          nextEventID,
		Timestamp:   now,
		BlockHeight: runtime.ChainHeight(),
		RealmPath:   pkgPath,
		RealmName:   rp.DisplayName,
		Allowed:     allowed,
		Reason:      reason,
		CallerClass: callerClass,
		Amount:      amount,
		Memo:        memo,
	}
	if len(feed) >= maxGlobalFeed {
		copy(feed, feed[1:])
		feed[maxGlobalFeed-1] = ev
	} else {
		feed = append(feed, ev)
	}
	return nil
}

// SetRealmPaused updates the circuit-breaker status of the calling registered CodeRealm.
func SetRealmPaused(cur realm, paused bool) error {
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsEphemeral() {
		return ErrCodeRealmRequired
	}
	v := realms.Get(prev.PkgPath())
	if v == nil {
		return ErrRealmNotFound
	}
	rp := v.(*RealmProfile)
	rp.Paused = paused
	rp.LastUpdatedAt = time.Now().Unix()
	return nil
}

// RegisteredCount returns the number of protected Realms registered in the Hub.
func RegisteredCount() int {
	return realms.Size()
}

// GetRealmProfile returns a copy of a registered Realm's live security profile.
func GetRealmProfile(pkgPath string) (RealmProfile, bool) {
	v := realms.Get(pkgPath)
	if v == nil {
		return RealmProfile{}, false
	}
	return *(v.(*RealmProfile)), true
}

// GetSnapshotJSON returns a compact JSON snapshot for frontend RPC queries (`vm/qeval`).
func GetSnapshotJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"registered_count":`)
	sb.WriteString(strconv.Itoa(realms.Size()))
	sb.WriteString(`,"total_allowed":`)
	sb.WriteString(strconv.FormatUint(totalAllowedGlobal, 10))
	sb.WriteString(`,"total_blocked":`)
	sb.WriteString(strconv.FormatUint(totalBlockedGlobal, 10))
	sb.WriteString(`,"volume_allowed_ugnot":`)
	sb.WriteString(strconv.FormatInt(totalVolAllowed, 10))
	sb.WriteString(`,"volume_blocked_ugnot":`)
	sb.WriteString(strconv.FormatInt(totalVolBlocked, 10))
	sb.WriteString(`,"realms":[`)

	first := true
	realms.Iterate("", "", func(_ string, v any) bool {
		rp := v.(*RealmProfile)
		if !first {
			sb.WriteString(",")
		}
		first = false
		sb.WriteString(`{"pkg_path":`)
		sb.WriteString(strconv.Quote(rp.PkgPath))
		sb.WriteString(`,"display_name":`)
		sb.WriteString(strconv.Quote(rp.DisplayName))
		sb.WriteString(`,"description":`)
		sb.WriteString(strconv.Quote(rp.Description))
		sb.WriteString(`,"max_per_tx":`)
		sb.WriteString(strconv.FormatInt(rp.MaxPerTx, 10))
		sb.WriteString(`,"max_per_window":`)
		sb.WriteString(strconv.FormatInt(rp.MaxPerWindow, 10))
		sb.WriteString(`,"window_sec":`)
		sb.WriteString(strconv.FormatInt(rp.WindowSec, 10))
		sb.WriteString(`,"paused":`)
		sb.WriteString(strconv.FormatBool(rp.Paused))
		sb.WriteString(`,"allowed_count":`)
		sb.WriteString(strconv.FormatUint(rp.AllowedCount, 10))
		sb.WriteString(`,"blocked_count":`)
		sb.WriteString(strconv.FormatUint(rp.BlockedCount, 10))
		sb.WriteString(`,"volume_allowed":`)
		sb.WriteString(strconv.FormatInt(rp.VolumeAllowed, 10))
		sb.WriteString(`,"volume_blocked":`)
		sb.WriteString(strconv.FormatInt(rp.VolumeBlocked, 10))
		sb.WriteString(`}`)
		return false
	})

	sb.WriteString(`],"recent_events":[`)
	firstEv := true
	for i := len(feed) - 1; i >= 0; i-- {
		ev := feed[i]
		if !firstEv {
			sb.WriteString(",")
		}
		firstEv = false
		sb.WriteString(`{"id":`)
		sb.WriteString(strconv.FormatUint(ev.ID, 10))
		sb.WriteString(`,"timestamp":`)
		sb.WriteString(strconv.FormatInt(ev.Timestamp, 10))
		sb.WriteString(`,"height":`)
		sb.WriteString(strconv.FormatInt(ev.BlockHeight, 10))
		sb.WriteString(`,"realm_path":`)
		sb.WriteString(strconv.Quote(ev.RealmPath))
		sb.WriteString(`,"realm_name":`)
		sb.WriteString(strconv.Quote(ev.RealmName))
		sb.WriteString(`,"allowed":`)
		sb.WriteString(strconv.FormatBool(ev.Allowed))
		sb.WriteString(`,"reason":`)
		sb.WriteString(strconv.Quote(ev.Reason))
		sb.WriteString(`,"caller_class":`)
		sb.WriteString(strconv.Quote(ev.CallerClass))
		sb.WriteString(`,"amount":`)
		sb.WriteString(strconv.FormatInt(ev.Amount, 10))
		sb.WriteString(`,"memo":`)
		sb.WriteString(strconv.Quote(ev.Memo))
		sb.WriteString(`}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// Render serves the native gnoweb Markdown Command Center via mux routing.
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString("# CrossGuard — Composable Cross-Realm & Session-Key Policy Firewall\n\n")
	sb.WriteString("[Overview](:) | [Integrate in 5 Lines](:integrate) | [v1.8.1 Security Architecture](:security)\n\n")

	sb.WriteString(mdalert.Alert{
		Type:  mdalert.TypeInfo,
		Title: "ECOSYSTEM SECURITY TELEMETRY",
		Message: ufmt.Sprintf(
			"Protected Realms: **%d** | Allowed Calls: **%d** (`%d ugnot`) | Blocked Threats: **%d** (`%d ugnot` saved)",
			realms.Size(), totalAllowedGlobal, totalVolAllowed, totalBlockedGlobal, totalVolBlocked,
		),
	}.String())
	sb.WriteString("\n\n")

	sb.WriteString("## Registered Protected Realms\n\n")
	if realms.Size() == 0 {
		sb.WriteString("_No protected realms registered yet. Deploy a realm importing `p/crossguard` and call `hub.RegisterRealm(cross, ...)`._\n\n")
	} else {
		tbl := mdtable.Table{Headers: []string{"Realm", "Status", "Per-Tx Cap", "Window Cap", "Allowed / Blocked", "Saved (ugnot)"}}
		realms.Iterate("", "", func(_ string, v any) bool {
			rp := v.(*RealmProfile)
			status := "ACTIVE"
			if rp.Paused {
				status = "PAUSED"
			}
			link := strings.TrimPrefix(rp.PkgPath, runtime.ChainDomain())
			tbl.Append([]string{
				ufmt.Sprintf("[%s](%s)", rp.DisplayName, link),
				status,
				ufmt.Sprintf("%d ugnot", rp.MaxPerTx),
				ufmt.Sprintf("%d / %ds", rp.MaxPerWindow, rp.WindowSec),
				ufmt.Sprintf("%d / %d", rp.AllowedCount, rp.BlockedCount),
				strconv.FormatInt(rp.VolumeBlocked, 10),
			})
			return false
		})
		sb.WriteString(tbl.String())
		sb.WriteString("\n")
	}

	sb.WriteString("## Global Cross-Realm Threat & Audit Feed\n\n")
	if len(feed) == 0 {
		sb.WriteString("_No telemetry events recorded yet._\n")
	} else {
		fTbl := mdtable.Table{Headers: []string{"#", "Verdict", "Protected Realm", "Caller Class", "Amount (ugnot)", "Reason", "Memo"}}
		limit := 15
		shown := 0
		for i := len(feed) - 1; i >= 0 && shown < limit; i-- {
			ev := feed[i]
			verdict := "BLOCKED"
			if ev.Allowed {
				verdict = "ALLOWED"
			}
			fTbl.Append([]string{
				strconv.FormatUint(ev.ID, 10),
				verdict,
				ev.RealmName,
				ev.CallerClass,
				strconv.FormatInt(ev.Amount, 10),
				"`" + ev.Reason + "`",
				ev.Memo,
			})
			shown++
		}
		sb.WriteString(fTbl.String())
	}

	res.Write(sb.String())
}

func renderIntegrate(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString("# Integrate CrossGuard in 5 Lines of Gno\n\n")
	sb.WriteString("[Back to Overview](:) | [v1.8.1 Security Architecture](:security)\n\n")
	sb.WriteString("Import the pure `crossguard` package into any stateful Realm. Your Realm keeps `cur` and `banker` strictly private — zero capability leakage.\n\n")
	sb.WriteString("```go\n")
	sb.WriteString("import \"gno.land/p/g15qt4lka99m98p367f93876glkzzp7ggwyy35fz/crossguard\"\n\n")
	sb.WriteString("var guard = crossguard.NewEngine(\"MyVault\", owner, guardian, crossguard.DefaultAgentPolicy())\n\n")
	sb.WriteString("func Spend(cur realm, to address, amount int64, memo string) {\n")
	sb.WriteString("    dec, err := guard.CheckAndRecord(0, cur, crossguard.Request{\n")
	sb.WriteString("        Action: \"spend\", Recipient: to, Amount: amount, Memo: memo,\n")
	sb.WriteString("    })\n")
	sb.WriteString("    if err != nil {\n")
	sb.WriteString("        panic(string(dec.Reason)) // or return verdict safely without moving coins\n")
	sb.WriteString("    }\n")
	sb.WriteString("    b := banker.NewBanker(banker.BankerTypeRealmSend, cur)\n")
	sb.WriteString("    b.SendCoins(cur.Address(), to, chain.Coins{{Denom: \"ugnot\", Amount: amount}})\n")
	sb.WriteString("}\n")
	sb.WriteString("```\n")
	res.Write(sb.String())
}

func renderSecurity(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString("# Gno v1.8.1 Security Invariants\n\n")
	sb.WriteString("[Back to Overview](:) | [Integrate in 5 Lines](:integrate)\n\n")
	sb.WriteString("1. **Unforgeable Crossing Context (`rlm.IsCurrent()`)**: Non-crossing methods accept `(_ int, rlm realm)` and assert `rlm.IsCurrent()`, matching Gno v1.8.1 `ownable/v0` best practices.\n")
	sb.WriteString("2. **Native Protocol Session Key Guards (`runtime.GetSessionInfo()`)**: Enforces per-session-key spend caps, call limits, expiry checks, and instant Guardian revocation natively on top of Gno v1.8.1 Session Keys.\n")
	sb.WriteString("3. **Ephemeral `MsgRun` Defense (`prev.IsEphemeral()`)**: Distinguishes direct EOA `MsgCall`, ephemeral `/e/` `MsgRun` scripts, and deployed CodeRealms.\n")
	sb.WriteString("4. **Zero Banker Capability Leakage**: CrossGuard never receives or stores a `banker.Banker` or `realm` handle — eliminating persistent-banker bypasses warned about in `chain/banker`.\n")
	sb.WriteString("5. **Dust-DoS-Safe Accounting (`banker.GetCoin`)**: Protected vaults query single-denom `ugnot` via `GetCoin` instead of unbounded `GetCoins`.\n")
	res.Write(sb.String())
}
