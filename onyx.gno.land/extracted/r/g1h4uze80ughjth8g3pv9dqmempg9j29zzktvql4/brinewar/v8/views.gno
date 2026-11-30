package brinewar

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

var active avl.Tree

func track(b *Battle) {
	for _, s := range b.Sides {
		if s.Captain == "" {
			continue
		}
		if b.Status == Finished || b.Status == Cancelled {
			if id, ok := active.Get(s.Captain.String()).(int); ok && id == b.ID {
				active.Remove(s.Captain.String())
			}
			continue
		}
		active.Set(s.Captain.String(), b.ID)
	}
}

func ActiveBattleOf(addr address) int {
	if id, ok := active.Get(addr.String()).(int); ok {
		return id
	}
	return 0
}

func q(s string) string {
	return strconv.Quote(s)
}

func qn(s string) string {
	if s == "" {
		return "null"
	}
	return strconv.Quote(s)
}

func statusText(s Status) string {
	switch s {
	case Waiting:
		return "Waiting"
	case Playing:
		return "Playing"
	case Revealing:
		return "Revealing"
	default:
		return "Finished"
	}
}

func reasonText(r Reason) string {
	switch r {
	case FleetSunk:
		return "FleetSunk"
	case TimedOut:
		return "Timeout"
	case RevealTimedOut:
		return "RevealTimeout"
	case IllegalFleet:
		return "IllegalFleet"
	case Resigned:
		return "Resigned"
	case Withdrawn:
		return "Cancelled"
	default:
		return ""
	}
}

func rootText(s Side) string {
	if s.Captain == "" {
		return ""
	}
	return s.Root.String()
}

func turnOf(b *Battle) address {
	switch b.Status {
	case Playing:
		return b.Sides[b.late()].Captain
	case Revealing:
		return b.Sides[b.Winner].Captain
	default:
		return ""
	}
}

func GameJSON(id int) string {
	b, ok := find(id)
	if !ok {
		return "null"
	}
	mode := "PvP"
	if b.VsNauarch {
		mode = "VsNauarch"
	}
	winner := ""
	if b.Winner != NoSeat && (b.Status == Finished || b.Status == Revealing) {
		winner = b.Sides[b.Winner].Captain.String()
	}
	pending := "null"
	if b.Pending != NoCell {
		pending = strconv.Itoa(b.Pending)
	}
	var sb strings.Builder
	sb.WriteString(`{"id":` + strconv.Itoa(b.ID))
	sb.WriteString(`,"mode":` + q(mode))
	sb.WriteString(`,"tier":` + strconv.Itoa(b.Tier))
	sb.WriteString(`,"a":` + q(b.Sides[0].Captain.String()))
	sb.WriteString(`,"b":` + q(b.Sides[1].Captain.String()))
	sb.WriteString(`,"root_a":` + qn(rootText(b.Sides[0])))
	sb.WriteString(`,"root_b":` + qn(rootText(b.Sides[1])))
	sb.WriteString(`,"status":` + q(statusText(b.Status)))
	sb.WriteString(`,"turn":` + q(turnOf(b).String()))
	sb.WriteString(`,"deadline_block":` + strconv.FormatInt(b.Deadline, 10))
	sb.WriteString(`,"winner":` + qn(winner))
	sb.WriteString(`,"finish_reason":` + qn(reasonText(b.Reason)))
	sb.WriteString(`,"hits_on_a":` + strconv.Itoa(b.Sides[0].Hits))
	sb.WriteString(`,"hits_on_b":` + strconv.Itoa(b.Sides[1].Hits))
	fired := b.Shots
	if b.Status == Playing && b.Pending != NoCell {
		fired++
	}
	sb.WriteString(`,"shots":` + strconv.Itoa(fired))
	sb.WriteString(`,"pending_index":` + pending)
	sb.WriteString(`,"revealed_a":` + strconv.FormatBool(b.Sides[0].Revealed))
	sb.WriteString(`,"revealed_b":` + strconv.FormatBool(b.Sides[1].Revealed))
	sb.WriteString(`,"created_block":` + strconv.FormatInt(b.Opened, 10))
	sb.WriteString(`,"stake":` + q(strconv.FormatInt(b.Stake, 10)))
	sb.WriteString(`,"scored":` + strconv.FormatBool(b.scored()))
	sb.WriteString(`,"fleet_a":` + qn(b.Sides[0].Fleet))
	sb.WriteString(`,"fleet_b":` + qn(b.Sides[1].Fleet))
	sb.WriteString(`,"farewell_said":false}`)
	return sb.String()
}

func HistoryJSON(id int) string {
	b, ok := find(id)
	if !ok {
		return "[]"
	}
	var sb strings.Builder
	sb.WriteString("[")
	n := 0
	for i := 0; i+1 < len(b.Log); i += 2 {
		by := int(b.Log[i+1] & 1)
		result := "Miss"
		if b.Log[i+1]&2 != 0 {
			result = "Hit"
		}
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(shotJSON(b, n, by, int(b.Log[i]), result))
		n++
	}
	if b.Status == Playing && b.Pending != NoCell {
		if n > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(shotJSON(b, n, b.Shooter, b.Pending, "Pending"))
	}
	sb.WriteString("]")
	return sb.String()
}

