// Package ironhearth_bosses implements external BossPlugin bosses for Ironhearth Raid,
// demonstrating open cross-realm extensibility and shared bossdna/v1 types.
package ironhearth_bosses_v5

import (
	"strings"

	bossdna "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/bossdna_v5/v1"
	"gno.land/p/nt/ufmt/v0"
	ironhearth "gno.land/r/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/ironhearth_v5"
)

// OnyxTaxCollector punishes Special ability burst above 50% HP,
// but exposes a +25% Arcanist weakness below 50% HP.
type OnyxTaxCollector struct{}

func (OnyxTaxCollector) PluginName() string { return "Onyx Tax Collector" }
func (OnyxTaxCollector) BossTitle() string  { return "Auditor of Unpaid Gas" }
func (OnyxTaxCollector) Archetype() string  { return "golem" }
func (OnyxTaxCollector) Carapace() string   { return bossdna.CarapaceIronplate }
func (OnyxTaxCollector) Trait() string      { return bossdna.TraitRunicDampener }
func (OnyxTaxCollector) ComputeCounterBonus(classID string, isSpecial bool, bossHPPct int) int64 {
	if bossHPPct > 50 && isSpecial {
		return -20
	}
	if bossHPPct <= 50 && classID == bossdna.ClassArcanist {
		return 25
	}
	return 0
}

// EpochClockwarden resists Rogue bursts above 45% HP and rewards Vanguard pressure during Enrage.
type EpochClockwarden struct{}

func (EpochClockwarden) PluginName() string { return "Epoch Clockwarden" }
func (EpochClockwarden) BossTitle() string  { return "Keeper of Block Finality" }
func (EpochClockwarden) Archetype() string  { return "lich" }
func (EpochClockwarden) Carapace() string   { return bossdna.CarapaceNullward }
func (EpochClockwarden) Trait() string      { return bossdna.TraitApexFrenzy }
func (EpochClockwarden) ComputeCounterBonus(classID string, _ bool, bossHPPct int) int64 {
	if bossHPPct > 45 && classID == bossdna.ClassRogue {
		return -15
	}
	if bossHPPct <= 45 && classID == bossdna.ClassVanguard {
		return 20
	}
	return 0
}

// RegisterAll registers both official Chronicle BossPlugins into the Ironhearth Raid arena.
func RegisterAll(cur realm) {
	ironhearth.RegisterBossPlugin(cross(cur), "onyx-tax-collector", OnyxTaxCollector{})
	ironhearth.RegisterBossPlugin(cross(cur), "epoch-clockwarden", EpochClockwarden{})
}

// Render documents the external BossPlugins and live Ironhearth Boss DNA lineage.
func Render(_ string) string {
	g := ironhearth.GetBossGenomeStruct()
	var sb strings.Builder
	sb.WriteString("# Ironhearth Chronicle Boss Plugins\n\n")
	sb.WriteString(ufmt.Sprintf("**Live Ironhearth Genome:** Gen `#%d` (`%s` + `%s`) | Lineage: `%s`\n\n",
		g.Generation, g.CarapaceLabel, g.TraitLabel, bossdna.ShortHash(g.LineageHash)))

	sb.WriteString("| Plugin ID | Name | Title | Archetype | Carapace | Trait |\n")
	sb.WriteString("|---|---|---|---|---|---|\n")
	sb.WriteString("| `onyx-tax-collector` | Onyx Tax Collector | Auditor of Unpaid Gas | `golem` | `ironplate` | `runic_dampener` |\n")
	sb.WriteString("| `epoch-clockwarden` | Epoch Clockwarden | Keeper of Block Finality | `lich` | `nullward` | `apex_frenzy` |\n\n")
	sb.WriteString("Call `RegisterAll()` once from this realm, then any player can summon either boss via `ironhearth.SpawnPluginBoss(pluginID)`.\n")
	return sb.String()
}
