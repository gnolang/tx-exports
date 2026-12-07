package ironhearth_v5

import (
	"chain"
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	bossdna "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/bossdna_v5/v1"
	leaderboard "gno.land/p/g1ukmz5gwej35m3cc0xmek7y477gz8u8kwu93ezd/leaderboard_v5/v1"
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
	topBoard             *leaderboard.Board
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
	topBoard = leaderboard.New(64)
	bossPlugins = avl.NewTree()
	cursedRooms = avl.NewTree()
	waveTelemetry = WaveTelemetry{}
	hasSavedNpcBoss = false
	boss = buildBossForWave(1, 0, 0)
}

func syncLeaderboardEntry(rp *RaiderProfile) {
	if rp == nil || topBoard == nil {
		return
	}
	topBoard.Upsert(leaderboard.Entry{
		Key:       rp.Address.String(),
		Score:     rp.TotalDamage,
		Secondary: int64(rp.BossKills),
	})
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
		syncLeaderboardEntry(existing)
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
	syncLeaderboardEntry(profile)
	chain.Emit("RaiderEnlisted",
		"raider", key,
		"class", spec.ID,
		"callsign", profile.Callsign,
	)
	return profile
}

func activeWaveDamage(addrKey string) int64 {
	if waveContrib == nil {
		return 0
	}
	if d, ok := waveContrib.Get(addrKey).(int64); ok {
		return d
	}
	return 0
}

func zeroWaveDamagesForTree(tree *avl.Tree) {
	if tree == nil {
		return
	}
	tree.Iterate("", "", func(addrKey string, _ any) bool {
		if rp, found := raiders.Get(addrKey).(*RaiderProfile); found && rp != nil {
			rp.WaveDamage = 0
			raiders.Set(addrKey, rp)
		}
		return false
	})
}

