// Package bossdna implements Ironhearth Raid's deterministic Dual-Gene Boss evolution,
// cryptographic SHA-256 lineage chaining, and combat modifier evaluation.
package bossdna_v5

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	raidmath "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/raidmath_v5/v1"
	"gno.land/p/nt/ufmt/v0"
)

const (
	ClassVanguard = "vanguard"
	ClassArcanist = "arcanist"
	ClassRogue    = "rogue"

	CarapaceGenesis     = "genesis"
	CarapaceIronplate   = "ironplate"
	CarapaceNullward    = "nullward"
	CarapaceShadowscale = "shadowscale"

	TraitNone          = "none"
	TraitApexFrenzy    = "apex_frenzy"
	TraitRunicDampener = "runic_dampener"
	TraitHardenedHide  = "hardened_hide"

	DefaultEnragePct        = 30
	ApexFrenzyEnragePct     = 45
	DefaultShieldStacks     = 3
	FastKillThreshold       = 5
	SpecialSpamThresholdPct = 60

	// SHA-256 of "ironhearth:bossdna:genesis:v1"
	GenesisLineageHash = "dd412d10bbf0792650e02aa88d0a70939b4aebbb22535d0a5dd15cf395e15d65"
)

type WaveTelemetry struct {
	VanguardDamage int64
	ArcanistDamage int64
	RogueDamage    int64
	BasicDamage    int64
	SpecialDamage  int64
	StrikesToKill  int
}

type Genome struct {
	Active             bool
	Carapace           string
	CarapaceLabel      string
	ResistClass        string
	WeakClass          string
	Trait              string
	TraitLabel         string
	ShieldStacks       int
	MaxShieldStacks    int
	EnrageThresholdPct int
	SrcVanguardPct     int
	SrcArcanistPct     int
	SrcRoguePct        int
	SrcSpecialPct      int
	OriginSummary      string
	Generation         int
	LineageHash        string
}

type ModifierResult struct {
	Damage         int64
	Crit           bool
	ShieldConsumed bool
	ShieldBroken   bool
	Tags           []string
}

func sha256Hex(raw string) string {
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:])
}

func computeEvolutionHash(prevHash string, prevWave, generation int, carapace, trait string, vPct, aPct, rPct, specPct, strikes int) string {
	if prevHash == "" {
		prevHash = GenesisLineageHash
	}
	payload := prevHash + "|" +
		strconv.Itoa(prevWave) + "|" +
		strconv.Itoa(generation) + "|" +
		carapace + "|" +
		trait + "|" +
		strconv.Itoa(vPct) + "|" +
		strconv.Itoa(aPct) + "|" +
		strconv.Itoa(rPct) + "|" +
		strconv.Itoa(specPct) + "|" +
		strconv.Itoa(strikes)
	return sha256Hex(payload)
}

// Genesis returns the baseline Wave 1 Genome anchored at GenesisLineageHash.
func Genesis() Genome {
	return Genome{
		Active:             false,
		Carapace:           CarapaceGenesis,
		CarapaceLabel:      "Genesis Strain",
		ResistClass:        "",
		WeakClass:          "",
		Trait:              TraitNone,
		TraitLabel:         "Baseline",
		ShieldStacks:       0,
		MaxShieldStacks:    0,
		EnrageThresholdPct: DefaultEnragePct,
		SrcVanguardPct:     0,
		SrcArcanistPct:     0,
		SrcRoguePct:        0,
		SrcSpecialPct:      0,
		OriginSummary:      "Genesis Strain: Recording Attack DNA",
		Generation:         0,
		LineageHash:        GenesisLineageHash,
	}
}

// ClassPcts computes overflow-safe floored percentages summing to 100 when total > 0.
func ClassPcts(tel WaveTelemetry) (int, int, int) {
	totalClass := tel.VanguardDamage + tel.ArcanistDamage + tel.RogueDamage
	if totalClass <= 0 {
		return 0, 0, 0
	}
	vPct := int(raidmath.MulDiv(tel.VanguardDamage, 100, totalClass))
	aPct := int(raidmath.MulDiv(tel.ArcanistDamage, 100, totalClass))
	rPct := 100 - vPct - aPct
	if rPct < 0 {
		rPct = 0
	}
	return vPct, aPct, rPct
}

