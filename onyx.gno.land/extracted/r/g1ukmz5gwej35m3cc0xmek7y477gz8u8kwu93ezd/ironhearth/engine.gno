package ironhearth

import (
	"chain"
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

var (
	boss                 BossState
	waveTelemetry        WaveTelemetry
	savedNpcBoss         BossState
	savedNpcContrib      *avl.Tree
	savedNpcTelemetry    WaveTelemetry
	hasSavedNpcBoss      bool
	raiders              *avl.Tree
	waveContrib          *avl.Tree
	combatLog            []CombatLogEntry
	chronicles           []ChronicleEntry
	totalRaidDamage      int64
	totalBossesSlain     int
	totalBountyPaidUgnot int64
	nextLogID            int
)

func init() {
	raiders = avl.NewTree()
	waveContrib = avl.NewTree()
	waveTelemetry = WaveTelemetry{}
	hasSavedNpcBoss = false
	boss = buildBossForWave(1, 0, 0)
}

func sanitizeCallsign(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "Tavern-Raider"
	}
	var out strings.Builder
	count := 0
	for _, r := range trimmed {
		if count >= 24 {
			break
		}
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == ' ' || r == '-' || r == '_' {
			out.WriteRune(r)
			count++
		}
	}
	res := strings.TrimSpace(out.String())
	if res == "" {
		return "Tavern-Raider"
	}
	return res
}

func enlistRaider(caller address, classID string, callsign string) *RaiderProfile {
	normClass := strings.ToLower(strings.TrimSpace(classID))
	spec, ok := getClassSpec(normClass)
	if !ok {
		panic("invalid classID: choose vanguard, arcanist, or rogue")
	}

	cleanSign := sanitizeCallsign(callsign)
	key := caller.String()
	if existing, found := raiders.Get(key).(*RaiderProfile); found && existing != nil {
		existing.ClassID = spec.ID
		if strings.TrimSpace(callsign) != "" {
			existing.Callsign = cleanSign
		}
		if existing.Level <= 0 {
			existing.Level = computeLevel(existing.XP)
		}
		raiders.Set(key, existing)
		chain.Emit("RaiderEnlisted",
			"raider", key,
			"class", spec.ID,
			"callsign", existing.Callsign,
		)
		return existing
	}

	profile := &RaiderProfile{
		Address:      caller,
		Callsign:     cleanSign,
		ClassID:      spec.ID,
		Level:        1,
		HighestTitle: "Tavern Initiate",
	}
	raiders.Set(key, profile)
	chain.Emit("RaiderEnlisted",
		"raider", key,
		"class", spec.ID,
		"callsign", profile.Callsign,
	)
	return profile
}

func refreshAuras(height int64) {
	if boss.SunderCharges > 0 && height > boss.SunderExpiry {
		boss.SunderCharges = 0
	}
	if boss.ResonanceCharges > 0 && height > boss.ResonanceExpiry {
		boss.ResonanceCharges = 0
	}
	boss.Enraged = isBossEnragedForGenome(boss.MaxHP, boss.CurrentHP, boss.Genome)
}

