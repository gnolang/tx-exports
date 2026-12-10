package oathbook

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g19rxtv3j4wwufzvmgs86jmspc38w5eyd22lq0ug/streak"
)

// GetOathJSON returns a complete JSON representation of a single Oath for vm/qeval clients.
func GetOathJSON(oathID uint64) string {
	o := getOath(oathID)
	if o == nil {
		return `{"error":"oath not found"}`
	}
	return marshalOathJSON(o, time.Now().Unix(), true)
}

// ListOathsJSON returns a paginated, newest-first JSON list of Oaths.
// statusFilter accepts "", "all", "active", "completed", "expired", "claimable", or "expirable".
func ListOathsJSON(offset int, limit int, statusFilter string) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 {
		limit = 20
	}
	if limit > 100 {
		limit = 100
	}

	filter := strings.ToLower(strings.TrimSpace(statusFilter))
	nowUnix := time.Now().Unix()

	matched := make([]*Oath, 0)
	oaths.ReverseIterate("", "", func(_ string, value any) bool {
		o := value.(*Oath)
		if matchesStatusFilter(o, filter, nowUnix) {
			matched = append(matched, o)
		}
		return false
	})

	total := len(matched)
	start := offset
	if start > total {
		start = total
	}
	end := start + limit
	if end > total {
		end = total
	}

	var sb strings.Builder
	sb.WriteString(`{"total":`)
	sb.WriteString(strconv.Itoa(total))
	sb.WriteString(`,"offset":`)
	sb.WriteString(strconv.Itoa(offset))
	sb.WriteString(`,"limit":`)
	sb.WriteString(strconv.Itoa(limit))
	sb.WriteString(`,"items":[`)
	for i := start; i < end; i++ {
		if i > start {
			sb.WriteString(",")
		}
		sb.WriteString(marshalOathJSON(matched[i], nowUnix, false))
	}
	sb.WriteString(`]}`)
	return sb.String()
}

// GetStatsJSON returns global protocol metrics and parameters as JSON.
func GetStatsJSON() string {
	var sb strings.Builder
	sb.WriteString(`{`)
	sb.WriteString(`"total_oaths":` + strconv.FormatUint(totalOaths, 10))
	sb.WriteString(`,"active_oaths":` + strconv.FormatUint(activeOaths, 10))
	sb.WriteString(`,"completed_oaths":` + strconv.FormatUint(completedOaths, 10))
	sb.WriteString(`,"expired_oaths":` + strconv.FormatUint(expiredOaths, 10))
	sb.WriteString(`,"total_escrowed_ugnot":` + strconv.FormatInt(totalEscrowedUgnot, 10))
	sb.WriteString(`,"total_volume_ugnot":` + strconv.FormatInt(totalVolumeUgnot, 10))
	sb.WriteString(`,"total_claimed_ugnot":` + strconv.FormatInt(totalClaimedUgnot, 10))
	sb.WriteString(`,"total_slashed_ugnot":` + strconv.FormatInt(totalSlashedUgnot, 10))
	sb.WriteString(`,"total_keeper_rewards_ugnot":` + strconv.FormatInt(totalKeeperRewardsUgnot, 10))
	sb.WriteString(`,"total_check_ins":` + strconv.FormatUint(totalCheckIns, 10))
	sb.WriteString(`,"total_cheers":` + strconv.FormatUint(totalCheers, 10))
	sb.WriteString(`,"min_stake_ugnot":` + strconv.FormatInt(MinStakeUgnot, 10))
	sb.WriteString(`,"min_sponsor_ugnot":` + strconv.FormatInt(MinSponsorUgnot, 10))
	sb.WriteString(`,"beneficiary_bps":` + strconv.FormatInt(BeneficiaryBps, 10))
	sb.WriteString(`,"keeper_bps":` + strconv.FormatInt(KeeperBps, 10))
	sb.WriteString(`}`)
	return sb.String()
}

