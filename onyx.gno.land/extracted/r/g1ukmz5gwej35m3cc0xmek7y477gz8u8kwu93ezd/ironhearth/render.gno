package ironhearth

import (
	"chain/runtime"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

func renderNav() string {
	return "[Arena](?) | [Boss Roster](?:bosses) | [Leaderboard](?:leaderboard) | [Slayer Chronicles](?:chronicles)"
}

func renderArenaHome() string {
	height := runtime.ChainHeight()
	refreshAuras(height)

	var sb strings.Builder
	sb.WriteString("# Ironhearth Raid\n\n")
	sb.WriteString(renderNav() + "\n\n")
	sb.WriteString(renderArenaSVGMarkdown() + "\n\n")

	enrageLabel := ""
	if boss.Enraged {
		enrageLabel = " | **ENRAGED (+20% Overcharge Active)**"
	}

	dnaSummary := "**Adaptive DNA:** `Genesis Strain` (Recording attack history for Wave 2 mutation)"
	if boss.Genome.Active {
		dnaSummary = ufmt.Sprintf("**Adaptive DNA:** `%s Carapace` (`-35%%` %s / `+35%%` %s) | **Trait:** `%s`",
			boss.Genome.CarapaceLabel, boss.Genome.ResistClass, boss.Genome.WeakClass, boss.Genome.TraitLabel)
		if boss.Genome.Trait == TraitRunicDampener {
			dnaSummary += ufmt.Sprintf(" (`%d/%d Shields`)", boss.Genome.ShieldStacks, boss.Genome.MaxShieldStacks)
		}
	}

	sb.WriteString(ufmt.Sprintf(
		"**Wave %d / %d: %s** (%s) — `%d / %d HP` | **Bounty Pot:** `%s` | **Chain Block:** `%d`%s\n\n%s\n\n",
		boss.Wave, MaxWaves, boss.Name, boss.Subtitle, boss.CurrentHP, boss.MaxHP, formatGNOT(boss.BountyPoolUgnot), height, enrageLabel, dnaSummary,
	))
	if boss.IsCustom {
		blocksLeft := boss.DeadlineHeight - height
		if blocksLeft < 0 {
			blocksLeft = 0
		}
		sb.WriteString(ufmt.Sprintf(
			"**ASMMETRIC CUSTOM SIEGE ACTIVE:** Creator `%s` | **Defender Stake:** `%s` | **Tributes:** `%s` | **Blocks Left:** `%d` (`0.10 GNOT` per strike)\n\n",
			boss.CreatorCallsign, formatGNOT(boss.DefenderStakeUgnot), formatGNOT(boss.ChallengerFeePoolUgnot), blocksLeft,
		))
	}

	sb.WriteString("### Quick Raid Actions (`txlink`)\n\n")
	enlistVanguard := txlink.NewLink("Enlist").AddArgs("classID", ClassVanguard, "callsign", "IronShield").URL()
	enlistArcanist := txlink.NewLink("Enlist").AddArgs("classID", ClassArcanist, "callsign", "EmberMage").URL()
	enlistRogue := txlink.NewLink("Enlist").AddArgs("classID", ClassRogue, "callsign", "NightBlade").URL()
	strikeBuilder := txlink.NewLink("Strike")
	specialBuilder := txlink.NewLink("SpecialStrike")
	if boss.IsCustom {
		strikeBuilder = strikeBuilder.SetSend("100000ugnot")
		specialBuilder = specialBuilder.SetSend("100000ugnot")
	}
	strikeURL := strikeBuilder.URL()
	specialURL := specialBuilder.URL()
	fundURL := txlink.NewLink("FundBounty").SetSend("1000000ugnot").URL()
	claimURL := txlink.NewLink("ClaimBounty").URL()
	forgeURL := txlink.NewLink("ForgeCustomBoss").AddArgs("name", "Iron Bastion", "archetype", "golem", "carapace", "ironplate", "trait", "runic_dampener").SetSend("2000000ugnot").URL()
	victoryURL := txlink.NewLink("ClaimBossVictory").URL()

	sb.WriteString(ufmt.Sprintf("- **1. Enlist Class:** [Vanguard (Armor Breaker)](%s) | [Arcanist (Elemental Buffer)](%s) | [Rogue (Executioner)](%s)\n", enlistVanguard, enlistArcanist, enlistRogue))
	sb.WriteString(ufmt.Sprintf("- **2. Attack Boss:** [Basic Strike](%s) | [Class Special Synergy](%s)\n", strikeURL, specialURL))
	sb.WriteString(ufmt.Sprintf("- **3. Tavern Bounty & Boss Maker:** [Sponsor +1 GNOT](%s) | [Claim My Rewards](%s) | [Forge Custom Boss (2 GNOT)](%s) | [Claim Architect Victory](%s)\n\n", fundURL, claimURL, forgeURL, victoryURL))

	sb.WriteString("### Class Synergy & Enrage Rules\n\n")
	sb.WriteString("- **Vanguard (`Sunder Slam`)**: Deals 75 dmg and applies **Armor Sundered (+35% incoming dmg)** for the next 3 hits.\n")
	sb.WriteString("- **Arcanist (`Arcane Ignition`)**: Deals 70 dmg and grants **Arcane Resonance (+25% crit multiplier)** for the next 2 hits.\n")
	sb.WriteString("- **Rogue (`Shadow Flurry`)**: Deals **2x Finisher Damage** when the Boss has an active debuff or is at or below 30% HP.\n")
	sb.WriteString("- **Boss Enrage (`<= 30% HP`)**: All raiders gain **+20% Overcharge Damage** and earn **Relic Badges** when the Boss falls.\n\n")

	sb.WriteString("### Recent Combat Chronicle\n\n")
	if len(combatLog) == 0 {
		sb.WriteString("_No strikes landed yet. Be the first raider to enlist and strike!_\n\n")
	} else {
		sb.WriteString("| Block | Raider | Action | Damage | Synergy | HP After |\n")
		sb.WriteString("|---:|---|---|---:|---|---:|\n")
		maxRows := 8
		if len(combatLog) < maxRows {
			maxRows = len(combatLog)
		}
		for i := 0; i < maxRows; i++ {
			e := combatLog[i]
			tag := e.ComboTag
			if tag == "" {
				tag = "-"
			}
			if e.KillingBlow {
				tag += " [KILLING BLOW]"
			}
			sb.WriteString(ufmt.Sprintf("| %d | [%s](?:raider/%s) (`%s`) | %s | **%d** | %s | %d |\n",
				e.Height, e.Callsign, e.Attacker.String(), e.ClassID, e.ActionName, e.Damage, tag, e.BossHPAfter))
		}
		sb.WriteString("\n")
	}

	sb.WriteString("### Top Raiders\n\n")
	top := sortedLeaderboard(5)
	if len(top) == 0 {
		sb.WriteString("_Tavern seats are open._\n")
	} else {
		sb.WriteString("| Rank | Raider | Level | Class | Total Dmg | Kills | Claimable |\n")
		sb.WriteString("|---:|---|---:|---|---:|---:|---:|\n")
		for i, rp := range top {
			sb.WriteString(ufmt.Sprintf("| %d | [%s](?:raider/%s) | Lv.%d | `%s` | %d | %d | %s |\n",
				i+1, rp.Callsign, rp.Address.String(), rp.Level, rp.ClassID, rp.TotalDamage, rp.BossKills, formatGNOT(rp.ClaimableUgnot)))
		}
	}
	return sb.String()
}

func relicNameForArchetype(archetype string) string {
	switch archetype {
	case "drake":
		return "Drake Scale"
	case "golem":
		return "Forge Core"
	case "lich":
		return "Lich Crown"
	default:
		return "Wyrm Fang"
	}
}

func renderBosses() string {
	var sb strings.Builder
	sb.WriteString("# 100-Wave Boss Roster\n\n")
	sb.WriteString(renderNav() + "\n\n")
	sb.WriteString(ufmt.Sprintf("**Active Boss:** Wave %d / %d — **%s** (`%d / %d HP`)\n\n", boss.Wave, MaxWaves, boss.Name, boss.CurrentHP, boss.MaxHP))
	sb.WriteString("**Bounty Split Rule:** 85% distributed proportionally by wave damage + 15% Killing Blow bonus via pull-payment `ClaimBounty()`.\n\n")

	for actIdx := 0; actIdx < len(actNames); actIdx++ {
		startWave := actIdx*10 + 1
		endWave := startWave + 9
		sb.WriteString(ufmt.Sprintf("### %s (Waves %d-%d)\n\n", actNames[actIdx], startWave, endWave))
		sb.WriteString("| Wave | Boss | Title | Relic | Base HP |\n")
		sb.WriteString("|---:|---|---|---|---:|\n")
		for w := startWave; w <= endWave; w++ {
			bp := getBossBlueprint(w)
			label := bp.Name
			if w%10 == 0 {
				label += " [ACT BOSS]"
			}
			if w == boss.Wave {
				label += " [ACTIVE]"
			}
			sb.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %d |\n",
				w, label, bp.Subtitle, relicNameForArchetype(bp.Archetype), bossMaxHPForWave(w)))
		}
		sb.WriteString("\n")
	}
	return sb.String()
}