func executeAttack(caller address, isSpecial bool) CombatLogEntry {
	key := caller.String()
	profile, ok := raiders.Get(key).(*RaiderProfile)
	if !ok || profile == nil {
		panic("raider not enlisted: call Enlist first")
	}

	height := runtime.ChainHeight()
	if isSpecial {
		if height < profile.NextSpecialHeight {
			panic(ufmt.Sprintf("special ability on cooldown until block %d", profile.NextSpecialHeight))
		}
	} else {
		if height < profile.NextStrikeHeight {
			panic(ufmt.Sprintf("strike on cooldown until block %d", profile.NextStrikeHeight))
		}
	}

	spec, _ := getClassSpec(profile.ClassID)
	refreshAuras(height)

	dmg := spec.BaseDamage
	actionName := "Strike"
	if isSpecial {
		dmg = spec.SpecialDamage
		actionName = spec.SpecialName
	}

	hadActiveDebuff := boss.SunderCharges > 0 || boss.ResonanceCharges > 0
	wasEnraged := boss.Enraged
	crit := false
	var tags []string

	if boss.SunderCharges > 0 {
		dmg = (dmg * 135) / 100
		boss.SunderCharges--
		tags = append(tags, "Sunder +35%")
	}
	if boss.ResonanceCharges > 0 {
		dmg = (dmg * 125) / 100
		boss.ResonanceCharges--
		crit = true
		tags = append(tags, "Resonance +25%")
	}
	if wasEnraged {
		dmg = (dmg * 120) / 100
		crit = true
		tags = append(tags, "Enrage +20%")
	}

	if boss.Genome.Active {
		if spec.ID == boss.Genome.ResistClass {
			dmg = (dmg * 65) / 100
			tags = append(tags, boss.Genome.CarapaceLabel+" -35%")
		} else if spec.ID == boss.Genome.WeakClass {
			dmg = (dmg * 135) / 100
			crit = true
			tags = append(tags, "Counter +35%")
		}

		if boss.Genome.Trait == TraitRunicDampener && boss.Genome.ShieldStacks > 0 {
			if isSpecial {
				dmg = (dmg * 75) / 100
				tags = append(tags, "Dampened -25%")
			} else {
				dmg = (dmg * 130) / 100
				boss.Genome.ShieldStacks--
				crit = true
				if boss.Genome.ShieldStacks == 0 {
					tags = append(tags, "Armor Crack +30% [SHIELD BROKEN]")
				} else {
					tags = append(tags, "Armor Crack +30%")
				}
			}
		} else if boss.Genome.Trait == TraitHardenedHide {
			if !isSpecial {
				dmg = (dmg * 80) / 100
				tags = append(tags, "Hardened -20%")
			} else {
				dmg = (dmg * 125) / 100
				crit = true
				tags = append(tags, "Piercing +25%")
			}
		}
		if dmg < 1 {
			dmg = 1
		}
	}

	if isSpecial {
		switch spec.ID {
		case ClassRogue:
			lowHP := isBossEnragedForGenome(boss.MaxHP, boss.CurrentHP, boss.Genome)
			if hadActiveDebuff || lowHP {
				dmg = dmg * 2
				crit = true
				tags = append(tags, "Execute x2")
			}
		case ClassVanguard:
			boss.SunderCharges = 3
			boss.SunderExpiry = height + AuraDurationBlocks
			tags = append(tags, "Applied Sunder")
		case ClassArcanist:
			boss.ResonanceCharges = 2
			boss.ResonanceExpiry = height + AuraDurationBlocks
			tags = append(tags, "Applied Resonance")
		}
		profile.NextSpecialHeight = height + SpecialCooldownBlocks
		profile.NextStrikeHeight = height + StrikeCooldownBlocks
	} else {
		profile.NextStrikeHeight = height + StrikeCooldownBlocks
	}

	effectiveDmg := dmg
	if effectiveDmg > boss.CurrentHP {
		effectiveDmg = boss.CurrentHP
	}

	boss.CurrentHP -= effectiveDmg
	boss.Enraged = isBossEnragedForGenome(boss.MaxHP, boss.CurrentHP, boss.Genome)
	boss.TotalStrikes++
	totalRaidDamage += effectiveDmg

	switch spec.ID {
	case ClassVanguard:
		waveTelemetry.VanguardDamage += effectiveDmg
	case ClassArcanist:
		waveTelemetry.ArcanistDamage += effectiveDmg
	case ClassRogue:
		waveTelemetry.RogueDamage += effectiveDmg
	}
	if isSpecial {
		waveTelemetry.SpecialDamage += effectiveDmg
	} else {
		waveTelemetry.BasicDamage += effectiveDmg
	}
	waveTelemetry.StrikesToKill++

	profile.TotalDamage += effectiveDmg
	profile.WaveDamage += effectiveDmg
	profile.XP += effectiveDmg
	profile.StrikesCount++

	prevWaveDmg := int64(0)
	if v, has := waveContrib.Get(key).(int64); has {
		prevWaveDmg = v
	}
	waveContrib.Set(key, prevWaveDmg+effectiveDmg)

	killingBlow := boss.CurrentHP == 0
	if killingBlow {
		profile.XP += 150
		if boss.Genome.Active && boss.Genome.Trait == TraitApexFrenzy {
			profile.XP += 50
		}
	}
	profile.Level = computeLevel(profile.XP)

	nextLogID++
	entry := CombatLogEntry{
		ID:          nextLogID,
		Wave:        boss.Wave,
		Height:      height,
		Attacker:    caller,
		Callsign:    profile.Callsign,
		ClassID:     profile.ClassID,
		ActionName:  actionName,
		Damage:      effectiveDmg,
		Crit:        crit,
		ComboTag:    strings.Join(tags, " + "),
		KillingBlow: killingBlow,
		BossHPAfter: boss.CurrentHP,
	}
	appendCombatLog(entry)

	chain.Emit("BossStruck",
		"raider", key,
		"class", profile.ClassID,
		"action", actionName,
		"damage", strconv.Itoa(int(effectiveDmg)),
		"wave", strconv.Itoa(boss.Wave),
		"hp_after", strconv.Itoa(int(boss.CurrentHP)),
	)

	if killingBlow {
		settleDefeatedBoss(profile, height)
	}
	raiders.Set(key, profile)
	return entry
}