// SpecialPct computes the percentage of wave damage dealt by Special abilities.
func SpecialPct(tel WaveTelemetry) int {
	totalAct := tel.BasicDamage + tel.SpecialDamage
	if totalAct <= 0 {
		return 0
	}
	return int(raidmath.MulDiv(tel.SpecialDamage, 100, totalAct))
}

// Evolve deterministically mutates the next boss Genome from combat telemetry
// using symmetric tie-breaking (Vanguard > Arcanist > Rogue) and chained SHA-256 lineage.
func Evolve(prevWave int, prevGen int, prevHash string, tel WaveTelemetry) Genome {
	totalClass := tel.VanguardDamage + tel.ArcanistDamage + tel.RogueDamage
	if totalClass <= 0 {
		return Genesis()
	}

	vPct, aPct, rPct := ClassPcts(tel)
	specPct := SpecialPct(tel)

	// Deterministic tie-break order: Vanguard > Arcanist > Rogue.
	carapace := CarapaceIronplate
	carapaceLabel := "Ironplate"
	resistClass := ClassVanguard
	weakClass := ClassArcanist
	if tel.ArcanistDamage > tel.VanguardDamage && tel.ArcanistDamage >= tel.RogueDamage {
		carapace = CarapaceNullward
		carapaceLabel = "Nullward"
		resistClass = ClassArcanist
		weakClass = ClassRogue
	} else if tel.RogueDamage > tel.VanguardDamage && tel.RogueDamage > tel.ArcanistDamage {
		carapace = CarapaceShadowscale
		carapaceLabel = "Shadowscale"
		resistClass = ClassRogue
		weakClass = ClassVanguard
	}

	trait := TraitHardenedHide
	traitLabel := "Hardened Hide"
	shieldStacks := 0
	maxShieldStacks := 0
	enrageThresh := DefaultEnragePct
	if tel.StrikesToKill > 0 && tel.StrikesToKill <= FastKillThreshold {
		trait = TraitApexFrenzy
		traitLabel = "Apex Frenzy"
		enrageThresh = ApexFrenzyEnragePct
	} else if specPct >= SpecialSpamThresholdPct {
		trait = TraitRunicDampener
		traitLabel = "Runic Dampener"
		shieldStacks = DefaultShieldStacks
		maxShieldStacks = DefaultShieldStacks
	}

	gen := prevGen + 1
	lineageHash := computeEvolutionHash(prevHash, prevWave, gen, carapace, trait, vPct, aPct, rPct, specPct, tel.StrikesToKill)

	return Genome{
		Active:             true,
		Carapace:           carapace,
		CarapaceLabel:      carapaceLabel,
		ResistClass:        resistClass,
		WeakClass:          weakClass,
		Trait:              trait,
		TraitLabel:         traitLabel,
		ShieldStacks:       shieldStacks,
		MaxShieldStacks:    maxShieldStacks,
		EnrageThresholdPct: enrageThresh,
		SrcVanguardPct:     vPct,
		SrcArcanistPct:     aPct,
		SrcRoguePct:        rPct,
		SrcSpecialPct:      specPct,
		OriginSummary:      ufmt.Sprintf("Adapted from W%d (%d%% V / %d%% A / %d%% R, %d%% Special)", prevWave, vPct, aPct, rPct, specPct),
		Generation:         gen,
		LineageHash:        lineageHash,
	}
}

