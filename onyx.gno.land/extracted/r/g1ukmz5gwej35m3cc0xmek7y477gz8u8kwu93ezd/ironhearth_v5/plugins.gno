package ironhearth_v5

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	bossdna "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/bossdna_v5/v1"
	raidmath "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/raidmath_v5/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	MaxRegisteredPlugins = 64
	MinPluginBonusPct    int64 = -35
	MaxPluginBonusPct    int64 = 35
)

// BossPlugin is an open cross-realm contract interface enabling external Gno realms
// to register custom Bosses with deterministic combat modifiers bounded to [-35%, +35%].
type BossPlugin interface {
	PluginName() string
	BossTitle() string
	Archetype() string
	Carapace() string
	Trait() string
	ComputeCounterBonus(classID string, isSpecial bool, bossHPPct int) int64
}

type RegisteredPlugin struct {
	ID           string
	PkgPath      string
	AuthorAddr   address
	Name         string
	Title        string
	Archetype    string
	Carapace     string
	Trait        string
	RegisteredAt int64
	SpawnCount   int
	plugin       BossPlugin
}

var (
	bossPlugins *avl.Tree
	pluginOrder []string
)

func sanitizePluginID(raw string) string {
	norm := strings.ToLower(strings.TrimSpace(raw))
	if len(norm) < 2 || len(norm) > 32 {
		return ""
	}
	for _, r := range norm {
		ok := (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == '_'
		if !ok {
			return ""
		}
	}
	return norm
}

// RegisterBossPlugin registers an external code-realm BossPlugin implementation.
func RegisterBossPlugin(cur realm, pluginID string, plugin BossPlugin) {
	rejectAttachedCoins(cur, "register boss plugin is free: do not attach coins")
	if plugin == nil {
		panic("plugin must not be nil")
	}
	if !cur.Previous().IsCode() || cur.Previous().IsEphemeral() {
		panic("only deployed code realms can register boss plugins")
	}
	if len(pluginOrder) >= MaxRegisteredPlugins {
		panic("plugin registry capacity reached")
	}

	id := sanitizePluginID(pluginID)
	if id == "" {
		panic("invalid pluginID: use 2-32 lowercase alphanumeric, '-' or '_' characters")
	}
	if bossPlugins.Has(id) {
		panic("pluginID already registered")
	}

	arch := strings.ToLower(strings.TrimSpace(plugin.Archetype()))
	if arch != "drake" && arch != "golem" && arch != "lich" && arch != "wyrm" {
		panic("invalid archetype: choose drake, golem, lich, or wyrm")
	}

	// Validate carapace and trait strictly via bossdna before storing.
	bossdna.BuildCustom(plugin.Carapace(), plugin.Trait(), "validator")

	cleanName := sanitizeBossName(plugin.PluginName())
	cleanTitle := sanitizeBossName(plugin.BossTitle())
	pkgPath := cur.Previous().PkgPath()

	rec := &RegisteredPlugin{
		ID:           id,
		PkgPath:      pkgPath,
		AuthorAddr:   cur.Previous().Address(),
		Name:         cleanName,
		Title:        cleanTitle,
		Archetype:    arch,
		Carapace:     strings.ToLower(strings.TrimSpace(plugin.Carapace())),
		Trait:        strings.ToLower(strings.TrimSpace(plugin.Trait())),
		RegisteredAt: runtime.ChainHeight(),
		SpawnCount:   0,
		plugin:       plugin,
	}
	bossPlugins.Set(id, rec)
	pluginOrder = append(pluginOrder, id)

	chain.Emit("BossPluginRegistered",
		"id", id,
		"pkg_path", pkgPath,
		"name", cleanName,
	)
}

// SpawnPluginBoss spawns a registered BossPlugin into the active Custom Siege slot
// using the same Architect Token / Patron Charter GNOT stake escrow rules.
func SpawnPluginBoss(cur realm, pluginID string) {
	if !cur.Previous().IsUserCall() {
		panic("only direct user-call (maketx call) accepted")
	}
	stake := requireSingleUgnotSend(unsafe.OriginSend(), "spawn plugin boss accepts only positive ugnot stake")

	id := sanitizePluginID(pluginID)
	rec, ok := bossPlugins.Get(id).(*RegisteredPlugin)
	if !ok || rec == nil {
		panic("boss plugin not found")
	}

	forgeCustomBossWithPlugin(
		cur.Previous().Address(),
		stake,
		rec.Name,
		rec.Archetype,
		rec.Carapace,
		rec.Trait,
		rec.ID,
		rec.PkgPath,
	)
	boss.Subtitle = rec.Title
	rec.SpawnCount++
	bossPlugins.Set(id, rec)
}

func evalActivePluginBonus(b BossState, classID string, isSpecial bool) (int64, string) {
	if b.PluginID == "" || bossPlugins == nil {
		return 0, ""
	}
	rec, ok := bossPlugins.Get(b.PluginID).(*RegisteredPlugin)
	if !ok || rec == nil || rec.plugin == nil {
		return 0, ""
	}
	hpPct := raidmath.PercentFloor(b.CurrentHP, b.MaxHP)
	raw := rec.plugin.ComputeCounterBonus(classID, isSpecial, hpPct)
	clamped := raidmath.ClampInt64(raw, MinPluginBonusPct, MaxPluginBonusPct)
	return clamped, rec.Name
}

// GetPluginCount returns the number of registered external BossPlugin definitions.
func GetPluginCount() int {
	return len(pluginOrder)
}

// GetPluginsJSON returns a JSON array of all registered BossPlugins.
func GetPluginsJSON() string {
	var sb strings.Builder
	sb.WriteString("[")
	wrote := false
	for _, id := range pluginOrder {
		rec, ok := bossPlugins.Get(id).(*RegisteredPlugin)
		if !ok || rec == nil {
			continue
		}
		if wrote {
			sb.WriteByte(',')
		}
		wrote = true
		sb.WriteString("{")
		sb.WriteString(`"id":` + jsonEscape(rec.ID) + `,`)
		sb.WriteString(`"pkgPath":` + jsonEscape(rec.PkgPath) + `,`)
		sb.WriteString(`"author":` + jsonEscape(rec.AuthorAddr.String()) + `,`)
		sb.WriteString(`"name":` + jsonEscape(rec.Name) + `,`)
		sb.WriteString(`"title":` + jsonEscape(rec.Title) + `,`)
		sb.WriteString(`"archetype":` + jsonEscape(rec.Archetype) + `,`)
		sb.WriteString(`"carapace":` + jsonEscape(rec.Carapace) + `,`)
		sb.WriteString(`"trait":` + jsonEscape(rec.Trait) + `,`)
		sb.WriteString(ufmt.Sprintf(`"registeredAt":%d,`, rec.RegisteredAt))
		sb.WriteString(ufmt.Sprintf(`"spawnCount":%d`, rec.SpawnCount))
		sb.WriteString("}")
	}
	sb.WriteString("]")
	return sb.String()
}