func appendCombatLog(entry CombatLogEntry) {
	combatLog = append([]CombatLogEntry{entry}, combatLog...)
	if len(combatLog) > MaxCombatLog {
		combatLog = combatLog[:MaxCombatLog]
	}
}

func settleDefeatedBoss(killer *RaiderProfile, height int64) {
	pool := boss.BountyPoolUgnot
	raidersCount := waveContrib.Size()
	rBit := relicBitForArchetype(boss.Archetype)

	if pool > 0 {
		var totalWaveDmg int64
		waveContrib.Iterate("", "", func(_ string, val any) bool {
			if d, ok := val.(int64); ok {
				totalWaveDmg += d
			}
			return false
		})

		damagePool := (pool * 85) / 100
		allocated := int64(0)

		if totalWaveDmg > 0 {
			waveContrib.Iterate("", "", func(addrKey string, val any) bool {
				d, ok := val.(int64)
				if !ok || d <= 0 {
					return false
				}
				share := (damagePool * d) / totalWaveDmg
				if share > 0 {
					if rp, found := raiders.Get(addrKey).(*RaiderProfile); found && rp != nil {
						rp.ClaimableUgnot += share
						raiders.Set(addrKey, rp)
						allocated += share
					}
				}
				return false
			})
		}

		// Remainder (15% killing-blow share + integer rounding dust) goes to the finisher.
		remainder := pool - allocated
		if remainder > 0 {
			killer.ClaimableUgnot += remainder
		}
		totalBountyPaidUgnot += pool
	}

	wasCustom := boss.IsCustom

	killer.BossKills++
	if wasCustom {
		killer.HighestTitle = "Siege Breaker"
	} else if boss.Wave == MaxWaves {
		killer.HighestTitle = "Wave 100 Grand Slayer"
	} else {
		killer.HighestTitle = ufmt.Sprintf("Wave %d Slayer", boss.Wave)
	}
	if !wasCustom && boss.Wave%10 == 0 {
		killer.ArchitectTokens++
	}
	killer.RelicsMask |= rBit
	killer.Level = computeLevel(killer.XP)
	raiders.Set(killer.Address.String(), killer)

	waveContrib.Iterate("", "", func(addrKey string, _ any) bool {
		if rp, found := raiders.Get(addrKey).(*RaiderProfile); found && rp != nil {
			if rp.Address != killer.Address && (rp.HighestTitle == "" || rp.HighestTitle == "Tavern Initiate") {
				rp.HighestTitle = ufmt.Sprintf("Wave %d Veteran", boss.Wave)
			}
			rp.RelicsMask |= rBit
			rp.Level = computeLevel(rp.XP)
			rp.WaveDamage = 0
			raiders.Set(addrKey, rp)
		}
		return false
	})
	killer.WaveDamage = 0

	nextGenome := evolveGenomeFromTelemetry(boss.Wave, waveTelemetry)
	mutationDesc := nextGenome.CarapaceLabel + " + " + nextGenome.TraitLabel
	if wasCustom {
		mutationDesc = "Raiders Breached Siege"
	}

	chronicle := ChronicleEntry{
		Wave:                   boss.Wave,
		BossName:               boss.Name,
		Archetype:              boss.Archetype,
		MaxHP:                  boss.MaxHP,
		SlayerAddr:             killer.Address,
		SlayerCallsign:         killer.Callsign,
		BountyDistributedUgnot: pool,
		RaidersCount:           raidersCount,
		DefeatedHeight:         height,
		VanguardPct:            nextGenome.SrcVanguardPct,
		ArcanistPct:            nextGenome.SrcArcanistPct,
		RoguePct:               nextGenome.SrcRoguePct,
		SpawnedMutation:        mutationDesc,
		IsCustom:               wasCustom,
	}
	chronicles = append([]ChronicleEntry{chronicle}, chronicles...)
	if len(chronicles) > MaxChronicles {
		chronicles = chronicles[:MaxChronicles]
	}

	chain.Emit("BossDefeated",
		"wave", strconv.Itoa(boss.Wave),
		"boss", boss.Name,
		"slayer", killer.Address.String(),
		"bounty_ugnot", strconv.Itoa(int(pool)),
		"raiders", strconv.Itoa(raidersCount),
	)

	totalBossesSlain++
	if wasCustom {
		if hasSavedNpcBoss {
			boss = savedNpcBoss
			waveContrib = savedNpcContrib
			waveTelemetry = savedNpcTelemetry
			hasSavedNpcBoss = false
		} else {
			waveContrib = avl.NewTree()
			waveTelemetry = WaveTelemetry{}
			boss = buildBossForWave(1, 0, height)
		}
		return
	}

	waveContrib = avl.NewTree()
	waveTelemetry = WaveTelemetry{}
	nextWave := boss.Wave + 1
	if nextWave > MaxWaves {
		nextWave = 1
	}
	boss = buildBossForWaveWithGenome(nextWave, 0, height, nextGenome)
	chain.Emit("BossMutated",
		"wave", strconv.Itoa(nextWave),
		"carapace", nextGenome.Carapace,
		"resist", nextGenome.ResistClass,
		"weak", nextGenome.WeakClass,
		"trait", nextGenome.Trait,
	)
}

