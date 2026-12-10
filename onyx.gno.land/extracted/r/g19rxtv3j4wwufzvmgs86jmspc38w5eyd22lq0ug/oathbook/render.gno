package oathbook

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g19rxtv3j4wwufzvmgs86jmspc38w5eyd22lq0ug/streak"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves deterministic Markdown views for gnoweb and on-chain browsers.
// Supported routes:
//   - / or ""            : Protocol overview + live Oaths board
//   - /oath/<id>         : Detailed Oath card, heatmap, proof log, sponsors & cheers
//   - /user/<addr>       : User accountability profile, badges & Oaths
//   - /leaderboard       : Top verified finishers & keeper stats
func Render(path string) string {
	cleaned := strings.Trim(strings.TrimSpace(path), "/")
	if cleaned == "" {
		return renderHome()
	}

	parts := strings.Split(cleaned, "/")
	switch parts[0] {
	case "oath":
		if len(parts) < 2 {
			return "# 404 — Missing Oath ID\n\n[Back to Oathbook](" + RealmPath + ")"
		}
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# 404 — Invalid Oath ID\n\n[Back to Oathbook](" + RealmPath + ")"
		}
		return renderOathDetail(id)
	case "user":
		if len(parts) < 2 || strings.TrimSpace(parts[1]) == "" {
			return "# 404 — Missing User Address\n\n[Back to Oathbook](" + RealmPath + ")"
		}
		return renderUserProfile(parts[1])
	case "leaderboard":
		return renderLeaderboard()
	default:
		return "# 404 — Route Not Found\n\nUnknown route: `" + cleaned + "`\n\n[Back to Oathbook](" + RealmPath + ")"
	}
}

func renderHome() string {
	nowUnix := time.Now().Unix()
	var sb strings.Builder

	sb.WriteString("# Oathbook — On-Chain Accountability Escrow\n\n")
	sb.WriteString("Stake **GNOT** behind public goals, check in with verifiable proof on a windowed streak, attract community sponsors & cheers, claim **100%** upon completion, or face permissionless **90/10** beneficiary/keeper slashing on expiry.\n\n")
	sb.WriteString(ufmt.Sprintf("[Home](%s) · [Leaderboard](%s:leaderboard)\n\n", RealmPath, RealmPath))

	sb.WriteString("## Protocol Snapshot\n\n")
	sb.WriteString("| Total Oaths | Active | Completed | Expired | Locked Escrow | Total Volume | Check-Ins | Cheers |\n")
	sb.WriteString("|---:|---:|---:|---:|---:|---:|---:|---:|\n")
	sb.WriteString(ufmt.Sprintf("| %d | %d | %d | %d | %s | %s | %d | %d |\n\n",
		totalOaths, activeOaths, completedOaths, expiredOaths,
		formatGNOT(totalEscrowedUgnot), formatGNOT(totalVolumeUgnot),
		totalCheckIns, totalCheers,
	))

	sb.WriteString("## Recent Oaths\n\n")
	if oaths.Size() == 0 {
		sb.WriteString("_No Oaths sworn yet. Call `CreateOath` with at least 0.1 GNOT to swear the first Oath!_\n")
		return sb.String()
	}

	sb.WriteString("| # | Oath | Creator | Pool | Progress | Status | Window |\n")
	sb.WriteString("|---:|---|---|---:|---|---|---|\n")
	shown := 0
	oaths.ReverseIterate("", "", func(_ string, value any) bool {
		if shown >= 25 {
			return true
		}
		o := value.(*Oath)
		eff := o.Tracker.EffectiveStatus(nowUnix)
		bar := streak.RenderProgressBar(o.Tracker.Count, o.Tracker.TargetCount, 8)
		windowStr := streak.FormatDuration(o.Tracker.RemainingSecs(nowUnix))
		if eff == streak.StatusCompleted {
			if o.Claimed {
				windowStr = "Claimed"
			} else {
				windowStr = "Ready to claim"
			}
		} else if eff == streak.StatusExpired {
			if o.Settled {
				windowStr = "Slashed"
			} else {
				windowStr = "Expirable (10% keeper)"
			}
		}
		sb.WriteString(ufmt.Sprintf("| #%d | [%s](%s:oath/%d) | [%s](%s:user/%s) | %s | `%s` | %s | %s |\n",
			o.ID,
			escapeMD(o.Title), RealmPath, o.ID,
			shortAddr(o.Creator.String()), RealmPath, o.Creator.String(),
			formatGNOT(o.TotalPoolUgnot()),
			bar,
			statusBadge(eff, o.Claimed, o.Settled),
			windowStr,
		))
		shown++
		return false
	})

	return sb.String()
}

