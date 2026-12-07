package ironhearth

import (
	"strings"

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

	StrikeCooldownBlocks   int64 = 3
	SpecialCooldownBlocks  int64 = 6
	AuraDurationBlocks     int64 = 30
	SurvivalWindowBlocks   int64 = 40
	MinArchitectStakeUgnot int64 = 1000000
	MinCharterStakeUgnot   int64 = 2000000
	SiegeTributeUgnot      int64 = 100000
	MaxCustomBossHP        int64 = 5200

	RelicDrakeScale = 1
	RelicForgeCore  = 2
	RelicLichCrown  = 4
	RelicWyrmFang   = 8

	MaxCombatLog  = 15
	MaxChronicles = 25
)

type ClassSpec struct {
	ID            string
	DisplayName   string
	Role          string
	SpecialName   string
	BaseDamage    int64
	SpecialDamage int64
	AccentHex     string
}

type WaveTelemetry struct {
	VanguardDamage int64
	ArcanistDamage int64
	RogueDamage    int64
	BasicDamage    int64
	SpecialDamage  int64
	StrikesToKill  int
}

type BossGenome struct {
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
}

type BossState struct {
	Wave                   int
	Name                   string
	Subtitle               string
	Archetype              string
	MaxHP                  int64
	CurrentHP              int64
	Enraged                bool
	SunderCharges          int
	SunderExpiry           int64
	ResonanceCharges       int
	ResonanceExpiry        int64
	BountyPoolUgnot        int64
	SpawnedHeight          int64
	TotalStrikes           int
	Genome                 BossGenome
	IsCustom               bool
	Creator                address
	CreatorCallsign        string
	DefenderStakeUgnot     int64
	ChallengerFeePoolUgnot int64
	DeadlineHeight         int64
}

type RaiderProfile struct {
	Address           address
	Callsign          string
	ClassID           string
	TotalDamage       int64
	WaveDamage        int64
	XP                int64
	Level             int
	RelicsMask        int
	BossKills         int
	StrikesCount      int
	NextStrikeHeight  int64
	NextSpecialHeight int64
	ClaimableUgnot    int64
	TotalEarnedUgnot  int64
	HighestTitle      string
	ArchitectTokens   int
	ArchitectWins     int
}

type CombatLogEntry struct {
	ID          int
	Wave        int
	Height      int64
	Attacker    address
	Callsign    string
	ClassID     string
	ActionName  string
	Damage      int64
	Crit        bool
	ComboTag    string
	KillingBlow bool
	BossHPAfter int64
}

type ChronicleEntry struct {
	Wave                   int
	BossName               string
	Archetype              string
	MaxHP                  int64
	SlayerAddr             address
	SlayerCallsign         string
	BountyDistributedUgnot int64
	RaidersCount           int
	DefeatedHeight         int64
	VanguardPct            int
	ArcanistPct            int
	RoguePct               int
	SpawnedMutation        string
	IsCustom               bool
}

func genesisGenome() BossGenome {
	return BossGenome{
		Active:             false,
		Carapace:           CarapaceGenesis,
		CarapaceLabel:      "Genesis Strain",
		ResistClass:        "",
		WeakClass:          "",
		Trait:              TraitNone,
		TraitLabel:         "Baseline",
		ShieldStacks:       0,
		MaxShieldStacks:    0,
		EnrageThresholdPct: 30,
		SrcVanguardPct:     0,
		SrcArcanistPct:     0,
		SrcRoguePct:        0,
		SrcSpecialPct:      0,
		OriginSummary:      "Genesis Strain: Recording Attack DNA",
	}
}

func isBossEnraged(maxHP, currentHP int64) bool {
	return maxHP > 0 && currentHP > 0 && currentHP*100 <= maxHP*30
}

func isBossEnragedForGenome(maxHP, currentHP int64, g BossGenome) bool {
	thresh := g.EnrageThresholdPct
	if thresh <= 0 {
		thresh = 30
	}
	return maxHP > 0 && currentHP > 0 && currentHP*100 <= maxHP*int64(thresh)
}

