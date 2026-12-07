package ironhearth

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetTestArena() {
	raiders = avl.NewTree()
	waveContrib = avl.NewTree()
	waveTelemetry = WaveTelemetry{}
	savedNpcBoss = BossState{}
	savedNpcContrib = nil
	savedNpcTelemetry = WaveTelemetry{}
	hasSavedNpcBoss = false
	combatLog = nil
	chronicles = nil
	totalRaidDamage = 0
	totalBossesSlain = 0
	totalBountyPaidUgnot = 0
	nextLogID = 0
	boss = buildBossForWave(1, 0, 0)
	testing.SetHeight(100)
}

func TestEnlistAndClassSynergyChain(cur realm, t *testing.T) {
	resetTestArena()

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassVanguard, "Aldric")
	SpecialStrike(cross(cur)) // 75 dmg + applies 3 sunder charges

	uassert.Equal(t, int64(1125), boss.CurrentHP)
	uassert.Equal(t, 3, boss.SunderCharges)

	// Bob (Arcanist) hits into Sunder (+35% on 70 = 94) and applies Resonance (2 charges)
	testing.SetRealm(testing.NewUserRealm(bob))
	Enlist(cross(cur), ClassArcanist, "Lyra")
	SpecialStrike(cross(cur))

	uassert.Equal(t, int64(1031), boss.CurrentHP)
	uassert.Equal(t, 2, boss.SunderCharges)
	uassert.Equal(t, 2, boss.ResonanceCharges)

	// Carol (Rogue) hits into Sunder + Resonance + Execute x2:
	// 65 * 1.35 = 87; 87 * 1.25 = 108; 108 * 2 = 216
	testing.SetRealm(testing.NewUserRealm(carol))
	Enlist(cross(cur), ClassRogue, "Vex")
	SpecialStrike(cross(cur))

	uassert.Equal(t, int64(815), boss.CurrentHP)
	uassert.Equal(t, 1, boss.SunderCharges)
	uassert.Equal(t, 1, boss.ResonanceCharges)
}

func TestCooldownEnforcement(cur realm, t *testing.T) {
	resetTestArena()

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassVanguard, "Aldric")
	Strike(cross(cur))

	uassert.AbortsWithMessage(t, cur, "strike on cooldown until block 103", func() {
		Strike(cross(cur))
	})

	testing.SkipHeights(StrikeCooldownBlocks)
	Strike(cross(cur))
	uassert.Equal(t, int64(1090), boss.CurrentHP)
}

func TestEnrageOverchargeAndRelicProgression(cur realm, t *testing.T) {
	resetTestArena()

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassVanguard, "Aldric")

	// Drop Wave 1 Drake to 30% HP (360 HP) so Enrage activates
	boss.CurrentHP = 360
	Strike(cross(cur)) // Vanguard Strike 55 * 1.20 (Enrage) = 66
	uassert.Equal(t, int64(294), boss.CurrentHP)
	uassert.True(t, boss.Enraged, "boss should remain enraged below 30%")
	uassert.True(t, strings.Contains(combatLog[0].ComboTag, "Enrage +20%"), "combat log should record Enrage +20%")

	// Finish the Boss with a Killing Blow and verify XP, Level, and Drake Scale relic
	boss.CurrentHP = 40
	testing.SkipHeights(StrikeCooldownBlocks)
	Strike(cross(cur))

	uassert.Equal(t, 2, boss.Wave)
	uassert.False(t, boss.Enraged, "new wave boss should not start enraged")

	rp := raiders.Get(alice.String()).(*RaiderProfile)
	// XP = 66 + 40 + 150 killing blow = 256 -> Level 2
	uassert.Equal(t, int64(256), rp.XP)
	uassert.Equal(t, 2, rp.Level)
	uassert.True(t, (rp.RelicsMask&RelicDrakeScale) != 0, "expected Drake Scale relic")
}

