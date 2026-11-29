package neondistrict

import (
	"chain/runtime"
	"strconv"
	"strings"

	nl "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/neonlib"
)

// JSON views for the web client (read with vm/qeval). Player-supplied strings
// are restricted to [A-Za-z0-9 _-] by neonlib.ValidName/ValidTag, and jstr
// escapes anyway as defence in depth.

func jstr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c < 0x20:
			b.WriteString(" ")
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func jkv(k, v string) string { return jstr(k) + ":" + v }

// StateJSON returns the public city state as JSON.
func StateJSON() string {
	t := now()
	var b strings.Builder
	b.WriteString("{")
	b.WriteString(jkv("now", i64(t)) + "," + jkv("height", i64(runtime.ChainHeight())) + ",")
	b.WriteString(jkv("players", itoa(players.Size())) + "," + jkv("cars", itoa(carInfos.Size())) + ",")
	b.WriteString(jkv("paused", strconv.FormatBool(paused)) + ",")
	b.WriteString(jstr("districts") + ":[")
	for i := 0; i < nl.NumDistricts; i++ {
		d := districts[i]
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{" + jkv("id", itoa(i)) + "," + jkv("owner", jstr(d.Owner.String())) + "," + jkv("crew", itoa(ownerCrew(d.Owner))) + "," +
			jkv("defense", itoa(DefensePower(d))) + "," + jkv("fort", itoa(d.Defense)) + "," + jkv("pending", i64(pending(d, t))) + "," + jkv("ownerName", jstr(ownerName(d.Owner))) + "}")
	}
	b.WriteString("]," + jstr("crews") + ":[")
	n := 0
	crews.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Crew)
		if n > 0 {
			b.WriteString(",")
		}
		mem := make([]string, 0, len(c.Members))
		for _, m := range c.Members {
			mem = append(mem, jstr(m.String()))
		}
		b.WriteString("{" + jkv("id", itoa(c.ID)) + "," + jkv("name", jstr(c.Name)) + "," + jkv("tag", jstr(c.Tag)) + "," + jkv("boss", jstr(c.Boss.String())) + "," +
			jkv("members", "["+strings.Join(mem, ",")+"]") + "," + jkv("turf", itoa(crewTurf(getPlayer(c.Boss)))) + "," + jkv("rep", i64(crewRep(c))) + "}")
		n++
		return n >= 50
	})
	b.WriteString("]," + jstr("top") + ":[")
	first := true
	for _, a := range top {
		p := getPlayer(a)
		if p == nil {
			continue
		}
		if !first {
			b.WriteString(",")
		}
		first = false
		b.WriteString("{" + jkv("addr", jstr(a.String())) + "," + jkv("name", jstr(p.Name)) + "," + jkv("rep", i64(p.Rep)) + "," + jkv("turf", itoa(p.Turf)) + "," + jkv("stars", itoa(p.stars(t))) + "}")
	}
	b.WriteString("]," + jstr("events") + ":[")
	for i := len(events) - 1; i >= 0; i-- {
		if i < len(events)-1 {
			b.WriteString(",")
		}
		b.WriteString("{" + jkv("t", i64(events[i].T)) + "," + jkv("msg", jstr(events[i].Msg)) + "}")
	}
	b.WriteString("]}")
	return b.String()
}

func ownerName(a address) string {
	if a == "" {
		return ""
	}
	return playerName(a)
}

// PlayerJSON returns one player's private-ish dashboard as JSON.
func PlayerJSON(addr string) string {
	a := address(addr)
	p := getPlayer(a)
	if p == nil {
		return "{" + jkv("registered", "false") + "," + jkv("addr", jstr(addr)) + "," + jkv("cash", i64(NEON.BalanceOf(a))) + "}"
	}
	t := now()
	speed, armor := p.carStats()
	var b strings.Builder
	b.WriteString("{" + jkv("registered", "true") + "," + jkv("addr", jstr(addr)) + "," + jkv("name", jstr(p.Name)) + "," + jkv("cash", i64(NEON.BalanceOf(a))) + ",")
	b.WriteString(jkv("heat", itoa(p.heatAt(t))) + "," + jkv("stars", itoa(p.stars(t))) + "," + jkv("now", i64(t)) + ",")
	b.WriteString(jkv("cooldownUntil", i64(p.CooldownUntil)) + "," + jkv("stealUntil", i64(p.StealUntil)) + "," + jkv("jailUntil", i64(p.JailUntil)) + ",")
	b.WriteString(jkv("crew", itoa(p.CrewID)) + "," + jkv("rep", i64(p.Rep)) + "," + jkv("wins", itoa(p.Wins)) + "," + jkv("fails", itoa(p.Fails)) + ",")
	b.WriteString(jkv("turf", itoa(p.Turf)) + "," + jkv("crewTurf", itoa(crewTurf(p))) + "," + jkv("attack", itoa(AttackPower(p))) + ",")
	b.WriteString(jkv("car", jstr(p.Car)) + "," + jkv("speed", itoa(speed)) + "," + jkv("armor", itoa(armor)) + ",")
	b.WriteString(jstr("cars") + ":[")
	for i, id := range p.Cars {
		c := getCar(id)
		if c == nil {
			continue
		}
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{" + jkv("id", jstr(id)) + "," + jkv("model", jstr(c.Model)) + "," + jkv("speed", itoa(c.Speed)) + "," + jkv("armor", itoa(c.Armor)) + "," + jkv("rarity", jstr(c.Rarity)) + "}")
	}
	b.WriteString("]," + jstr("invites") + ":[")
	for i, id := range p.Invites {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(itoa(id))
	}
	b.WriteString("]}")
	return b.String()
}