func renderOathDetail(id uint64) string {
	o := getOath(id)
	if o == nil {
		return ufmt.Sprintf("# 404 — Oath #%d Not Found\n\n[Back to Oathbook](%s)", id, RealmPath)
	}

	nowUnix := time.Now().Unix()
	eff := o.Tracker.EffectiveStatus(nowUnix)
	var sb strings.Builder

	sb.WriteString(ufmt.Sprintf("[← Oathbook](%s) · [Leaderboard](%s:leaderboard)\n\n", RealmPath, RealmPath))
	sb.WriteString(ufmt.Sprintf("# Oath #%d — %s\n\n", o.ID, escapeMD(o.Title)))
	if o.Description != "" {
		sb.WriteString(o.Description + "\n\n")
	}

	sb.WriteString("## Streak & Heatmap\n\n")
	sb.WriteString(o.Tracker.RenderSummary(nowUnix) + "\n\n")

	sb.WriteString("## Escrow Terms\n\n")
	sb.WriteString(ufmt.Sprintf("- **Status**: %s\n", statusBadge(eff, o.Claimed, o.Settled)))
	sb.WriteString(ufmt.Sprintf("- **Creator**: [%s](%s:user/%s)\n", o.Creator.String(), RealmPath, o.Creator.String()))
	sb.WriteString(ufmt.Sprintf("- **Beneficiary (on failure)**: [%s](%s:user/%s)\n", o.Beneficiary.String(), RealmPath, o.Beneficiary.String()))
	sb.WriteString(ufmt.Sprintf("- **Creator Stake**: %s\n", formatGNOT(o.StakeUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Sponsor Bonus Pool**: %s (%d sponsors)\n", formatGNOT(o.SponsorPoolUgnot), len(o.Sponsors)))
	sb.WriteString(ufmt.Sprintf("- **Total Escrowed Pool**: **%s**\n", formatGNOT(o.TotalPoolUgnot())))
	sb.WriteString(ufmt.Sprintf("- **Check-In Window**: %s (cooldown: %s)\n",
		streak.FormatDuration(o.Tracker.WindowSecs),
		streak.FormatDuration(o.Tracker.CooldownSecs),
	))
	sb.WriteString(ufmt.Sprintf("- **Created At**: %s (height %d)\n", formatUnix(o.Tracker.CreatedAtUnix), o.CreatedHeight))

	if eff == streak.StatusActive {
		sb.WriteString(ufmt.Sprintf("- **Next Deadline**: %s (%s remaining)\n",
			formatUnix(o.Tracker.DeadlineUnix()),
			streak.FormatDuration(o.Tracker.RemainingSecs(nowUnix)),
		))
		if cd := o.Tracker.CooldownRemainingSecs(nowUnix); cd > 0 {
			sb.WriteString(ufmt.Sprintf("- **Cooldown Remaining**: %s\n", streak.FormatDuration(cd)))
		}
	}
	if o.Claimed {
		sb.WriteString(ufmt.Sprintf("- **Claimed**: %s released 100%% to creator at %s\n",
			formatGNOT(o.TotalPoolUgnot()), formatUnix(o.SettledAtUnix)))
	} else if o.Settled && o.Tracker.Status == streak.StatusExpired {
		sb.WriteString(ufmt.Sprintf("- **Expired & Slashed**: %s to beneficiary, %s keeper reward to [%s](%s:user/%s) at %s\n",
			formatGNOT(o.BeneficiaryPayoutUgnot),
			formatGNOT(o.KeeperRewardUgnot),
			shortAddr(o.Keeper.String()), RealmPath, o.Keeper.String(),
			formatUnix(o.SettledAtUnix),
		))
	}

	sb.WriteString("\n## Verifiable Proof Log\n\n")
	if len(o.CheckIns) == 0 {
		sb.WriteString("_No check-ins recorded yet._\n")
	} else {
		sb.WriteString("| # | Time (UTC) | Height | Proof | Note |\n")
		sb.WriteString("|---:|---|---:|---|---|\n")
		for _, c := range o.CheckIns {
			proofCell := "—"
			if c.ProofURL != "" {
				proofCell = "`" + escapeMD(c.ProofURL) + "`"
			}
			noteCell := "—"
			if c.Note != "" {
				noteCell = escapeMD(c.Note)
			}
			sb.WriteString(ufmt.Sprintf("| %d | %s | %d | %s | %s |\n",
				c.Index, formatUnix(c.TimestampUnix), c.BlockHeight, proofCell, noteCell))
		}
	}

	sb.WriteString("\n## Sponsors\n\n")
	if len(o.Sponsors) == 0 {
		sb.WriteString("_No community sponsors yet._\n")
	} else {
		for _, s := range o.Sponsors {
			notePart := ""
			if s.Note != "" {
				notePart = " — \"" + escapeMD(s.Note) + "\""
			}
			sb.WriteString(ufmt.Sprintf("- **[%s](%s:user/%s)** added **%s**%s _(%s)_\n",
				shortAddr(s.Sponsor.String()), RealmPath, s.Sponsor.String(),
				formatGNOT(s.AmountUgnot), notePart, formatUnix(s.TimestampUnix)))
		}
	}

	sb.WriteString("\n## Community Cheers\n\n")
	if len(o.Cheers) == 0 {
		sb.WriteString("_No cheers yet. Send encouragement with `Cheer`!_\n")
	} else {
		for _, ch := range o.Cheers {
			sb.WriteString(ufmt.Sprintf("- **[%s](%s:user/%s)**: %s _(%s)_\n",
				shortAddr(ch.Author.String()), RealmPath, ch.Author.String(),
				escapeMD(ch.Message), formatUnix(ch.TimestampUnix)))
		}
	}

	return sb.String()
}

func renderUserProfile(addrStr string) string {
	u := getUser(addrStr)
	var sb strings.Builder

	sb.WriteString(ufmt.Sprintf("[← Oathbook](%s) · [Leaderboard](%s:leaderboard)\n\n", RealmPath, RealmPath))
	sb.WriteString(ufmt.Sprintf("# Profile — `%s`\n\n", addrStr))

	if u == nil {
		sb.WriteString("_No Oathbook activity recorded for this address yet._\n")
		return sb.String()
	}

	badges := "None yet"
	if u.CompletedCount > 0 {
		badges = ufmt.Sprintf("🏅 %d Verified Finisher", u.CompletedCount)
	}

	sb.WriteString(ufmt.Sprintf("- **Verified Finisher Badges**: **%s**\n", badges))
	sb.WriteString(ufmt.Sprintf("- **Best Streak**: %d check-ins\n", u.BestStreak))
	sb.WriteString(ufmt.Sprintf("- **Oaths Created / Completed / Expired**: %d / %d / %d\n",
		u.CreatedCount, u.CompletedCount, u.ExpiredCount))
	sb.WriteString(ufmt.Sprintf("- **Total Staked**: %s\n", formatGNOT(u.TotalStakedUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Total Claimed**: %s\n", formatGNOT(u.TotalClaimedUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Total Slashed**: %s\n", formatGNOT(u.TotalSlashedUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Total Sponsored**: %s\n", formatGNOT(u.TotalSponsoredUgnot)))
	sb.WriteString(ufmt.Sprintf("- **Keeper Rewards Earned**: %s\n\n", formatGNOT(u.TotalKeeperEarnedUgnot)))

	sb.WriteString("## Sworn Oaths\n\n")
	if len(u.OathIDs) == 0 {
		sb.WriteString("_This address has not sworn any Oaths yet (sponsor/keeper activity only)._\n")
		return sb.String()
	}

	nowUnix := time.Now().Unix()
	sb.WriteString("| # | Title | Pool | Progress | Status |\n")
	sb.WriteString("|---:|---|---:|---|---|\n")
	for i := len(u.OathIDs) - 1; i >= 0; i-- {
		o := getOath(u.OathIDs[i])
		if o == nil {
			continue
		}
		eff := o.Tracker.EffectiveStatus(nowUnix)
		sb.WriteString(ufmt.Sprintf("| #%d | [%s](%s:oath/%d) | %s | `%s` | %s |\n",
			o.ID, escapeMD(o.Title), RealmPath, o.ID,
			formatGNOT(o.TotalPoolUgnot()),
			streak.RenderProgressBar(o.Tracker.Count, o.Tracker.TargetCount, 8),
			statusBadge(eff, o.Claimed, o.Settled),
		))
	}

	return sb.String()
}

func renderLeaderboard() string {
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("[← Oathbook](%s)\n\n", RealmPath))
	sb.WriteString("# Oathbook Leaderboard\n\n")

	profiles := make([]*UserProfile, 0, users.Size())
	users.Iterate("", "", func(_ string, value any) bool {
		profiles = append(profiles, value.(*UserProfile))
		return false
	})

	if len(profiles) == 0 {
		sb.WriteString("_No participants yet._\n")
		return sb.String()
	}

	// Deterministic insertion sort by CompletedCount desc, BestStreak desc, TotalClaimedUgnot desc, Address asc.
	for i := 1; i < len(profiles); i++ {
		cur := profiles[i]
		j := i - 1
		for j >= 0 && profileLess(cur, profiles[j]) {
			profiles[j+1] = profiles[j]
			j--
		}
		profiles[j+1] = cur
	}

	sb.WriteString("## Top Verified Finishers\n\n")
	sb.WriteString("| Rank | User | Badges | Best Streak | Claimed | Sponsored | Keeper Earned |\n")
	sb.WriteString("|---:|---|---:|---:|---:|---:|---:|\n")
	limit := len(profiles)
	if limit > 25 {
		limit = 25
	}
	for i := 0; i < limit; i++ {
		u := profiles[i]
		sb.WriteString(ufmt.Sprintf("| #%d | [%s](%s:user/%s) | 🏅 %d | %d | %s | %s | %s |\n",
			i+1,
			shortAddr(u.Address.String()), RealmPath, u.Address.String(),
			u.CompletedCount,
			u.BestStreak,
			formatGNOT(u.TotalClaimedUgnot),
			formatGNOT(u.TotalSponsoredUgnot),
			formatGNOT(u.TotalKeeperEarnedUgnot),
		))
	}
	return sb.String()
}

func profileLess(a, b *UserProfile) bool {
	if a.CompletedCount != b.CompletedCount {
		return a.CompletedCount > b.CompletedCount
	}
	if a.BestStreak != b.BestStreak {
		return a.BestStreak > b.BestStreak
	}
	if a.TotalClaimedUgnot != b.TotalClaimedUgnot {
		return a.TotalClaimedUgnot > b.TotalClaimedUgnot
	}
	return a.Address.String() < b.Address.String()
}

func statusBadge(eff streak.Status, claimed, settled bool) string {
	switch eff {
	case streak.StatusCompleted:
		if claimed {
			return "🏆 Claimed"
		}
		return "✅ Completed"
	case streak.StatusExpired:
		if settled {
			return "⚔️ Slashed"
		}
		return "⏰ Expired"
	default:
		return "🔥 Active"
	}
}

func formatGNOT(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	prefix := ""
	if neg {
		prefix = "-"
	}
	if frac == 0 {
		return ufmt.Sprintf("%s%d GNOT", prefix, whole)
	}
	fracStr := strconv.FormatInt(frac, 10)
	if len(fracStr) < 6 {
		fracStr = strings.Repeat("0", 6-len(fracStr)) + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return ufmt.Sprintf("%s%d.%s GNOT", prefix, whole, fracStr)
}

func shortAddr(a string) string {
	if len(a) <= 14 {
		return a
	}
	return a[:8] + "..." + a[len(a)-4:]
}

func formatUnix(u int64) string {
	if u <= 0 {
		return "—"
	}
	return time.Unix(u, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func escapeMD(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}