func TestBountyDistributionAndPullClaim(cur realm, t *testing.T) {
	resetTestArena()

	pkgAddr := cur.Address()
	sponsor := testutils.TestAddress("sponsor")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 10000000}})
	testing.SetRealm(testing.NewUserRealm(sponsor))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	FundBounty(cross(cur))
	testing.SetOriginSend(nil)

	uassert.Equal(t, int64(1000000), boss.BountyPoolUgnot)

	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassVanguard, "Aldric")

	testing.SetRealm(testing.NewUserRealm(bob))
	Enlist(cross(cur), ClassRogue, "Vex")

	// Alice contributes 600 dmg, Bob contributes remaining 52 dmg + killing blow
	waveContrib.Set(alice.String(), int64(600))
	ra := raiders.Get(alice.String()).(*RaiderProfile)
	ra.TotalDamage = 600
	ra.WaveDamage = 600
	raiders.Set(alice.String(), ra)

	boss.CurrentHP = 52
	testing.SetRealm(testing.NewUserRealm(bob))
	Strike(cross(cur)) // capped to 52 damage -> killing blow!

	uassert.Equal(t, 2, boss.Wave)
	uassert.Equal(t, "Grimforge Golem", boss.Name)
	uassert.Equal(t, 1, totalBossesSlain)
	uassert.Equal(t, int64(1000000), totalBountyPaidUgnot)

	raAfter := raiders.Get(alice.String()).(*RaiderProfile)
	rbAfter := raiders.Get(bob.String()).(*RaiderProfile)
	uassert.Equal(t, int64(782208), raAfter.ClaimableUgnot)
	uassert.Equal(t, int64(217792), rbAfter.ClaimableUgnot)
	uassert.Equal(t, int64(1000000), raAfter.ClaimableUgnot+rbAfter.ClaimableUgnot)

	testing.SetRealm(testing.NewUserRealm(alice))
	claimed := ClaimBounty(cross(cur))
	uassert.Equal(t, int64(782208), claimed)

	ro := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(782208), ro.GetCoin(alice, "ugnot"))

	uassert.AbortsWithMessage(t, cur, "no claimable bounty available", func() {
		ClaimBounty(cross(cur))
	})
}

func TestJSONViews(cur realm, t *testing.T) {
	resetTestArena()

	uassert.Equal(t, `"a\"b\\c\nd"`, jsonEscape("a\"b\\c\nd"))

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassArcanist, "Lyra-Flame")
	SpecialStrike(cross(cur))

	arenaJSON := GetArenaState()
	uassert.True(t, strings.Contains(arenaJSON, `"wave":1`), "missing wave")
	uassert.True(t, strings.Contains(arenaJSON, `"enraged":false`), "missing enraged field")
	uassert.True(t, strings.Contains(arenaJSON, `"callsign":"Lyra-Flame"`), "missing callsign")

	raiderJSON := GetRaiderState(alice.String())
	uassert.True(t, strings.Contains(raiderJSON, `"enlisted":true`), "missing enlisted")
	uassert.True(t, strings.Contains(raiderJSON, `"level":1`), "missing level")
	uassert.True(t, strings.Contains(raiderJSON, `"relics":[]`), "missing relics array")
}

func TestRenderRoutes(cur realm, t *testing.T) {
	resetTestArena()

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassArcanist, "Lyra")
	SpecialStrike(cross(cur))

	homeMD := Render("")
	uassert.True(t, strings.Contains(homeMD, "data:image/svg+xml;base64,"), "missing svg data uri")
	uassert.True(t, strings.Contains(homeMD, "$help&func=Strike"), "missing txlink strike")

	bossesMD := Render("bosses")
	uassert.True(t, strings.Contains(bossesMD, "Cindermaw Drake"), "missing boss roster")

	lbMD := Render("leaderboard")
	uassert.True(t, strings.Contains(lbMD, "Tavern Raid Leaderboard"), "missing leaderboard")

	dossierMD := Render("raider/" + alice.String())
	uassert.True(t, strings.Contains(dossierMD, "Raider Dossier"), "missing dossier")
	uassert.True(t, strings.Contains(dossierMD, "data:image/svg+xml;base64,"), "missing raider svg card")
}

