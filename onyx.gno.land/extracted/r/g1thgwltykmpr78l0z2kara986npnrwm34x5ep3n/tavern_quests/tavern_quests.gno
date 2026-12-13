package tavern_quests

import (
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1thgwltykmpr78l0z2kara986npnrwm34x5ep3n/tavern_inn"
)

const (
	recentClaimsLimit = 50
	leaderboardLimit  = 20
)

// QuestProfile is a value snapshot of a regular's quest progress.
type QuestProfile struct {
	QuestPoints    int64
	WeeksCompleted int64
	QuestStreak    int64
	LastClaimWeek  int64
}

type claimEntry struct {
	week   int64
	addr   address
	points int64
}

type ranking struct {
	addr  address
	score int64
}

type leaderboard struct {
	entries [leaderboardLimit]ranking
	count   int
}

var (
	profiles = avl.NewTree()

	recentClaims [recentClaimsLimit]claimEntry
	claimsHead   int
	claimsCount  int
	topByPoints  leaderboard

	totalProfiles int64
	totalClaims   int64
)

// ClaimWeekly awards Quest Points for this week's Hearth check-in and active streak.
func ClaimWeekly(cur realm) string {
	caller := cur.Previous()
	if caller == nil || !caller.IsUserCall() {
		panic("direct user call required")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("attached coins are not accepted")
	}
	week := CurrentWeek()
	if week <= 0 {
		panic("invalid block week")
	}

	addr := caller.Address()
	if !tavern_inn.IsRegular(addr) {
		panic("check in at the Hearth first")
	}
	streak := tavern_inn.EffectiveStreak(addr)
	if streak < 1 {
		panic("an active Hearth streak is required")
	}
	reg, ok := tavern_inn.GetRegular(addr)
	if !ok || reg.LastCheckInDay/7 != week {
		panic("check in at the Hearth this week")
	}
	profile := findQuestProfile(addr)
	if profile != nil && week <= profile.LastClaimWeek {
		panic("already claimed this week or later")
	}

	points := int64(10)
	switch {
	case streak >= 7:
		points = 20
	case streak >= 3:
		points = 15
	}
	if profile == nil {
		profile = &QuestProfile{}
		profiles.Set(addr.String(), profile)
		totalProfiles++
	}
	if profile.LastClaimWeek == week-1 {
		profile.QuestStreak++
	} else {
		profile.QuestStreak = 1
	}
	profile.QuestPoints += points
	profile.WeeksCompleted++
	profile.LastClaimWeek = week

	totalClaims++
	appendClaim(claimEntry{week: week, addr: addr, points: points})
	topByPoints.update(ranking{addr: addr, score: profile.QuestPoints})
	return ufmt.Sprintf("Week %d claimed. Earned %d Quest Points (%d total). Weeks completed: %d.",
		week, points, profile.QuestPoints, profile.WeeksCompleted)
}

func findQuestProfile(addr address) *QuestProfile {
	profile, _ := profiles.Get(addr.String()).(*QuestProfile)
	return profile
}

func appendClaim(entry claimEntry) {
	recentClaims[claimsHead] = entry
	claimsHead = (claimsHead + 1) % recentClaimsLimit
	if claimsCount < recentClaimsLimit {
		claimsCount++
	}
}

func recentClaim(index int) claimEntry {
	return recentClaims[(claimsHead+recentClaimsLimit-1-index)%recentClaimsLimit]
}

// Scores only increase, so updating the changed profile preserves the top 20.
func (board *leaderboard) update(candidate ranking) {
	for i := 0; i < board.count; i++ {
		if board.entries[i].addr == candidate.addr {
			copy(board.entries[i:board.count-1], board.entries[i+1:board.count])
			board.count--
			break
		}
	}

	index := 0
	for index < board.count {
		entry := board.entries[index]
		if candidate.score > entry.score || (candidate.score == entry.score && candidate.addr.String() < entry.addr.String()) {
			break
		}
		index++
	}
	if index == leaderboardLimit {
		return
	}
	if board.count < leaderboardLimit {
		board.count++
	}
	copy(board.entries[index+1:board.count], board.entries[index:board.count-1])
	board.entries[index] = candidate
}

// GetQuestProfile returns a detached value and whether the address has claimed.
func GetQuestProfile(addr address) (QuestProfile, bool) {
	profile := findQuestProfile(addr)
	if profile == nil {
		return QuestProfile{}, false
	}
	return *profile, true
}

// HasClaimedWeek reports whether week is the address's latest claim week.
func HasClaimedWeek(addr address, week int64) bool {
	profile := findQuestProfile(addr)
	return profile != nil && profile.LastClaimWeek == week
}

// CurrentWeek returns the UTC week index measured from the Unix epoch.
func CurrentWeek() int64 {
	return time.Now().Unix() / (86400 * 7)
}

// Stats returns the total profiles, total claims, and current UTC week index.
func Stats() (profiles, claims, currentWeek int64) {
	return totalProfiles, totalClaims, CurrentWeek()
}
