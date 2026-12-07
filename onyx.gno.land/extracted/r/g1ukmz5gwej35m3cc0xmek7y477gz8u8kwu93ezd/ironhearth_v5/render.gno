package ironhearth_v5

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

func renderNav() string {
	return "[Arena](?) | [Boss Roster](?:bosses) | [Cursed Raid](?:cursed) | [Boss Plugins](?:plugins) | [Leaderboard](?:leaderboard) | [Slayer Chronicles](?:chronicles) | [Vault Audit](?:audit)"
}

func renderArenaHome() string {
	height := runtime.ChainHeight()
	view := effectiveBossView(boss, height)

	var sb strings.Builder
	sb.WriteString("# Ironhearth Raid\n\n")
	sb.WriteString(renderNav() + "\n\n")
	sb.WriteString(renderArenaSVGMarkdown(view) + "\n\n")

	enrageLabel := ""
	if view.Enraged {
		enrageLabel = " | **ENRAGED (+20% Overcharge Active)**"
	}

	dnaSummary := "**Adaptive DNA:** `Genesis Strain` (Recording attack history for next wave mutation)"
	if view.Genome.Active {
		dnaSummary = ufmt.Sprintf("**Adaptive DNA:** `%s Carapace` (`-35%%` %s / `+35%%` %s) | **Trait:** `%s`",
			view.Genome.CarapaceLabel, view.Genome.ResistClass, view.Genome.WeakClass, view.Genome.TraitLabel)
		if view.Genome.Trait == TraitRunicDampener {
			dnaSummary += ufmt.Sprintf(" (`%d/%d Shields`)", view.Genome.ShieldStacks, view.Genome.MaxShieldStacks)
		}
	}

	sb.WriteString(ufmt.Sprintf(
		"**Wave %d / %d: %s** (%s) — `%d / %d HP` | **Bounty Pot:** `%s` | **Chain Block:** `%d`%s\n\n%s\n\n",
		view.Wave, MaxWaves, view.Name, view.Subtitle, view.CurrentHP, view.MaxHP, formatGNOT(view.BountyPoolUgnot), height, enrageLabel, dnaSummary,
	))
	siegeExpired := view.IsCustom && height > view.DeadlineHeight
	if view.IsCustom {
		blocksLeft := view.DeadlineHeight - height
		if blocksLeft < 0 {
			blocksLeft = 0
		}
		expiredNotice := ""
		if siegeExpired {
			expiredNotice = " — **EXPIRED (call ClaimBossVictory or strike free to settle)**"
		}
		sb.WriteString(ufmt.Sprintf(
			"**ASYMMETRIC CUSTOM SIEGE ACTIVE:** Creator `%s` | **Defender Stake:** `%s` | **Tributes:** `%s` | **Blocks Left:** `%d` (`0.10 GNOT` per strike)%s\n\n",
			view.CreatorCallsign, formatGNOT(view.DefenderStakeUgnot), formatGNOT(view.ChallengerFeePoolUgnot), blocksLeft, expiredNotice,
		))
	}

	sb.WriteString("### Quick Raid Actions (`txlink`)\n\n")
	enlistVanguard := txlink.NewLink("Enlist").AddArgs("classID", ClassVanguard, "callsign", "IronShield").URL()
	enlistArcanist := txlink.NewLink("Enlist").AddArgs("classID", ClassArcanist, "callsign", "EmberMage").URL()
	enlistRogue := txlink.NewLink("Enlist").AddArgs("classID", ClassRogue, "callsign", "NightBlade").URL()
	strikeBuilder := txlink.NewLink("Strike")
	specialBuilder := txlink.NewLink("SpecialStrike")
	if view.IsCustom && !siegeExpired {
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
	sb.WriteString("- **Rogue (`Shadow Flurry`)**: Deals 65 dmg and **2x Finisher Damage** when the Boss has an active debuff or is at or below Enrage threshold (`<= 30% HP`, or `<= 45% HP` under `Apex Frenzy`).\n")
	sb.WriteString("- **Boss Enrage (`<= 30% HP`, or `<= 45% HP` under `Apex Frenzy`)**: All raiders gain **+20% Overcharge Damage** and earn **Relic Badges** when the Boss falls.\n\n")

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
	siegeSuffix := ""
	if boss.IsCustom {
		siegeSuffix = " [CUSTOM SIEGE]"
	}
	sb.WriteString(ufmt.Sprintf("**Active Boss:** Wave %d / %d — **%s** (`%d / %d HP`)%s\n\n", boss.Wave, MaxWaves, boss.Name, boss.CurrentHP, boss.MaxHP, siegeSuffix))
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
		safeAddr := strings.NewReplacer("`", "", "\r", "", "\n", "").Replace(strings.TrimSpace(addrStr))
		sb.WriteString(ufmt.Sprintf("Address `%s` has not enlisted in Ironhearth Raid yet.\n", safeAddr))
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
	sb.WriteString(ufmt.Sprintf("- **Total Damage:** %d (Active Wave: %d)\n", rp.TotalDamage, activeWaveDamage(rp.Address.String())))
	sb.WriteString(ufmt.Sprintf("- **Boss Kills:** %d | **Total Strikes:** %d | **Architect Wins:** %d (%d Tokens) | **Cursed Wins:** %d (%d Slashes)\n", rp.BossKills, rp.StrikesCount, rp.ArchitectWins, rp.ArchitectTokens, rp.CursedWins, rp.CursedSlashes))
	sb.WriteString(ufmt.Sprintf("- **Claimable Bounty:** %s | **Total Earned:** %s\n", formatGNOT(rp.ClaimableUgnot), formatGNOT(rp.TotalEarnedUgnot)))
	return sb.String()
}

func renderCursedRooms() string {
	var sb strings.Builder
	sb.WriteString("# Cursed Raid: Dark Pact (Commit-Reveal)\n\n")
	sb.WriteString(renderNav() + "\n\n")
	sb.WriteString(renderCursedPhaseSVGMarkdown(len(cursedRoomIDs)) + "\n\n")

	createURL := txlink.NewLink("CreateCursedRoom").AddArgs("bossName", "Dread PactFiend", "maxPlayers", "3").SetSend("500000ugnot").URL()
	sb.WriteString(ufmt.Sprintf("- **Quick Action:** [Create 3-Player Cursed Room (0.50 GNOT)](%s)\n\n", createURL))

	if len(cursedRoomIDs) == 0 {
		sb.WriteString("_No Cursed Raid lobbies created yet. Create a 3–5 player commit-reveal room above._\n")
		return sb.String()
	}

	sb.WriteString("| Room | Boss | Phase | Round | Players | Pool | Boss HP | Domain |\n")
	sb.WriteString("|---:|---|---|---:|---:|---:|---:|---|\n")
	for i := len(cursedRoomIDs) - 1; i >= 0; i-- {
		r, ok := cursedRooms.Get(strconv.Itoa(cursedRoomIDs[i])).(*CursedRoom)
		if !ok || r == nil {
			continue
		}
		domain := "-"
		if r.ActiveRound != nil {
			domain = r.ActiveRound.Domain
		}
		sb.WriteString(ufmt.Sprintf("| #%d | %s | `%s` | %d/%d | %d/%d | %s | %d/%d | `%s` |\n",
			r.ID, r.BossName, r.Phase, r.Round, CursedMaxRounds, len(r.Players), r.MaxPlayers,
			formatGNOT(r.PoolUgnot), r.BossHP, r.BossMaxHP, domain))
	}
	return sb.String()
}

func renderPlugins() string {
	var sb strings.Builder
	sb.WriteString("# Registered Boss Plugins (Cross-Realm)\n\n")
	sb.WriteString(renderNav() + "\n\n")
	sb.WriteString("External Gno code realms can implement `BossPlugin` and register via `RegisterBossPlugin(cur, pluginID, plugin)`. Counter modifiers are sandbox-clamped to `[-35%, +35%]`.\n\n")

	if len(pluginOrder) == 0 {
		sb.WriteString("_No external BossPlugins registered yet._\n")
		return sb.String()
	}

	sb.WriteString("| ID | Name | Archetype | Carapace | Trait | Spawns | Source Realm |\n")
	sb.WriteString("|---|---|---|---|---|---:|---|\n")
	for _, id := range pluginOrder {
		rec, ok := bossPlugins.Get(id).(*RegisteredPlugin)
		if !ok || rec == nil {
			continue
		}
		sb.WriteString(ufmt.Sprintf("| `%s` | %s | `%s` | `%s` | `%s` | %d | `%s` |\n",
			rec.ID, rec.Name, rec.Archetype, rec.Carapace, rec.Trait, rec.SpawnCount, rec.PkgPath))
	}
	return sb.String()
}

func renderVaultAudit() string {
	a := computeVaultAudit()
	status := "SOLVENT"
	if !a.Solvent {
		status = "ALERT"
	}
	var sb strings.Builder
	sb.WriteString("# Vault Audit & Conservation Invariants\n\n")
	sb.WriteString(renderNav() + "\n\n")
	sb.WriteString(ufmt.Sprintf("**Solvency Status:** `%s` | **Drift:** `%d ugnot` | **DNA Generation:** `#%d` (`%s`)\n\n",
		status, a.DriftUgnot, a.GenomeGeneration, a.GenomeLineageHash))

	sb.WriteString("| Ledger Metric | Amount (ugnot) | Formatted |\n")
	sb.WriteString("|---|---:|---:|\n")
	sb.WriteString(ufmt.Sprintf("| Total Deposited | %d | %s |\n", a.TotalDepositedUgnot, formatGNOT(a.TotalDepositedUgnot)))
	sb.WriteString(ufmt.Sprintf("| Total Withdrawn | %d | %s |\n", a.TotalWithdrawnUgnot, formatGNOT(a.TotalWithdrawnUgnot)))
	sb.WriteString(ufmt.Sprintf("| **Net Vault Balance** | **%d** | **%s** |\n", a.NetVaultUgnot, formatGNOT(a.NetVaultUgnot)))
	sb.WriteString(ufmt.Sprintf("| Raider Claimable Escrow | %d | %s |\n", a.ClaimableUgnot, formatGNOT(a.ClaimableUgnot)))
	sb.WriteString(ufmt.Sprintf("| Active Boss Bounty Pool | %d | %s |\n", a.ActiveBossPoolUgnot, formatGNOT(a.ActiveBossPoolUgnot)))
	sb.WriteString(ufmt.Sprintf("| Saved NPC Boss Pool | %d | %s |\n", a.SavedNpcPoolUgnot, formatGNOT(a.SavedNpcPoolUgnot)))
	sb.WriteString(ufmt.Sprintf("| Cursed Raid Escrow | %d | %s |\n", a.CursedEscrowUgnot, formatGNOT(a.CursedEscrowUgnot)))
	sb.WriteString(ufmt.Sprintf("| **Total Accounted** | **%d** | **%s** |\n\n", a.TotalAccountedUgnot, formatGNOT(a.TotalAccountedUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Top-K Leaderboard Cache:** `%d / 64` | **Total Raiders:** `%d` | **Plugins:** `%d` | **Cursed Rooms:** `%d`\n",
		a.LeaderboardCached, a.TotalRaiders, a.RegisteredPlugins, a.TotalCursedRooms))
	return sb.String()
}