func maybeSettleExpiredCustomBoss(height int64) int64 {
	if boss.IsCustom && boss.CurrentHP > 0 && height > boss.DeadlineHeight {
		return settleSurvivingCustomBoss(height)
	}
	return 0
}

func settleSurvivingCustomBoss(height int64) int64 {
	architectPayout := boss.DefenderStakeUgnot + boss.ChallengerFeePoolUgnot
	extraSponsored := boss.BountyPoolUgnot - architectPayout
	if extraSponsored < 0 {
		extraSponsored = 0
	}

	creatorKey := boss.Creator.String()
	arch, ok := raiders.Get(creatorKey).(*RaiderProfile)
	if !ok || arch == nil {
		arch = &RaiderProfile{
			Address:      boss.Creator,
			Callsign:     boss.CreatorCallsign,
			ClassID:      ClassVanguard,
			Level:        1,
			HighestTitle: "Master Architect",
		}
	}
	arch.ClaimableUgnot += architectPayout
	arch.ArchitectWins++
	arch.HighestTitle = "Master Architect"
	raiders.Set(creatorKey, arch)

	if architectPayout > 0 {
		totalBountyPaidUgnot += architectPayout
	}

	waveContrib.Iterate("", "", func(addrKey string, _ any) bool {
		if rp, found := raiders.Get(addrKey).(*RaiderProfile); found && rp != nil {
			rp.WaveDamage = 0
			raiders.Set(addrKey, rp)
		}
		return false
	})

	chronicle := ChronicleEntry{
		Wave:                   boss.Wave,
		BossName:               boss.Name + " [SURVIVED]",
		Archetype:              boss.Archetype,
		MaxHP:                  boss.MaxHP,
		SlayerAddr:             boss.Creator,
		SlayerCallsign:         boss.CreatorCallsign,
		BountyDistributedUgnot: architectPayout,
		RaidersCount:           waveContrib.Size(),
		DefeatedHeight:         height,
		SpawnedMutation:        "Architect Defended Siege",
		IsCustom:               true,
	}
	chronicles = append([]ChronicleEntry{chronicle}, chronicles...)
	if len(chronicles) > MaxChronicles {
		chronicles = chronicles[:MaxChronicles]
	}

	chain.Emit("CustomBossSurvived",
		"architect", creatorKey,
		"boss", boss.Name,
		"payout_ugnot", strconv.Itoa(int(architectPayout)),
	)

	if hasSavedNpcBoss {
		boss = savedNpcBoss
		boss.BountyPoolUgnot += extraSponsored
		waveContrib = savedNpcContrib
		waveTelemetry = savedNpcTelemetry
		hasSavedNpcBoss = false
	} else {
		waveContrib = avl.NewTree()
		waveTelemetry = WaveTelemetry{}
		boss = buildBossForWave(1, extraSponsored, height)
	}
	return architectPayout
}