func shotJSON(b *Battle, n int, by int, cell int, result string) string {
	source := "Player"
	if b.VsNauarch && by == 1 {
		source = "Model"
	}
	return `{"n":` + strconv.Itoa(n) + `,"by":` + q(b.Sides[by].Captain.String()) + `,"index":` + strconv.Itoa(cell) + `,"result":` + q(result) + `,"block":0,"source":` + q(source) + `}`
}

func PlayerJSON(addr address) string {
	c, ok := captainOf(addr)
	if !ok {
		return "null"
	}
	r := rankOf(c.XP)
	next := "null"
	if r+1 < len(Ranks) {
		next = strconv.Itoa(Ranks[r+1].MinXP)
	}
	return `{"account_id":` + q(addr.String()) + `,"nickname":` + qn(c.Nick) + `,"display_name":` + q(name(addr)) + `,"gold":` + q(strconv.FormatInt(Gold.BalanceOf(addr), 10)) +
		`,"wins":` + strconv.Itoa(c.Wins) + `,"losses":` + strconv.Itoa(c.Losses) + `,"battles":` + strconv.Itoa(c.Battles) +
		`,"xp":` + strconv.Itoa(c.XP) + `,"rank":` + q(Ranks[r].Title) + `,"class":` + q(Ranks[r].Ship) + `,"next_rank_xp":` + next +
		`,"tower":` + strconv.Itoa(c.Wins) + `,"active":` + strconv.Itoa(ActiveBattleOf(addr)) + `,"skin":` + qn(equipped(c)) + `,"ladder":` + strconv.Itoa(c.Ladder) + `}`
}

func TreasuryJSON() string {
	return `{"account":` + q(nauarch.String()) + `,"balance":` + q(strconv.FormatInt(Treasury(), 10)) + `,"entry":` + q(strconv.FormatInt(EntryFee(), 10)) +
		`,"bounty":` + q(strconv.FormatInt(Bounty(), 10)) + `,"threshold":` + q(strconv.Itoa(EntryThreshold)) + `,"tiers":` + tiersJSON() + `,"cove_finders":` + strconv.Itoa(coveFinders) + `}`
}

func tiersJSON() string {
	var sb strings.Builder
	sb.WriteString("[")
	for i, t := range Tiers {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(`{"tier":` + strconv.Itoa(i) + `,"title":` + q(t.Title) + `,"name":` + q(t.Name) + `,"entry":` + q(strconv.FormatInt(TierEntry(i), 10)) + `,"bounty":` + q(strconv.FormatInt(TierBounty(i), 10)) + `}`)
	}
	sb.WriteString("]")
	return sb.String()
}

func AdmiraltyJSON() string {
	var sb strings.Builder
	sb.WriteString(`{"heat":[`)
	for i, h := range heat {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(strconv.Itoa(h))
	}
	sb.WriteString(`],"boards_counted":` + strconv.Itoa(boards) + `,"shots":`)
	intsJSON(&sb, shotHeat[:])
	sb.WriteString(`,"shot_boards":` + strconv.Itoa(shotBoards) + `,"nauarch_hide":`)
	intsJSON(&sb, nauarchHide[:])
	sb.WriteString(`,"nauarch_boards":` + strconv.Itoa(nauarchBoards) + `,"day":` + strconv.FormatInt(now()/BlocksPerDay, 10) + `}`)
	return sb.String()
}

func ConfigJSON() string {
	return `{"nauarch":` + q(nauarch.String()) + `,"owner":` + q(admin.Owner().String()) + `,"games":` + strconv.Itoa(nextID) + `,"players":` + strconv.Itoa(captains.Size()) + `,"start_gold":` + q(strconv.Itoa(StartGold)) +
		`,"base_entry":` + q(strconv.Itoa(BaseEntry)) + `,"entry_threshold":` + q(strconv.Itoa(EntryThreshold)) + `,"bounty_bps":` + strconv.Itoa(BountyBps) + `,"bounty_cap":` + q(strconv.Itoa(BountyCap)) +
		`,"lobby_timeout_blocks":` + strconv.Itoa(LobbyTimeout) + `,"move_timeout_blocks":` + strconv.Itoa(MoveTimeout) + `,"reveal_timeout_blocks":` + strconv.Itoa(RevealTimeout) + `,"scored_shots":` + strconv.Itoa(ScoredShots) + `}`
}

const CaptainsPageMax = 50

func CaptainsJSON(offset int, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 || limit > CaptainsPageMax {
		limit = CaptainsPageMax
	}
	var sb strings.Builder
	sb.WriteString(`{"total":` + strconv.Itoa(captains.Size()) + `,"captains":[`)
	n := 0
	captains.IterateByOffset(offset, limit, func(_ string, v any) bool {
		c := v.(*Captain)
		r := rankOf(c.XP)
		if n > 0 {
			sb.WriteString(",")
		}
		n++
		sb.WriteString(`{"account":` + q(c.Addr.String()) + `,"name":` + q(name(c.Addr)) + `,"rank":` + q(Ranks[r].Title) + `,"class":` + q(Ranks[r].Ship) +
			`,"xp":` + strconv.Itoa(c.XP) + `,"wins":` + strconv.Itoa(c.Wins) + `,"losses":` + strconv.Itoa(c.Losses) + `,"battles":` + strconv.Itoa(c.Battles) +
			`,"gold":` + q(strconv.FormatInt(Gold.BalanceOf(c.Addr), 10)) + `,"nauarch":` + strconv.FormatBool(c.Addr == nauarch) + `}`)
		return false
	})
	sb.WriteString("]}")
	return sb.String()
}