func TestHundredUniqueBossWaves(cur realm, t *testing.T) {
	resetTestArena()

	uassert.Equal(t, 100, MaxWaves)
	uassert.Equal(t, 100, len(bossRoster))

	seenNames := make(map[string]bool)
	seenSubs := make(map[string]bool)
	seenSVG := make(map[string]bool)
	for w := 1; w <= MaxWaves; w++ {
		bp := getBossBlueprint(w)
		uassert.True(t, bp.Name != "", "boss name must not be empty")
		uassert.True(t, bp.Subtitle != "", "boss subtitle must not be empty")
		uassert.False(t, seenNames[bp.Name], "duplicate boss name detected: "+bp.Name)
		uassert.False(t, seenSubs[bp.Subtitle], "duplicate boss subtitle detected: "+bp.Subtitle)
		seenNames[bp.Name] = true
		seenSubs[bp.Subtitle] = true

		validArch := bp.Archetype == "drake" || bp.Archetype == "golem" || bp.Archetype == "lich" || bp.Archetype == "wyrm"
		uassert.True(t, validArch, "invalid archetype on wave")

		art := renderBossArtwork(w, bp.Archetype, false, CarapaceGenesis, 0)
		uassert.True(t, art != "", "boss svg artwork must not be empty")
		uassert.False(t, seenSVG[art], "duplicate boss svg artwork detected on wave")
		seenSVG[art] = true

		hp := bossMaxHPForWave(w)
		uassert.True(t, hp > 0 && hp*100 > 0, "hp overflow or non-positive")
	}
	uassert.Equal(t, 100, len(seenNames))
	uassert.Equal(t, 100, len(seenSubs))
	uassert.Equal(t, 100, len(seenSVG))

	uassert.Equal(t, int64(1200), bossMaxHPForWave(1))
	uassert.Equal(t, int64(2800), bossMaxHPForWave(2))
	uassert.Equal(t, int64(5500), bossMaxHPForWave(3))
	uassert.Equal(t, int64(7500), bossMaxHPForWave(4))
	uassert.Equal(t, int64(750000), bossMaxHPForWave(100))

	uassert.Equal(t, "Cindermaw Drake", getBossBlueprint(1).Name)
	uassert.Equal(t, "Abyssal Tavern Wyrm", getBossBlueprint(4).Name)
	uassert.Equal(t, "Aurexion the Mint Emperor", getBossBlueprint(50).Name)
	uassert.Equal(t, "Ironhearth Prime, Eternal Wyrm", getBossBlueprint(100).Name)

	// Defeating Wave 100 wraps cleanly back to Wave 1 and awards Grand Slayer title.
	boss = buildBossForWave(100, 0, 100)
	boss.CurrentHP = 50
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassVanguard, "Aldric")
	Strike(cross(cur))

	uassert.Equal(t, 1, boss.Wave)
	uassert.Equal(t, "Cindermaw Drake", boss.Name)
	uassert.Equal(t, "Ironhearth Prime, Eternal Wyrm", chronicles[0].BossName)
	rp := raiders.Get(alice.String()).(*RaiderProfile)
	uassert.Equal(t, "Wave 100 Grand Slayer", rp.HighestTitle)

	bossesMD := Render("bosses")
	uassert.True(t, strings.Contains(bossesMD, "Cindermaw Drake"), "missing wave 1")
	uassert.True(t, strings.Contains(bossesMD, "Aurexion the Mint Emperor"), "missing wave 50")
	uassert.True(t, strings.Contains(bossesMD, "Ironhearth Prime, Eternal Wyrm"), "missing wave 100")
}