func forgeCustomBoss(caller address, stakeUgnot int64, name, archetype, carapace, trait string) BossState {
	height := runtime.ChainHeight()
	maybeSettleExpiredCustomBoss(height)
	if boss.IsCustom {
		panic("a custom boss siege is already active")
	}

	key := caller.String()
	rp, ok := raiders.Get(key).(*RaiderProfile)
	if !ok || rp == nil {
		rp = enlistRaider(caller, ClassVanguard, "Architect")
	}

	if rp.ArchitectTokens > 0 {
		if stakeUgnot < MinArchitectStakeUgnot {
			panic("architect license requires at least 1000000ugnot (1.00 GNOT) stake")
		}
		rp.ArchitectTokens--
	} else {
		if stakeUgnot < MinCharterStakeUgnot {
			panic("patron charter requires at least 2000000ugnot (2.00 GNOT) stake")
		}
	}
	raiders.Set(key, rp)

	savedNpcBoss = boss
	savedNpcContrib = waveContrib
	savedNpcTelemetry = waveTelemetry
	hasSavedNpcBoss = true

	waveContrib = avl.NewTree()
	waveTelemetry = WaveTelemetry{}

	boss = buildCustomBoss(savedNpcBoss.Wave, name, archetype, carapace, trait, caller, rp.Callsign, stakeUgnot, height)
	chain.Emit("CustomBossForged",
		"architect", key,
		"boss", boss.Name,
		"stake_ugnot", strconv.Itoa(int(stakeUgnot)),
		"max_hp", strconv.Itoa(int(boss.MaxHP)),
		"deadline", strconv.Itoa(int(boss.DeadlineHeight)),
	)
	return boss
}

type byRank []*RaiderProfile

func (a byRank) Len() int { return len(a) }
func (a byRank) Swap(i, j int) {
	a[i], a[j] = a[j], a[i]
}
func (a byRank) Less(i, j int) bool {
	if a[i].TotalDamage != a[j].TotalDamage {
		return a[i].TotalDamage > a[j].TotalDamage
	}
	if a[i].BossKills != a[j].BossKills {
		return a[i].BossKills > a[j].BossKills
	}
	return a[i].Address.String() < a[j].Address.String()
}

func sortedLeaderboard(limit int) []*RaiderProfile {
	list := make([]*RaiderProfile, 0, raiders.Size())
	raiders.Iterate("", "", func(_ string, val any) bool {
		if rp, ok := val.(*RaiderProfile); ok && rp != nil {
			list = append(list, rp)
		}
		return false
	})
	sort.Sort(byRank(list))
	if limit > 0 && len(list) > limit {
		return list[:limit]
	}
	return list
}