// BuildCustom validates and constructs a player-forged custom Boss Genome.
func BuildCustom(carapace, trait, creatorSign string) Genome {
	c := strings.ToLower(strings.TrimSpace(carapace))
	var carapaceLabel, resistClass, weakClass string
	switch c {
	case CarapaceIronplate:
		carapaceLabel = "Ironplate"
		resistClass = ClassVanguard
		weakClass = ClassArcanist
	case CarapaceNullward:
		carapaceLabel = "Nullward"
		resistClass = ClassArcanist
		weakClass = ClassRogue
	case CarapaceShadowscale:
		carapaceLabel = "Shadowscale"
		resistClass = ClassRogue
		weakClass = ClassVanguard
	default:
		panic("invalid carapace: choose ironplate, nullward, or shadowscale")
	}

	t := strings.ToLower(strings.TrimSpace(trait))
	var traitLabel string
	shieldStacks := 0
	maxShields := 0
	enrageThresh := DefaultEnragePct
	switch t {
	case TraitRunicDampener:
		traitLabel = "Runic Dampener"
		shieldStacks = DefaultShieldStacks
		maxShields = DefaultShieldStacks
	case TraitHardenedHide:
		traitLabel = "Hardened Hide"
	case TraitApexFrenzy:
		traitLabel = "Apex Frenzy"
		enrageThresh = ApexFrenzyEnragePct
	default:
		panic("invalid trait: choose runic_dampener, hardened_hide, or apex_frenzy")
	}

	return Genome{
		Active:             true,
		Carapace:           c,
		CarapaceLabel:      carapaceLabel,
		ResistClass:        resistClass,
		WeakClass:          weakClass,
		Trait:              t,
		TraitLabel:         traitLabel,
		ShieldStacks:       shieldStacks,
		MaxShieldStacks:    maxShields,
		EnrageThresholdPct: enrageThresh,
		OriginSummary:      "Forged by " + creatorSign,
		Generation:         1,
		LineageHash:        sha256Hex("custom|" + c + "|" + t + "|" + creatorSign),
	}
}

// IsEnraged checks whether currentHP is within the Genome's Enrage threshold without int64 overflow.
func IsEnraged(maxHP, currentHP int64, g Genome) bool {
	if maxHP <= 0 || currentHP <= 0 {
		return false
	}
	thresh := g.EnrageThresholdPct
	if thresh <= 0 {
		thresh = DefaultEnragePct
	}
	if thresh >= 100 {
		return true
	}
	return currentHP <= raidmath.MulDiv(maxHP, int64(thresh), 100)
}

// ApplyModifiers applies Carapace and Trait combat modifiers to baseDmg and returns
// the updated Genome (e.g. decremented ShieldStacks) and ModifierResult.
func ApplyModifiers(g Genome, classID string, isSpecial bool, baseDmg int64) (Genome, ModifierResult) {
	res := ModifierResult{Damage: baseDmg}
	if !g.Active {
		return g, res
	}

	dmg := baseDmg
	if classID == g.ResistClass {
		dmg = (dmg * 65) / 100
		res.Tags = append(res.Tags, g.CarapaceLabel+" -35%")
	} else if classID == g.WeakClass {
		dmg = (dmg * 135) / 100
		res.Crit = true
		res.Tags = append(res.Tags, "Counter +35%")
	}

	if g.Trait == TraitRunicDampener && g.ShieldStacks > 0 {
		if isSpecial {
			dmg = (dmg * 75) / 100
			res.Tags = append(res.Tags, "Dampened -25%")
		} else {
			dmg = (dmg * 130) / 100
			g.ShieldStacks--
			res.Crit = true
			res.ShieldConsumed = true
			if g.ShieldStacks == 0 {
				res.ShieldBroken = true
				res.Tags = append(res.Tags, "Armor Crack +30% [SHIELD BROKEN]")
			} else {
				res.Tags = append(res.Tags, "Armor Crack +30%")
			}
		}
	} else if g.Trait == TraitHardenedHide {
		if !isSpecial {
			dmg = (dmg * 80) / 100
			res.Tags = append(res.Tags, "Hardened -20%")
		} else {
			dmg = (dmg * 125) / 100
			res.Crit = true
			res.Tags = append(res.Tags, "Piercing +25%")
		}
	}

	if dmg < 1 {
		dmg = 1
	}
	res.Damage = dmg
	return g, res
}

// VerifyLineageStep deterministically verifies that g.LineageHash matches an evolution step from prevHash.
func VerifyLineageStep(prevHash string, prevWave int, g Genome, strikes int) bool {
	if !g.Active {
		return g.Generation == 0 && g.LineageHash == GenesisLineageHash
	}
	expected := computeEvolutionHash(
		prevHash,
		prevWave,
		g.Generation,
		g.Carapace,
		g.Trait,
		g.SrcVanguardPct,
		g.SrcArcanistPct,
		g.SrcRoguePct,
		g.SrcSpecialPct,
		strikes,
	)
	return g.LineageHash == expected
}

// ShortHash returns up to the first 12 hex characters of a hash string.
func ShortHash(h string) string {
	if len(h) <= 12 {
		return h
	}
	return h[:12]
}