func renderLeaderboard() string {
	var sb strings.Builder
	sb.WriteString("# Tavern Raid Leaderboard\n\n")
	sb.WriteString(renderNav() + "\n\n")
	top := sortedLeaderboard(30)
	if len(top) == 0 {
		sb.WriteString("_No raiders enlisted yet._\n")
		return sb.String()
	}
	sb.WriteString("| Rank | Raider | Lv | Class | Title | Total Dmg | Kills | Claimable | Total Earned |\n")
	sb.WriteString("|---:|---|---:|---|---|---:|---:|---:|---:|\n")
	for i, rp := range top {
		sb.WriteString(ufmt.Sprintf("| %d | [%s](?:raider/%s) | %d | `%s` | %s | %d | %d | %s | %s |\n",
			i+1, rp.Callsign, rp.Address.String(), rp.Level, rp.ClassID, rp.HighestTitle,
			rp.TotalDamage, rp.BossKills, formatGNOT(rp.ClaimableUgnot), formatGNOT(rp.TotalEarnedUgnot)))
	}
	return sb.String()
}

func renderChronicles() string {
	var sb strings.Builder
	sb.WriteString("# Slayer Chronicles\n\n")
	sb.WriteString(renderNav() + "\n\n")
	if len(chronicles) == 0 {
		sb.WriteString("_No bosses have fallen yet. Wave 1 awaits its first slayer._\n")
		return sb.String()
	}
	sb.WriteString("| Wave | Boss Slain | Max HP | Slayer | Raiders | Bounty Paid | DNA Wound | Spawned Mutation | Block |\n")
	sb.WriteString("|---:|---|---:|---|---:|---:|---|---|---:|\n")
	for _, ch := range chronicles {
		dnaStr := ufmt.Sprintf("%d%% V / %d%% A / %d%% R", ch.VanguardPct, ch.ArcanistPct, ch.RoguePct)
		mut := ch.SpawnedMutation
		if mut == "" {
			mut = "-"
		}
		sb.WriteString(ufmt.Sprintf("| %d | %s | %d | [%s](?:raider/%s) | %d | %s | %s | %s | %d |\n",
			ch.Wave, ch.BossName, ch.MaxHP, ch.SlayerCallsign, ch.SlayerAddr.String(),
			ch.RaidersCount, formatGNOT(ch.BountyDistributedUgnot), dnaStr, mut, ch.DefeatedHeight))
	}
	return sb.String()
}