func jsonEscape(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				continue
			}
			b.WriteRune(r)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func formatGenomeJSONObject(g BossGenome) string {
	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(`"active":` + strconv.FormatBool(g.Active) + `,`)
	sb.WriteString(`"carapace":` + jsonEscape(g.Carapace) + `,`)
	sb.WriteString(`"carapaceLabel":` + jsonEscape(g.CarapaceLabel) + `,`)
	sb.WriteString(`"resistClass":` + jsonEscape(g.ResistClass) + `,`)
	sb.WriteString(`"weakClass":` + jsonEscape(g.WeakClass) + `,`)
	sb.WriteString(`"trait":` + jsonEscape(g.Trait) + `,`)
	sb.WriteString(`"traitLabel":` + jsonEscape(g.TraitLabel) + `,`)
	sb.WriteString(ufmt.Sprintf(`"shieldStacks":%d,`, g.ShieldStacks))
	sb.WriteString(ufmt.Sprintf(`"maxShieldStacks":%d,`, g.MaxShieldStacks))
	sb.WriteString(ufmt.Sprintf(`"enrageThresholdPct":%d,`, g.EnrageThresholdPct))
	sb.WriteString(ufmt.Sprintf(`"srcVanguardPct":%d,`, g.SrcVanguardPct))
	sb.WriteString(ufmt.Sprintf(`"srcArcanistPct":%d,`, g.SrcArcanistPct))
	sb.WriteString(ufmt.Sprintf(`"srcRoguePct":%d,`, g.SrcRoguePct))
	sb.WriteString(ufmt.Sprintf(`"srcSpecialPct":%d,`, g.SrcSpecialPct))
	sb.WriteString(`"originSummary":` + jsonEscape(g.OriginSummary))
	sb.WriteString("}")
	return sb.String()
}

func formatBossGenomeJSON() string {
	height := runtime.ChainHeight()
	refreshAuras(height)
	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(ufmt.Sprintf(`"wave":%d,`, boss.Wave))
	sb.WriteString(`"bossName":` + jsonEscape(boss.Name) + `,`)
	sb.WriteString(`"enraged":` + strconv.FormatBool(boss.Enraged) + `,`)
	sb.WriteString(`"genome":` + formatGenomeJSONObject(boss.Genome))
	sb.WriteString("}")
	return sb.String()
}

func formatRaiderSummaryJSON(addrStr string) string {
	clean := strings.TrimSpace(addrStr)
	rp, ok := raiders.Get(clean).(*RaiderProfile)
	if !ok || rp == nil {
		return `{"enlisted":false}`
	}
	lvl := rp.Level
	if lvl <= 0 {
		lvl = computeLevel(rp.XP)
	}
	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(`"enlisted":true,`)
	sb.WriteString(`"callsign":` + jsonEscape(rp.Callsign) + `,`)
	sb.WriteString(`"classId":` + jsonEscape(rp.ClassID) + `,`)
	sb.WriteString(ufmt.Sprintf(`"level":%d,`, lvl))
	sb.WriteString(ufmt.Sprintf(`"bossKills":%d,`, rp.BossKills))
	sb.WriteString(ufmt.Sprintf(`"relicsMask":%d,`, rp.RelicsMask))
	sb.WriteString(ufmt.Sprintf(`"architectTokens":%d,`, rp.ArchitectTokens))
	sb.WriteString(ufmt.Sprintf(`"architectWins":%d,`, rp.ArchitectWins))
	sb.WriteString(`"highestTitle":` + jsonEscape(rp.HighestTitle))
	sb.WriteString("}")
	return sb.String()
}