func TestAdaptiveBossDNAAndComposableAPI(cur realm, t *testing.T) {
	resetTestArena()

	alice := testutils.TestAddress("alice")
	carol := testutils.TestAddress("carol")

	uassert.False(t, boss.Genome.Active, "wave 1 should start as Genesis Strain")

	// Simulate Rogue Special dominance over 7 strikes killing Wave 1 -> Shadowscale + Runic Dampener
	testing.SetRealm(testing.NewUserRealm(carol))
	Enlist(cross(cur), ClassRogue, "Vex")
	waveTelemetry = WaveTelemetry{
		VanguardDamage: 100,
		ArcanistDamage: 100,
		RogueDamage:    950,
		BasicDamage:    200,
		SpecialDamage:  950,
		StrikesToKill:  6,
	}
	boss.CurrentHP = 50
	SpecialStrike(cross(cur))

	uassert.Equal(t, 2, boss.Wave)
	uassert.True(t, boss.Genome.Active, "wave 2 must activate Adaptive Boss DNA")
	uassert.Equal(t, CarapaceShadowscale, boss.Genome.Carapace)
	uassert.Equal(t, ClassRogue, boss.Genome.ResistClass)
	uassert.Equal(t, ClassVanguard, boss.Genome.WeakClass)
	uassert.Equal(t, TraitRunicDampener, boss.Genome.Trait)
	uassert.Equal(t, 3, boss.Genome.ShieldStacks)

	// Rogue Special into Shadowscale (-35%) + Runic Dampener (-25%) = 65 * 0.65 = 42; 42 * 0.75 = 31
	testing.SkipHeights(SpecialCooldownBlocks)
	testing.SetRealm(testing.NewUserRealm(carol))
	SpecialStrike(cross(cur))
	uassert.Equal(t, int64(31), combatLog[0].Damage)
	uassert.True(t, strings.Contains(combatLog[0].ComboTag, "Shadowscale -35%"), "missing carapace resist tag")
	uassert.True(t, strings.Contains(combatLog[0].ComboTag, "Dampened -25%"), "missing dampened tag")

	// Vanguard Basic Strike counters Shadowscale (+35%) and cracks Runic Dampener (+30%):
	// 55 * 1.35 = 74; 74 * 1.30 = 96
	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassVanguard, "Aldric")
	Strike(cross(cur))
	uassert.Equal(t, int64(96), combatLog[0].Damage)
	uassert.Equal(t, 2, boss.Genome.ShieldStacks)

	testing.SkipHeights(StrikeCooldownBlocks)
	Strike(cross(cur))
	uassert.Equal(t, 1, boss.Genome.ShieldStacks)

	testing.SkipHeights(StrikeCooldownBlocks)
	Strike(cross(cur))
	uassert.Equal(t, 0, boss.Genome.ShieldStacks)
	uassert.True(t, strings.Contains(combatLog[0].ComboTag, "[SHIELD BROKEN]"), "expected shield break tag")

	// Fast kill (<= 5 strikes) mutates Wave 3 with Apex Frenzy (45% Enrage threshold)
	waveTelemetry = WaveTelemetry{
		VanguardDamage: 2000,
		ArcanistDamage: 500,
		RogueDamage:    300,
		BasicDamage:    1200,
		SpecialDamage:  1600,
		StrikesToKill:  4,
	}
	boss.CurrentHP = 40
	testing.SkipHeights(StrikeCooldownBlocks)
	Strike(cross(cur))

	uassert.Equal(t, 3, boss.Wave)
	uassert.Equal(t, CarapaceIronplate, boss.Genome.Carapace)
	uassert.Equal(t, TraitApexFrenzy, boss.Genome.Trait)
	uassert.Equal(t, 45, boss.Genome.EnrageThresholdPct)

	// 42% HP should now trigger Enraged under Apex Frenzy
	boss.CurrentHP = (boss.MaxHP * 42) / 100
	refreshAuras(boss.SpawnedHeight + 1)
	uassert.True(t, boss.Enraged, "apex frenzy must trigger enraged at 42% HP")

	// Composable API assertions
	genomeJSON := GetBossGenome()
	uassert.True(t, strings.Contains(genomeJSON, `"carapace":"ironplate"`), "missing carapace in GetBossGenome")
	uassert.True(t, HasRelic(carol.String(), "Drake Scale"), "carol should hold Drake Scale")
	uassert.False(t, HasRelic(carol.String(), "Lich Crown"), "carol should not hold Lich Crown yet")
	uassert.True(t, strings.Contains(GetRaiderSummary(carol.String()), `"enlisted":true`), "missing raider summary")
}