func renderRaider(addrStr string) string {
	var sb strings.Builder
	sb.WriteString("# Raider Dossier\n\n")
	sb.WriteString(renderNav() + "\n\n")
	rp, ok := raiders.Get(strings.TrimSpace(addrStr)).(*RaiderProfile)
	if !ok || rp == nil {
		sb.WriteString(ufmt.Sprintf("Address `%s` has not enlisted in Ironhearth Raid yet.\n", addrStr))
		return sb.String()
	}
	sb.WriteString(renderRaiderCardSVGMarkdown(rp) + "\n\n")

	relics := relicList(rp.RelicsMask)
	relicStr := "None yet"
	if len(relics) > 0 {
		relicStr = strings.Join(relics, ", ")
	}
	sb.WriteString(ufmt.Sprintf("## %s (`%s` | Level %d)\n\n", rp.Callsign, rp.ClassID, rp.Level))
	sb.WriteString(ufmt.Sprintf("- **Address:** `%s`\n", rp.Address.String()))
	sb.WriteString(ufmt.Sprintf("- **Title:** %s | **XP:** %d\n", rp.HighestTitle, rp.XP))
	sb.WriteString(ufmt.Sprintf("- **Unlocked Relics:** %s\n", relicStr))
	sb.WriteString(ufmt.Sprintf("- **Total Damage:** %d (Active Wave: %d)\n", rp.TotalDamage, rp.WaveDamage))
	sb.WriteString(ufmt.Sprintf("- **Boss Kills:** %d | **Total Strikes:** %d | **Architect Wins:** %d (%d Tokens)\n", rp.BossKills, rp.StrikesCount, rp.ArchitectWins, rp.ArchitectTokens))
	sb.WriteString(ufmt.Sprintf("- **Claimable Bounty:** %s | **Total Earned:** %s\n", formatGNOT(rp.ClaimableUgnot), formatGNOT(rp.TotalEarnedUgnot)))
	return sb.String()
}