func formatArenaJSON() string {
	height := runtime.ChainHeight()
	refreshAuras(height)

	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(ufmt.Sprintf(`"chainHeight":%d,`, height))
	sb.WriteString(ufmt.Sprintf(`"totalRaidDamage":%d,`, totalRaidDamage))
	sb.WriteString(ufmt.Sprintf(`"totalBossesSlain":%d,`, totalBossesSlain))
	sb.WriteString(ufmt.Sprintf(`"totalBountyPaidUgnot":%d,`, totalBountyPaidUgnot))
	sb.WriteString(ufmt.Sprintf(`"raidersCount":%d,`, raiders.Size()))

	sb.WriteString(`"boss":{`)
	sb.WriteString(ufmt.Sprintf(`"wave":%d,`, boss.Wave))
	sb.WriteString(`"name":` + jsonEscape(boss.Name) + `,`)
	sb.WriteString(`"subtitle":` + jsonEscape(boss.Subtitle) + `,`)
	sb.WriteString(`"archetype":` + jsonEscape(boss.Archetype) + `,`)
	sb.WriteString(ufmt.Sprintf(`"maxHp":%d,`, boss.MaxHP))
	sb.WriteString(ufmt.Sprintf(`"currentHp":%d,`, boss.CurrentHP))
	sb.WriteString(`"enraged":` + strconv.FormatBool(boss.Enraged) + `,`)
	sb.WriteString(ufmt.Sprintf(`"sunderCharges":%d,`, boss.SunderCharges))
	sb.WriteString(ufmt.Sprintf(`"sunderExpiry":%d,`, boss.SunderExpiry))
	sb.WriteString(ufmt.Sprintf(`"resonanceCharges":%d,`, boss.ResonanceCharges))
	sb.WriteString(ufmt.Sprintf(`"resonanceExpiry":%d,`, boss.ResonanceExpiry))
	sb.WriteString(ufmt.Sprintf(`"bountyPoolUgnot":%d,`, boss.BountyPoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"spawnedHeight":%d,`, boss.SpawnedHeight))
	sb.WriteString(ufmt.Sprintf(`"totalStrikes":%d,`, boss.TotalStrikes))
	sb.WriteString(`"isCustom":` + strconv.FormatBool(boss.IsCustom) + `,`)
	sb.WriteString(`"creator":` + jsonEscape(boss.Creator.String()) + `,`)
	sb.WriteString(`"creatorCallsign":` + jsonEscape(boss.CreatorCallsign) + `,`)
	sb.WriteString(ufmt.Sprintf(`"defenderStakeUgnot":%d,`, boss.DefenderStakeUgnot))
	sb.WriteString(ufmt.Sprintf(`"challengerFeePoolUgnot":%d,`, boss.ChallengerFeePoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"deadlineHeight":%d,`, boss.DeadlineHeight))
	sb.WriteString(`"genome":` + formatGenomeJSONObject(boss.Genome))
	sb.WriteString(`},`)

	sb.WriteString(`"leaderboard":[`)
	top := sortedLeaderboard(12)
	for i, rp := range top {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(formatRaiderJSONObject(rp, height))
	}
	sb.WriteString(`],`)

	sb.WriteString(`"combatLog":[`)
	for i, entry := range combatLog {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString("{")
		sb.WriteString(ufmt.Sprintf(`"id":%d,`, entry.ID))
		sb.WriteString(ufmt.Sprintf(`"wave":%d,`, entry.Wave))
		sb.WriteString(ufmt.Sprintf(`"height":%d,`, entry.Height))
		sb.WriteString(`"attacker":` + jsonEscape(entry.Attacker.String()) + `,`)
		sb.WriteString(`"callsign":` + jsonEscape(entry.Callsign) + `,`)
		sb.WriteString(`"classId":` + jsonEscape(entry.ClassID) + `,`)
		sb.WriteString(`"actionName":` + jsonEscape(entry.ActionName) + `,`)
		sb.WriteString(ufmt.Sprintf(`"damage":%d,`, entry.Damage))
		sb.WriteString(`"crit":` + strconv.FormatBool(entry.Crit) + `,`)
		sb.WriteString(`"comboTag":` + jsonEscape(entry.ComboTag) + `,`)
		sb.WriteString(`"killingBlow":` + strconv.FormatBool(entry.KillingBlow) + `,`)
		sb.WriteString(ufmt.Sprintf(`"bossHpAfter":%d`, entry.BossHPAfter))
		sb.WriteString("}")
	}
	sb.WriteString(`],`)

	sb.WriteString(`"chronicles":[`)
	for i, ch := range chronicles {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString("{")
		sb.WriteString(ufmt.Sprintf(`"wave":%d,`, ch.Wave))
		sb.WriteString(`"bossName":` + jsonEscape(ch.BossName) + `,`)
		sb.WriteString(`"archetype":` + jsonEscape(ch.Archetype) + `,`)
		sb.WriteString(ufmt.Sprintf(`"maxHp":%d,`, ch.MaxHP))
		sb.WriteString(`"slayerAddr":` + jsonEscape(ch.SlayerAddr.String()) + `,`)
		sb.WriteString(`"slayerCallsign":` + jsonEscape(ch.SlayerCallsign) + `,`)
		sb.WriteString(ufmt.Sprintf(`"bountyDistributedUgnot":%d,`, ch.BountyDistributedUgnot))
		sb.WriteString(ufmt.Sprintf(`"raidersCount":%d,`, ch.RaidersCount))
		sb.WriteString(ufmt.Sprintf(`"defeatedHeight":%d,`, ch.DefeatedHeight))
		sb.WriteString(ufmt.Sprintf(`"vanguardPct":%d,`, ch.VanguardPct))
		sb.WriteString(ufmt.Sprintf(`"arcanistPct":%d,`, ch.ArcanistPct))
		sb.WriteString(ufmt.Sprintf(`"roguePct":%d,`, ch.RoguePct))
		sb.WriteString(`"spawnedMutation":` + jsonEscape(ch.SpawnedMutation) + `,`)
		sb.WriteString(`"isCustom":` + strconv.FormatBool(ch.IsCustom))
		sb.WriteString("}")
	}
	sb.WriteString(`]}`)

	return sb.String()
}