func evolveGenomeFromTelemetry(prevWave int, tel WaveTelemetry) BossGenome {
	totalClass := tel.VanguardDamage + tel.ArcanistDamage + tel.RogueDamage
	if totalClass <= 0 {
		return genesisGenome()
	}

	vPct := int((tel.VanguardDamage * 100) / totalClass)
	aPct := int((tel.ArcanistDamage * 100) / totalClass)
	rPct := 100 - vPct - aPct
	if rPct < 0 {
		rPct = 0
	}

	totalAct := tel.BasicDamage + tel.SpecialDamage
	specPct := 0
	if totalAct > 0 {
		specPct = int((tel.SpecialDamage * 100) / totalAct)
	}

	carapace := CarapaceIronplate
	carapaceLabel := "Ironplate"
	resistClass := ClassVanguard
	weakClass := ClassArcanist
	if tel.ArcanistDamage >= tel.VanguardDamage && tel.ArcanistDamage >= tel.RogueDamage {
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
	enrageThresh := 30
	if tel.StrikesToKill > 0 && tel.StrikesToKill <= 5 {
		trait = TraitApexFrenzy
		traitLabel = "Apex Frenzy"
		enrageThresh = 45
	} else if specPct >= 60 {
		trait = TraitRunicDampener
		traitLabel = "Runic Dampener"
		shieldStacks = 3
		maxShieldStacks = 3
	}

	return BossGenome{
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
	}
}

func computeLevel(xp int64) int {
	if xp <= 0 {
		return 1
	}
	return 1 + int(xp/250)
}

func relicBitForArchetype(archetype string) int {
	switch archetype {
	case "drake":
		return RelicDrakeScale
	case "golem":
		return RelicForgeCore
	case "lich":
		return RelicLichCrown
	default:
		return RelicWyrmFang
	}
}

func relicBitByName(name string) int {
	n := strings.ToLower(strings.TrimSpace(name))
	switch n {
	case "drake scale", "drake":
		return RelicDrakeScale
	case "forge core", "forge", "golem":
		return RelicForgeCore
	case "lich crown", "lich":
		return RelicLichCrown
	case "wyrm fang", "wyrm":
		return RelicWyrmFang
	default:
		return 0
	}
}

func relicList(mask int) []string {
	var out []string
	if mask&RelicDrakeScale != 0 {
		out = append(out, "Drake Scale")
	}
	if mask&RelicForgeCore != 0 {
		out = append(out, "Forge Core")
	}
	if mask&RelicLichCrown != 0 {
		out = append(out, "Lich Crown")
	}
	if mask&RelicWyrmFang != 0 {
		out = append(out, "Wyrm Fang")
	}
	return out
}

func getClassSpec(classID string) (ClassSpec, bool) {
	switch classID {
	case ClassVanguard:
		return ClassSpec{
			ID:            ClassVanguard,
			DisplayName:   "Vanguard",
			Role:          "Armor Breaker",
			SpecialName:   "Sunder Slam",
			BaseDamage:    55,
			SpecialDamage: 75,
			AccentHex:     "#10b981",
		}, true
	case ClassArcanist:
		return ClassSpec{
			ID:            ClassArcanist,
			DisplayName:   "Arcanist",
			Role:          "Elemental Buffer",
			SpecialName:   "Arcane Ignition",
			BaseDamage:    48,
			SpecialDamage: 70,
			AccentHex:     "#34d399",
		}, true
	case ClassRogue:
		return ClassSpec{
			ID:            ClassRogue,
			DisplayName:   "Rogue",
			Role:          "Shadow Executioner",
			SpecialName:   "Shadow Flurry",
			BaseDamage:    52,
			SpecialDamage: 65,
			AccentHex:     "#f59e0b",
		}, true
	default:
		return ClassSpec{}, false
	}
}

func buildBossForWave(wave int, carryPoolUgnot int64, spawnedHeight int64) BossState {
	return buildBossForWaveWithGenome(wave, carryPoolUgnot, spawnedHeight, genesisGenome())
}

func buildBossForWaveWithGenome(wave int, carryPoolUgnot int64, spawnedHeight int64, genome BossGenome) BossState {
	w := normalizeWave(wave)
	bp := getBossBlueprint(w)
	hp := bossMaxHPForWave(w)
	return BossState{
		Wave:            w,
		Name:            bp.Name,
		Subtitle:        bp.Subtitle,
		Archetype:       bp.Archetype,
		MaxHP:           hp,
		CurrentHP:       hp,
		Enraged:         false,
		BountyPoolUgnot: carryPoolUgnot,
		SpawnedHeight:   spawnedHeight,
		Genome:          genome,
	}
}

func sanitizeBossName(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "Iron Sentinel"
	}
	var out strings.Builder
	count := 0
	for _, r := range trimmed {
		if count >= 26 {
			break
		}
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == ' ' || r == '-' || r == '\'' {
			out.WriteRune(r)
			count++
		}
	}
	res := strings.TrimSpace(out.String())
	if res == "" {
		return "Iron Sentinel"
	}
	return res
}

func customBossMaxHP(stakeUgnot int64) int64 {
	hp := int64(1600) + (stakeUgnot/1000000)*400
	if hp > MaxCustomBossHP {
		hp = MaxCustomBossHP
	}
	return hp
}

func buildCustomGenome(carapace, trait, creatorSign string) BossGenome {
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
	enrageThresh := 30
	switch t {
	case TraitRunicDampener:
		traitLabel = "Runic Dampener"
		shieldStacks = 3
		maxShields = 3
	case TraitHardenedHide:
		traitLabel = "Hardened Hide"
	case TraitApexFrenzy:
		traitLabel = "Apex Frenzy"
		enrageThresh = 45
	default:
		panic("invalid trait: choose runic_dampener, hardened_hide, or apex_frenzy")
	}

	return BossGenome{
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
	}
}

func buildCustomBoss(waveSlot int, name, archetype, carapace, trait string, creator address, creatorSign string, stakeUgnot, spawnedHeight int64) BossState {
	arch := strings.ToLower(strings.TrimSpace(archetype))
	if arch != "drake" && arch != "golem" && arch != "lich" && arch != "wyrm" {
		panic("invalid archetype: choose drake, golem, lich, or wyrm")
	}
	cleanName := sanitizeBossName(name)
	hp := customBossMaxHP(stakeUgnot)
	return BossState{
		Wave:               normalizeWave(waveSlot),
		Name:               cleanName,
		Subtitle:           "Forged by " + creatorSign,
		Archetype:          arch,
		MaxHP:              hp,
		CurrentHP:          hp,
		Enraged:            false,
		BountyPoolUgnot:    stakeUgnot,
		SpawnedHeight:      spawnedHeight,
		TotalStrikes:       0,
		Genome:             buildCustomGenome(carapace, trait, creatorSign),
		IsCustom:           true,
		Creator:            creator,
		CreatorCallsign:    creatorSign,
		DefenderStakeUgnot: stakeUgnot,
		DeadlineHeight:     spawnedHeight + SurvivalWindowBlocks,
	}
}