func TestAsymmetricBossMakerEscrow(cur realm, t *testing.T) {
	resetTestArena()

	pkgAddr := cur.Address()
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: "ugnot", Amount: 20000000}})

	// 1. Slaying Wave 10 grants +1 ArchitectToken
	testing.SetRealm(testing.NewUserRealm(alice))
	Enlist(cross(cur), ClassVanguard, "AliceArch")
	boss = buildBossForWave(10, 0, 100)
	boss.CurrentHP = 40
	Strike(cross(cur))

	uassert.Equal(t, 11, boss.Wave)
	raAlice := raiders.Get(alice.String()).(*RaiderProfile)
	uassert.Equal(t, 1, raAlice.ArchitectTokens)

	// 2. Alice forges Custom Boss using ArchitectToken + 1.00 GNOT stake
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 1000000}})
	ForgeCustomBoss(cross(cur), "Chronos Bastion", "golem", "ironplate", "runic_dampener")
	testing.SetOriginSend(nil)

	raAlice = raiders.Get(alice.String()).(*RaiderProfile)
	uassert.Equal(t, 0, raAlice.ArchitectTokens)
	uassert.True(t, boss.IsCustom, "custom siege should be active")
	uassert.Equal(t, int64(2000), boss.MaxHP)
	uassert.Equal(t, int64(100+SurvivalWindowBlocks), boss.DeadlineHeight)

	// Self-attack blocked
	uassert.AbortsWithMessage(t, cur, "architect cannot attack own custom boss", func() {
		testing.SetRealm(testing.NewUserRealm(alice))
		testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100000}})
		Strike(cross(cur))
	})
	testing.SetOriginSend(nil)

	// 3. Scenario A (Raiders Win): Bob pays 0.10 GNOT tribute and defeats Custom Boss -> splits 1.10 GNOT
	testing.SetRealm(testing.NewUserRealm(bob))
	Enlist(cross(cur), ClassArcanist, "BobBreaker")
	boss.CurrentHP = 50
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100000}})
	Strike(cross(cur))
	testing.SetOriginSend(nil)

	uassert.False(t, boss.IsCustom, "npc wave should restore after custom boss falls")
	uassert.Equal(t, 11, boss.Wave)
	raBob := raiders.Get(bob.String()).(*RaiderProfile)
	uassert.Equal(t, int64(1100000), raBob.ClaimableUgnot)

	// 4. Scenario B (Architect Wins): Alice uses Patron Charter (2.00 GNOT), Bob pays 1 tribute, expires +41 blocks
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 2000000}})
	ForgeCustomBoss(cross(cur), "Vault Warden", "lich", "nullward", "apex_frenzy")
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(2400), boss.MaxHP)

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SkipHeights(StrikeCooldownBlocks)
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100000}})
	Strike(cross(cur))
	testing.SetOriginSend(nil)
	uassert.Equal(t, int64(100000), boss.ChallengerFeePoolUgnot)

	testing.SkipHeights(SurvivalWindowBlocks + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	payout := ClaimBossVictory(cross(cur))
	uassert.Equal(t, int64(2100000), payout)
	uassert.False(t, boss.IsCustom, "npc wave should restore after architect victory")
	uassert.Equal(t, 11, boss.Wave)

	raAlice = raiders.Get(alice.String()).(*RaiderProfile)
	uassert.Equal(t, 1, raAlice.ArchitectWins)
	uassert.Equal(t, int64(2100000), raAlice.ClaimableUgnot)
	uassert.Equal(t, "Master Architect", raAlice.HighestTitle)

	claimed := ClaimBounty(cross(cur))
	uassert.Equal(t, int64(2100000), claimed)
}