// GetUserJSON returns a user's accountability profile and oath IDs as JSON.
func GetUserJSON(addr string) string {
	addr = strings.TrimSpace(addr)
	u := getUser(addr)
	if u == nil {
		return `{"address":` + jsonString(addr) + `,"found":false,"completed_count":0,"oath_ids":[]}`
	}
	var sb strings.Builder
	sb.WriteString(`{"address":` + jsonString(u.Address.String()))
	sb.WriteString(`,"found":true`)
	sb.WriteString(`,"created_count":` + strconv.Itoa(u.CreatedCount))
	sb.WriteString(`,"completed_count":` + strconv.Itoa(u.CompletedCount))
	sb.WriteString(`,"expired_count":` + strconv.Itoa(u.ExpiredCount))
	sb.WriteString(`,"best_streak":` + strconv.Itoa(u.BestStreak))
	sb.WriteString(`,"total_staked_ugnot":` + strconv.FormatInt(u.TotalStakedUgnot, 10))
	sb.WriteString(`,"total_claimed_ugnot":` + strconv.FormatInt(u.TotalClaimedUgnot, 10))
	sb.WriteString(`,"total_slashed_ugnot":` + strconv.FormatInt(u.TotalSlashedUgnot, 10))
	sb.WriteString(`,"total_sponsored_ugnot":` + strconv.FormatInt(u.TotalSponsoredUgnot, 10))
	sb.WriteString(`,"total_keeper_earned_ugnot":` + strconv.FormatInt(u.TotalKeeperEarnedUgnot, 10))
	sb.WriteString(`,"oath_ids":[`)
	for i, id := range u.OathIDs {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(strconv.FormatUint(id, 10))
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func matchesStatusFilter(o *Oath, filter string, nowUnix int64) bool {
	if filter == "" || filter == "all" {
		return true
	}
	eff := o.Tracker.EffectiveStatus(nowUnix)
	switch filter {
	case "active":
		return eff == streak.StatusActive && !o.Settled
	case "completed":
		return eff == streak.StatusCompleted
	case "expired":
		return eff == streak.StatusExpired
	case "claimable":
		return o.Tracker.Status == streak.StatusCompleted && !o.Settled && !o.Claimed
	case "expirable":
		return eff == streak.StatusExpired && !o.Settled
	default:
		return false
	}
}

func marshalOathJSON(o *Oath, nowUnix int64, includeDetails bool) string {
	eff := o.Tracker.EffectiveStatus(nowUnix)
	var sb strings.Builder
	sb.WriteString(`{`)
	sb.WriteString(`"id":` + strconv.FormatUint(o.ID, 10))
	sb.WriteString(`,"creator":` + jsonString(o.Creator.String()))
	sb.WriteString(`,"beneficiary":` + jsonString(o.Beneficiary.String()))
	sb.WriteString(`,"title":` + jsonString(o.Title))
	sb.WriteString(`,"description":` + jsonString(o.Description))
	sb.WriteString(`,"stake_ugnot":` + strconv.FormatInt(o.StakeUgnot, 10))
	sb.WriteString(`,"sponsor_pool_ugnot":` + strconv.FormatInt(o.SponsorPoolUgnot, 10))
	sb.WriteString(`,"total_pool_ugnot":` + strconv.FormatInt(o.TotalPoolUgnot(), 10))
	sb.WriteString(`,"status":` + jsonString(string(o.Tracker.Status)))
	sb.WriteString(`,"effective_status":` + jsonString(string(eff)))
	sb.WriteString(`,"count":` + strconv.Itoa(o.Tracker.Count))
	sb.WriteString(`,"target_count":` + strconv.Itoa(o.Tracker.TargetCount))
	sb.WriteString(`,"best_streak":` + strconv.Itoa(o.Tracker.BestStreak))
	sb.WriteString(`,"progress_percent":` + strconv.Itoa(o.Tracker.ProgressPercent()))
	sb.WriteString(`,"window_secs":` + strconv.FormatInt(o.Tracker.WindowSecs, 10))
	sb.WriteString(`,"cooldown_secs":` + strconv.FormatInt(o.Tracker.CooldownSecs, 10))
	sb.WriteString(`,"created_at_unix":` + strconv.FormatInt(o.Tracker.CreatedAtUnix, 10))
	sb.WriteString(`,"created_height":` + strconv.FormatInt(o.CreatedHeight, 10))
	sb.WriteString(`,"last_checkin_unix":` + strconv.FormatInt(o.Tracker.LastCheckInUnix, 10))
	sb.WriteString(`,"completed_at_unix":` + strconv.FormatInt(o.Tracker.CompletedAtUnix, 10))
	sb.WriteString(`,"deadline_unix":` + strconv.FormatInt(o.Tracker.DeadlineUnix(), 10))
	sb.WriteString(`,"next_checkin_unix":` + strconv.FormatInt(o.Tracker.NextAllowedCheckInUnix(), 10))
	sb.WriteString(`,"remaining_secs":` + strconv.FormatInt(o.Tracker.RemainingSecs(nowUnix), 10))
	sb.WriteString(`,"cooldown_remaining_secs":` + strconv.FormatInt(o.Tracker.CooldownRemainingSecs(nowUnix), 10))
	sb.WriteString(`,"claimed":` + strconv.FormatBool(o.Claimed))
	sb.WriteString(`,"settled":` + strconv.FormatBool(o.Settled))
	sb.WriteString(`,"settled_at_unix":` + strconv.FormatInt(o.SettledAtUnix, 10))
	sb.WriteString(`,"keeper":` + jsonString(o.Keeper.String()))
	sb.WriteString(`,"keeper_reward_ugnot":` + strconv.FormatInt(o.KeeperRewardUgnot, 10))
	sb.WriteString(`,"beneficiary_payout_ugnot":` + strconv.FormatInt(o.BeneficiaryPayoutUgnot, 10))
	sb.WriteString(`,"checkin_count":` + strconv.Itoa(len(o.CheckIns)))
	sb.WriteString(`,"sponsor_count":` + strconv.Itoa(len(o.Sponsors)))
	sb.WriteString(`,"cheer_count":` + strconv.Itoa(len(o.Cheers)))

	if includeDetails {
		sb.WriteString(`,"check_ins":[`)
		for i, c := range o.CheckIns {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`{"index":` + strconv.Itoa(c.Index))
			sb.WriteString(`,"timestamp_unix":` + strconv.FormatInt(c.TimestampUnix, 10))
			sb.WriteString(`,"block_height":` + strconv.FormatInt(c.BlockHeight, 10))
			sb.WriteString(`,"proof_url":` + jsonString(c.ProofURL))
			sb.WriteString(`,"note":` + jsonString(c.Note) + `}`)
		}
		sb.WriteString(`],"sponsors":[`)
		for i, s := range o.Sponsors {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`{"sponsor":` + jsonString(s.Sponsor.String()))
			sb.WriteString(`,"amount_ugnot":` + strconv.FormatInt(s.AmountUgnot, 10))
			sb.WriteString(`,"note":` + jsonString(s.Note))
			sb.WriteString(`,"timestamp_unix":` + strconv.FormatInt(s.TimestampUnix, 10) + `}`)
		}
		sb.WriteString(`],"cheers":[`)
		for i, ch := range o.Cheers {
			if i > 0 {
				sb.WriteString(",")
			}
			sb.WriteString(`{"author":` + jsonString(ch.Author.String()))
			sb.WriteString(`,"message":` + jsonString(ch.Message))
			sb.WriteString(`,"timestamp_unix":` + strconv.FormatInt(ch.TimestampUnix, 10) + `}`)
		}
		sb.WriteString(`]`)
	}

	sb.WriteString(`}`)
	return sb.String()
}

// jsonString deterministically escapes a string as a valid RFC 8259 JSON string literal.
func jsonString(s string) string {
	var sb strings.Builder
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\b':
			sb.WriteString(`\b`)
		case '\f':
			sb.WriteString(`\f`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				const hexDigits = "0123456789abcdef"
				sb.WriteByte(hexDigits[c>>4])
				sb.WriteByte(hexDigits[c&0x0f])
			} else {
				sb.WriteByte(c)
			}
		}
	}
	sb.WriteByte('"')
	return sb.String()
}
