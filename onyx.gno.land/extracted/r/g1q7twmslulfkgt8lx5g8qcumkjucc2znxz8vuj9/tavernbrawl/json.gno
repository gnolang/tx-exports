package tavernbrawl

import (
	"strconv"
	"strings"
)

// HeroJSON returns hero id's full record as a JSON object, or "" if the hero
// does not exist. Read-only (non-crossing), meant for vm/qeval from front-ends:
//
//	{"ID":1,"Name":"..","Class":"..","Owner":"g1..",
//	 "Stats":{"HP":..,"Attack":..,"Defense":..,"Speed":..},
//	 "Wins":0,"Losses":0,"Rating":1000,"MintedAt":..,"LastFight":..}
func HeroJSON(id int) string {
	h := getHero(id)
	if h == nil {
		return ""
	}
	var sb strings.Builder
	sb.WriteString(`{"ID":`)
	sb.WriteString(strconv.Itoa(h.ID))
	sb.WriteString(`,"Name":`)
	sb.WriteString(jsonString(h.Name))
	sb.WriteString(`,"Class":`)
	sb.WriteString(jsonString(h.Class))
	sb.WriteString(`,"Owner":`)
	sb.WriteString(jsonString(h.Owner.String()))
	sb.WriteString(`,"Stats":`)
	sb.WriteString(statsJSON(h.Stats))
	sb.WriteString(`,"Wins":`)
	sb.WriteString(strconv.Itoa(h.Wins))
	sb.WriteString(`,"Losses":`)
	sb.WriteString(strconv.Itoa(h.Losses))
	sb.WriteString(`,"Rating":`)
	sb.WriteString(strconv.Itoa(h.Rating))
	sb.WriteString(`,"MintedAt":`)
	sb.WriteString(strconv.FormatInt(h.MintedAt, 10))
	sb.WriteString(`,"LastFight":`)
	sb.WriteString(strconv.FormatInt(h.LastFight, 10))
	sb.WriteString(`}`)
	return sb.String()
}

// BattleJSON returns battle id's full record as a JSON object, or "" if the
// battle does not exist. The seed is a decimal string (uint64 does not fit in
// a JS number). winner is 0 if the challenger won, 1 if the defender won.
//
//	{"id":1,"height":..,"seed":"123..","challengerId":..,"defenderId":..,
//	 "snapshot":[{Stats},{Stats}],"winnerId":..,"winner":0,"ratingDelta":..,
//	 "rounds":[{"attacker":0,"damage":..,"crit":false,"dodged":false,"hpLeft":[a,b]},..]}
func BattleJSON(id int) string {
	b := getBattle(id)
	if b == nil {
		return ""
	}
	winner := 0
	if b.WinnerID != b.ChallengerID {
		winner = 1
	}
	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.Itoa(b.ID))
	sb.WriteString(`,"height":`)
	sb.WriteString(strconv.FormatInt(b.Height, 10))
	sb.WriteString(`,"seed":"`)
	sb.WriteString(strconv.FormatUint(b.Seed, 10))
	sb.WriteString(`","challengerId":`)
	sb.WriteString(strconv.Itoa(b.ChallengerID))
	sb.WriteString(`,"defenderId":`)
	sb.WriteString(strconv.Itoa(b.DefenderID))
	sb.WriteString(`,"snapshot":[`)
	sb.WriteString(statsJSON(b.Snapshot[0]))
	sb.WriteString(`,`)
	sb.WriteString(statsJSON(b.Snapshot[1]))
	sb.WriteString(`],"winnerId":`)
	sb.WriteString(strconv.Itoa(b.WinnerID))
	sb.WriteString(`,"winner":`)
	sb.WriteString(strconv.Itoa(winner))
	sb.WriteString(`,"ratingDelta":`)
	sb.WriteString(strconv.Itoa(b.RatingDelta))
	sb.WriteString(`,"rounds":[`)
	for i, r := range b.Rounds {
		if i > 0 {
			sb.WriteString(`,`)
		}
		sb.WriteString(`{"attacker":`)
		sb.WriteString(strconv.Itoa(r.Attacker))
		sb.WriteString(`,"damage":`)
		sb.WriteString(strconv.Itoa(r.Damage))
		sb.WriteString(`,"crit":`)
		sb.WriteString(strconv.FormatBool(r.Crit))
		sb.WriteString(`,"dodged":`)
		sb.WriteString(strconv.FormatBool(r.Dodged))
		sb.WriteString(`,"hpLeft":[`)
		sb.WriteString(strconv.Itoa(r.HPLeft[0]))
		sb.WriteString(`,`)
		sb.WriteString(strconv.Itoa(r.HPLeft[1]))
		sb.WriteString(`]}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func statsJSON(s Stats) string {
	return `{"HP":` + strconv.Itoa(s.HP) +
		`,"Attack":` + strconv.Itoa(s.Attack) +
		`,"Defense":` + strconv.Itoa(s.Defense) +
		`,"Speed":` + strconv.Itoa(s.Speed) + `}`
}

// jsonString quotes s as a JSON string literal, escaping quotes, backslashes
// and control characters. Non-ASCII UTF-8 is passed through unchanged.
func jsonString(s string) string {
	const hex = "0123456789abcdef"
	var sb strings.Builder
	sb.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			sb.WriteString(`\"`)
		case '\\':
			sb.WriteString(`\\`)
		case '\n':
			sb.WriteString(`\n`)
		case '\r':
			sb.WriteString(`\r`)
		case '\t':
			sb.WriteString(`\t`)
		default:
			if c < 0x20 {
				sb.WriteString(`\u00`)
				sb.WriteByte(hex[c>>4])
				sb.WriteByte(hex[c&0xf])
			} else {
				sb.WriteByte(c)
			}
		}
	}
	sb.WriteByte('"')
	return sb.String()
}
