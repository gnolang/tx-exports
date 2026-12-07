package ironhearth_v5

import (
	"strconv"
	"strings"

	bossdna "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/bossdna_v5/v1"
	raidmath "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/raidmath_v5/v1"
)

const (
	ClassVanguard = bossdna.ClassVanguard
	ClassArcanist = bossdna.ClassArcanist
	ClassRogue    = bossdna.ClassRogue

	CarapaceGenesis     = bossdna.CarapaceGenesis
	CarapaceIronplate   = bossdna.CarapaceIronplate
	CarapaceNullward    = bossdna.CarapaceNullward
	CarapaceShadowscale = bossdna.CarapaceShadowscale

	TraitNone          = bossdna.TraitNone
	TraitApexFrenzy    = bossdna.TraitApexFrenzy
	TraitRunicDampener = bossdna.TraitRunicDampener
	TraitHardenedHide  = bossdna.TraitHardenedHide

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

type WaveTelemetry = bossdna.WaveTelemetry

type BossGenome = bossdna.Genome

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
	PluginID               string
	PluginPkgPath          string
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
	CursedWins        int
	CursedSlashes     int
}

type RaiderSummary struct {
	Enlisted        bool
	Address         address
	Callsign        string
	ClassID         string
	Level           int
	TotalDamage     int64
	BossKills       int
	RelicsMask      int
	ArchitectTokens int
	ArchitectWins   int
	CursedWins      int
	CursedSlashes   int
	HighestTitle    string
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
	return bossdna.Genesis()
}

func isBossEnragedForGenome(maxHP, currentHP int64, g BossGenome) bool {
	return bossdna.IsEnraged(maxHP, currentHP, g)
}

func effectiveBossView(b BossState, height int64) BossState {
	if b.SunderCharges > 0 && height > b.SunderExpiry {
		b.SunderCharges = 0
	}
	if b.ResonanceCharges > 0 && height > b.ResonanceExpiry {
		b.ResonanceCharges = 0
	}
	b.Enraged = bossdna.IsEnraged(b.MaxHP, b.CurrentHP, b.Genome)
	return b
}

func mulDivSafe(amount, num, den int64) int64 {
	return raidmath.MulDiv(amount, num, den)
}

func telemetryClassPcts(tel WaveTelemetry) (int, int, int) {
	return bossdna.ClassPcts(tel)
}

func evolveGenomeFromTelemetry(prevWave int, tel WaveTelemetry) BossGenome {
	return bossdna.Evolve(prevWave, boss.Genome.Generation, boss.Genome.LineageHash, tel)
}

func buildCustomGenome(carapace, trait, creatorSign string) BossGenome {
	return bossdna.BuildCustom(carapace, trait, creatorSign)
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
	if stakeUgnot <= 0 {
		return 1600
	}
	gnot := stakeUgnot / 1000000
	if gnot >= 9 {
		return MaxCustomBossHP
	}
	return int64(1600) + gnot*400
}

func titleRank(title string) int {
	switch title {
	case "", "Tavern Initiate":
		return 0
	case "Cursed Survivor":
		return 325
	case "Siege Breaker":
		return 350
	case "Dark Pact Master":
		return 375
	case "Master Architect":
		return 400
	case "Wave 100 Grand Slayer":
		return 1000
	}
	if strings.HasPrefix(title, "Wave ") && strings.HasSuffix(title, " Veteran") {
		numStr := strings.TrimSuffix(strings.TrimPrefix(title, "Wave "), " Veteran")
		if n, err := strconv.Atoi(numStr); err == nil && n > 0 {
			return 100 + n
		}
	}
	if strings.HasPrefix(title, "Wave ") && strings.HasSuffix(title, " Slayer") {
		numStr := strings.TrimSuffix(strings.TrimPrefix(title, "Wave "), " Slayer")
		if n, err := strconv.Atoi(numStr); err == nil && n > 0 {
			return 200 + n
		}
	}
	return 0
}

func upgradeTitle(current, candidate string) string {
	if candidate == "" {
		return current
	}
	if current == "" || titleRank(candidate) >= titleRank(current) {
		return candidate
	}
	return current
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