func syncWaveDamagesFromTree(tree *avl.Tree) {
	if tree == nil {
		return
	}
	tree.Iterate("", "", func(addrKey string, val any) bool {
		d, _ := val.(int64)
		if rp, found := raiders.Get(addrKey).(*RaiderProfile); found && rp != nil {
			rp.WaveDamage = d
			raiders.Set(addrKey, rp)
		}
		return false
	})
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

	var modRes bossdna.ModifierResult
	boss.Genome, modRes = bossdna.ApplyModifiers(boss.Genome, spec.ID, isSpecial, dmg)
	dmg = modRes.Damage
	if modRes.Crit {
		crit = true
	}
	if len(modRes.Tags) > 0 {
		tags = append(tags, modRes.Tags...)
	}

	if boss.PluginID != "" {
		bonusPct, pName := evalActivePluginBonus(boss, spec.ID, isSpecial)
		if bonusPct != 0 {
			dmg = (dmg * (100 + bonusPct)) / 100
			if dmg < 1 {
				dmg = 1
			}
			if bonusPct > 0 {
				crit = true
				tags = append(tags, ufmt.Sprintf("Plugin %s +%d%%", pName, bonusPct))
			} else {
				tags = append(tags, ufmt.Sprintf("Plugin %s %d%%", pName, bonusPct))
			}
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
		"damage", strconv.FormatInt(effectiveDmg, 10),
		"wave", strconv.Itoa(boss.Wave),
		"hp_after", strconv.FormatInt(boss.CurrentHP, 10),
	)

	if killingBlow {
		settleDefeatedBoss(profile, height)
	}
	raiders.Set(key, profile)
	syncLeaderboardEntry(profile)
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

		damagePool := mulDivSafe(pool, 85, 100)
		allocated := int64(0)

		if totalWaveDmg > 0 {
			waveContrib.Iterate("", "", func(addrKey string, val any) bool {
				d, ok := val.(int64)
				if !ok || d <= 0 {
					return false
				}
				share := mulDivSafe(damagePool, d, totalWaveDmg)
				if share > 0 {
					if rp, found := raiders.Get(addrKey).(*RaiderProfile); found && rp != nil {
						creditClaimable(rp.Address, rp.Callsign, share)
						allocated += share
					}
				}
				return false
			})
		}

		// Remainder (15% killing-blow share + integer rounding dust) goes to the finisher.
		remainder := pool - allocated
		if remainder > 0 {
			creditClaimable(killer.Address, killer.Callsign, remainder)
		}
		totalBountyPaidUgnot += pool
	}

	wasCustom := boss.IsCustom

	killer.BossKills++
	candidateTitle := ""
	if wasCustom {
		candidateTitle = "Siege Breaker"
	} else if boss.Wave == MaxWaves {
		candidateTitle = "Wave 100 Grand Slayer"
	} else {
		candidateTitle = ufmt.Sprintf("Wave %d Slayer", boss.Wave)
	}
	killer.HighestTitle = upgradeTitle(killer.HighestTitle, candidateTitle)
	if !wasCustom && boss.Wave%10 == 0 {
		killer.ArchitectTokens++
	}
	killer.RelicsMask |= rBit
	killer.Level = computeLevel(killer.XP)
	raiders.Set(killer.Address.String(), killer)
	syncLeaderboardEntry(killer)

	waveContrib.Iterate("", "", func(addrKey string, _ any) bool {
		if rp, found := raiders.Get(addrKey).(*RaiderProfile); found && rp != nil {
			if rp.Address != killer.Address {
				rp.HighestTitle = upgradeTitle(rp.HighestTitle, ufmt.Sprintf("Wave %d Veteran", boss.Wave))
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
		"bounty_ugnot", strconv.FormatInt(pool, 10),
		"raiders", strconv.Itoa(raidersCount),
	)

	totalBossesSlain++
	if wasCustom {
		if hasSavedNpcBoss {
			boss = savedNpcBoss
			waveContrib = savedNpcContrib
			waveTelemetry = savedNpcTelemetry
			savedNpcBoss = BossState{}
			savedNpcContrib = nil
			savedNpcTelemetry = WaveTelemetry{}
			hasSavedNpcBoss = false
			syncWaveDamagesFromTree(waveContrib)
			killer.WaveDamage = activeWaveDamage(killer.Address.String())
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
	arch := creditClaimable(boss.Creator, boss.CreatorCallsign, architectPayout)
	arch.ArchitectWins++
	arch.HighestTitle = upgradeTitle(arch.HighestTitle, "Master Architect")
	raiders.Set(creatorKey, arch)
	syncLeaderboardEntry(arch)

	if architectPayout > 0 {
		totalBountyPaidUgnot += architectPayout
	}

	zeroWaveDamagesForTree(waveContrib)

	vPct, aPct, rPct := telemetryClassPcts(waveTelemetry)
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
		VanguardPct:            vPct,
		ArcanistPct:            aPct,
		RoguePct:               rPct,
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
		"payout_ugnot", strconv.FormatInt(architectPayout, 10),
	)

	if hasSavedNpcBoss {
		boss = savedNpcBoss
		boss.BountyPoolUgnot += extraSponsored
		waveContrib = savedNpcContrib
		waveTelemetry = savedNpcTelemetry
		savedNpcBoss = BossState{}
		savedNpcContrib = nil
		savedNpcTelemetry = WaveTelemetry{}
		hasSavedNpcBoss = false
		syncWaveDamagesFromTree(waveContrib)
	} else {
		waveContrib = avl.NewTree()
		waveTelemetry = WaveTelemetry{}
		boss = buildBossForWave(1, extraSponsored, height)
	}
	return architectPayout
}

func forgeCustomBoss(caller address, stakeUgnot int64, name, archetype, carapace, trait string) BossState {
	return forgeCustomBossWithPlugin(caller, stakeUgnot, name, archetype, carapace, trait, "", "")
}

func forgeCustomBossWithPlugin(caller address, stakeUgnot int64, name, archetype, carapace, trait, pluginID, pluginPkgPath string) BossState {
	height := runtime.ChainHeight()
	maybeSettleExpiredCustomBoss(height)
	if boss.IsCustom {
		panic("a custom boss siege is already active")
	}

	key := caller.String()
	rp, hasProfile := raiders.Get(key).(*RaiderProfile)
	hasToken := hasProfile && rp != nil && rp.ArchitectTokens > 0

	if hasToken {
		if stakeUgnot < MinArchitectStakeUgnot {
			panic("architect license requires at least 1000000ugnot (1.00 GNOT) stake")
		}
	} else {
		if stakeUgnot < MinCharterStakeUgnot {
			panic("patron charter requires at least 2000000ugnot (2.00 GNOT) stake")
		}
	}

	creatorSign := "Architect"
	if hasProfile && rp != nil {
		creatorSign = rp.Callsign
	}
	newBoss := buildCustomBoss(boss.Wave, name, archetype, carapace, trait, caller, creatorSign, stakeUgnot, height)
	newBoss.PluginID = pluginID
	newBoss.PluginPkgPath = pluginPkgPath

	if !hasProfile || rp == nil {
		rp = enlistRaider(caller, ClassVanguard, "Architect")
	}
	if hasToken {
		rp.ArchitectTokens--
	}
	raiders.Set(key, rp)
	syncLeaderboardEntry(rp)

	recordDeposit(stakeUgnot)

	savedNpcBoss = boss
	savedNpcContrib = waveContrib
	savedNpcTelemetry = waveTelemetry
	hasSavedNpcBoss = true
	zeroWaveDamagesForTree(savedNpcContrib)

	waveContrib = avl.NewTree()
	waveTelemetry = WaveTelemetry{}

	boss = newBoss
	chain.Emit("CustomBossForged",
		"architect", key,
		"boss", boss.Name,
		"stake_ugnot", strconv.FormatInt(stakeUgnot, 10),
		"max_hp", strconv.FormatInt(boss.MaxHP, 10),
		"deadline", strconv.FormatInt(boss.DeadlineHeight, 10),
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
	if topBoard != nil && topBoard.Len() > 0 {
		entries := topBoard.Top(limit)
		out := make([]*RaiderProfile, 0, len(entries))
		for _, e := range entries {
			if rp, ok := raiders.Get(e.Key).(*RaiderProfile); ok && rp != nil {
				out = append(out, rp)
			}
		}
		if len(out) > 0 {
			return out
		}
	}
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
	sb.WriteString(`"originSummary":` + jsonEscape(g.OriginSummary) + `,`)
	sb.WriteString(ufmt.Sprintf(`"generation":%d,`, g.Generation))
	sb.WriteString(`"lineageHash":` + jsonEscape(g.LineageHash))
	sb.WriteString("}")
	return sb.String()
}

func formatBossGenomeJSON() string {
	height := runtime.ChainHeight()
	view := effectiveBossView(boss, height)
	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(ufmt.Sprintf(`"wave":%d,`, view.Wave))
	sb.WriteString(`"bossName":` + jsonEscape(view.Name) + `,`)
	sb.WriteString(`"enraged":` + strconv.FormatBool(view.Enraged) + `,`)
	sb.WriteString(`"genome":` + formatGenomeJSONObject(view.Genome))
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
	sb.WriteString(ufmt.Sprintf(`"cursedWins":%d,`, rp.CursedWins))
	sb.WriteString(ufmt.Sprintf(`"cursedSlashes":%d,`, rp.CursedSlashes))
	sb.WriteString(`"highestTitle":` + jsonEscape(rp.HighestTitle))
	sb.WriteString("}")
	return sb.String()
}

func buildRaiderSummary(addrStr string) (RaiderSummary, bool) {
	clean := strings.TrimSpace(addrStr)
	rp, ok := raiders.Get(clean).(*RaiderProfile)
	if !ok || rp == nil {
		return RaiderSummary{}, false
	}
	lvl := rp.Level
	if lvl <= 0 {
		lvl = computeLevel(rp.XP)
	}
	return RaiderSummary{
		Enlisted:        true,
		Address:         rp.Address,
		Callsign:        rp.Callsign,
		ClassID:         rp.ClassID,
		Level:           lvl,
		TotalDamage:     rp.TotalDamage,
		BossKills:       rp.BossKills,
		RelicsMask:      rp.RelicsMask,
		ArchitectTokens: rp.ArchitectTokens,
		ArchitectWins:   rp.ArchitectWins,
		CursedWins:      rp.CursedWins,
		CursedSlashes:   rp.CursedSlashes,
		HighestTitle:    rp.HighestTitle,
	}, true
}

func formatArenaJSON() string {
	height := runtime.ChainHeight()
	view := effectiveBossView(boss, height)

	var sb strings.Builder
	sb.WriteString("{")
	sb.WriteString(ufmt.Sprintf(`"chainHeight":%d,`, height))
	sb.WriteString(ufmt.Sprintf(`"totalRaidDamage":%d,`, totalRaidDamage))
	sb.WriteString(ufmt.Sprintf(`"totalBossesSlain":%d,`, totalBossesSlain))
	sb.WriteString(ufmt.Sprintf(`"totalBountyPaidUgnot":%d,`, totalBountyPaidUgnot))
	sb.WriteString(ufmt.Sprintf(`"raidersCount":%d,`, raiders.Size()))

	sb.WriteString(`"boss":{`)
	sb.WriteString(ufmt.Sprintf(`"wave":%d,`, view.Wave))
	sb.WriteString(`"name":` + jsonEscape(view.Name) + `,`)
	sb.WriteString(`"subtitle":` + jsonEscape(view.Subtitle) + `,`)
	sb.WriteString(`"archetype":` + jsonEscape(view.Archetype) + `,`)
	sb.WriteString(ufmt.Sprintf(`"maxHp":%d,`, view.MaxHP))
	sb.WriteString(ufmt.Sprintf(`"currentHp":%d,`, view.CurrentHP))
	sb.WriteString(`"enraged":` + strconv.FormatBool(view.Enraged) + `,`)
	sb.WriteString(ufmt.Sprintf(`"sunderCharges":%d,`, view.SunderCharges))
	sb.WriteString(ufmt.Sprintf(`"sunderExpiry":%d,`, view.SunderExpiry))
	sb.WriteString(ufmt.Sprintf(`"resonanceCharges":%d,`, view.ResonanceCharges))
	sb.WriteString(ufmt.Sprintf(`"resonanceExpiry":%d,`, view.ResonanceExpiry))
	sb.WriteString(ufmt.Sprintf(`"bountyPoolUgnot":%d,`, view.BountyPoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"spawnedHeight":%d,`, view.SpawnedHeight))
	sb.WriteString(ufmt.Sprintf(`"totalStrikes":%d,`, view.TotalStrikes))
	sb.WriteString(`"isCustom":` + strconv.FormatBool(view.IsCustom) + `,`)
	sb.WriteString(`"creator":` + jsonEscape(view.Creator.String()) + `,`)
	sb.WriteString(`"creatorCallsign":` + jsonEscape(view.CreatorCallsign) + `,`)
	sb.WriteString(ufmt.Sprintf(`"defenderStakeUgnot":%d,`, view.DefenderStakeUgnot))
	sb.WriteString(ufmt.Sprintf(`"challengerFeePoolUgnot":%d,`, view.ChallengerFeePoolUgnot))
	sb.WriteString(ufmt.Sprintf(`"deadlineHeight":%d,`, view.DeadlineHeight))
	sb.WriteString(`"pluginId":` + jsonEscape(view.PluginID) + `,`)
	sb.WriteString(`"pluginPkgPath":` + jsonEscape(view.PluginPkgPath) + `,`)
	sb.WriteString(`"genome":` + formatGenomeJSONObject(view.Genome))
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
	sb.WriteString(ufmt.Sprintf(`"waveDamage":%d,`, activeWaveDamage(rp.Address.String())))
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
	sb.WriteString(ufmt.Sprintf(`"cursedWins":%d,`, rp.CursedWins))
	sb.WriteString(ufmt.Sprintf(`"cursedSlashes":%d,`, rp.CursedSlashes))
	sb.WriteString(`"highestTitle":` + jsonEscape(rp.HighestTitle))
	sb.WriteString("}")
	return sb.String()
}

func formatRaiderJSON(addrStr string) string {
	height := runtime.ChainHeight()
	clean := strings.TrimSpace(addrStr)
	if rp, ok := raiders.Get(clean).(*RaiderProfile); ok && rp != nil {
		return `{"enlisted":true,"chainHeight":` + strconv.FormatInt(height, 10) + `,"raider":` + formatRaiderJSONObject(rp, height) + `}`
	}
	return `{"enlisted":false,"chainHeight":` + strconv.FormatInt(height, 10) + `,"raider":null}`
}