func formatRaiderJSONObject(rp *RaiderProfile, height int64) string {
	strikeCD := rp.NextStrikeHeight - height
	if strikeCD < 0 {
		strikeCD = 0
	}
	specialCD := rp.NextSpecialHeight - height
	if specialCD < 0 {
		specialCD = 0
	}
	lvl := rp.Level
	if lvl <= 0 {
		lvl = computeLevel(rp.XP)
	}
	relics := relicList(rp.RelicsMask)

	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(`"address":` + jsonEscape(rp.Address.String()) + `,`)
	sb.WriteString(`"callsign":` + jsonEscape(rp.Callsign) + `,`)
	sb.WriteString(`"classId":` + jsonEscape(rp.ClassID) + `,`)
	sb.WriteString(ufmt.Sprintf(`"totalDamage":%d,`, rp.TotalDamage))
	sb.WriteString(ufmt.Sprintf(`"waveDamage":%d,`, rp.WaveDamage))
	sb.WriteString(ufmt.Sprintf(`"xp":%d,`, rp.XP))
	sb.WriteString(ufmt.Sprintf(`"level":%d,`, lvl))
	sb.WriteString(`"relics":[`)
	for i, r := range relics {
		if i > 0 {
			sb.WriteByte(',')
		}
		sb.WriteString(jsonEscape(r))
	}
	sb.WriteString(`],`)
	sb.WriteString(ufmt.Sprintf(`"bossKills":%d,`, rp.BossKills))
	sb.WriteString(ufmt.Sprintf(`"strikesCount":%d,`, rp.StrikesCount))
	sb.WriteString(ufmt.Sprintf(`"strikeCooldown":%d,`, strikeCD))
	sb.WriteString(ufmt.Sprintf(`"specialCooldown":%d,`, specialCD))
	sb.WriteString(ufmt.Sprintf(`"claimableUgnot":%d,`, rp.ClaimableUgnot))
	sb.WriteString(ufmt.Sprintf(`"totalEarnedUgnot":%d,`, rp.TotalEarnedUgnot))
	sb.WriteString(ufmt.Sprintf(`"architectTokens":%d,`, rp.ArchitectTokens))
	sb.WriteString(ufmt.Sprintf(`"architectWins":%d,`, rp.ArchitectWins))
	sb.WriteString(`"highestTitle":` + jsonEscape(rp.HighestTitle))
	sb.WriteString("}")
	return sb.String()
}

func formatRaiderJSON(addrStr string) string {
	height := runtime.ChainHeight()
	clean := strings.TrimSpace(addrStr)
	if rp, ok := raiders.Get(clean).(*RaiderProfile); ok && rp != nil {
		return `{"enlisted":true,"chainHeight":` + strconv.Itoa(int(height)) + `,"raider":` + formatRaiderJSONObject(rp, height) + `}`
	}
	return `{"enlisted":false,"chainHeight":` + strconv.Itoa(int(height)) + `,"raider":null}`
}
