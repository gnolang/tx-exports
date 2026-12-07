// Package taverndice implements the Gnome Tavern Dice Hall: a small
// on-chain tavern dice game built for the Gnome Tavern Hackathon.
//
// Patrons register a tavern name, roll two dice, and score points.
// Doubles pour an ale on the house (+10), a sum of 7 or 11 is the
// Dragon's Breath jackpot (+15), and snake eyes make the Gnome laugh.
// Every roll is recorded on-chain; the realm keeps per-patron stats,
// a global leaderboard and a recent-rolls feed, all rendered by
// gnoweb through Render.
//
// The game is points-only: the realm never takes custody of coins.
package taverndice

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Patron is one tavern guest and their dice record.
type Patron struct {
	Addr     address
	Name     string
	Games    int
	Score    int
	Best     int // best single-roll points
	Doubles  int
	Jackpots int
}

// RollRecord is one entry of the recent-rolls feed.
type RollRecord struct {
	Name   string
	D1     int
	D2     int
	Points int
	Note   string // "", "DOUBLES", "DRAGON'S BREATH", "SNAKE EYES"
}

const maxRecent = 10

var (
	patrons    = map[address]*Patron{}
	patronList []*Patron // registration order
	recent     []RollRecord
	totalRolls int
)

// Register sets (or updates) the caller's tavern name and joins the
// hall. Names must be 1-32 bytes after trimming spaces.
func Register(cur realm, name string) string {
	name = strings.TrimSpace(name)
	if len(name) == 0 {
		panic("tavern name must not be empty")
	}
	if len(name) > 32 {
		panic("tavern name too long (max 32 bytes)")
	}
	caller := cur.Previous().Address()
	p := patrons[caller]
	if p == nil {
		p = &Patron{Addr: caller, Name: name}
		patrons[caller] = p
		patronList = append(patronList, p)
		return "Welcome to the Gnome Tavern, " + name + "! Your mug is on the shelf."
	}
	p.Name = name
	return "Name updated. The barkeeper now calls you " + name + "."
}

// Roll throws two dice for the caller and scores the result.
// First-time rollers are auto-registered under a short form of
// their address; Register gives them a proper tavern name.
func Roll(cur realm) string {
	caller := cur.Previous().Address()
	p := patrons[caller]
	if p == nil {
		p = &Patron{Addr: caller, Name: shortAddr(caller)}
		patrons[caller] = p
		patronList = append(patronList, p)
	}

	seed := runtime.ChainHeight()*1000003 + int64(totalRolls)*7919 + int64(hashString(caller.String()))
	d1 := rollDie(seed, 1)
	d2 := rollDie(seed, 2)

	sum := d1 + d2
	points := sum
	note := ""
	if d1 == d2 {
		points += 10
		p.Doubles++
		note = "DOUBLES"
		if d1 == 1 {
			note = "SNAKE EYES"
		}
	} else if sum == 7 || sum == 11 {
		points += 15
		p.Jackpots++
		note = "DRAGON'S BREATH"
	}

	p.Games++
	p.Score += points
	if points > p.Best {
		p.Best = points
	}
	totalRolls++

	rec := RollRecord{Name: p.Name, D1: d1, D2: d2, Points: points, Note: note}
	recent = append([]RollRecord{rec}, recent...)
	if len(recent) > maxRecent {
		recent = recent[:maxRecent]
	}

	msg := p.Name + " rolled " + strconv.Itoa(d1) + " + " + strconv.Itoa(d2) + " = " + strconv.Itoa(sum)
	if note != "" {
		msg += " — " + note + "!"
	}
	msg += " +" + strconv.Itoa(points) + " points (total " + strconv.Itoa(p.Score) + ", " + TitleFor(p.Score) + ")"
	return msg
}

// Stats returns the hall counters as a one-line summary.
func Stats() string {
	return "patrons: " + strconv.Itoa(len(patronList)) + ", total rolls: " + strconv.Itoa(totalRolls)
}

// PatronCount returns how many patrons have joined the hall.
func PatronCount() int {
	return len(patronList)
}

// TotalRolls returns how many rolls have been made in the hall.
func TotalRolls() int {
	return totalRolls
}

// TitleFor maps a score to a tavern title.
func TitleFor(score int) string {
	switch {
	case score >= 500:
		return "Tavern Legend"
	case score >= 250:
		return "High Roller"
	case score >= 100:
		return "Dice Adept"
	case score >= 40:
		return "Tavern Regular"
	default:
		return "New Face"
	}
}

// rollDie derives one die face (1-6) from a seed and a stream index.
// The mixing is a splitmix-style finalizer: deterministic on-chain,
// but unpredictable before the block height is known.
func rollDie(seed int64, stream int64) int {
	x := seed + stream*-7046029254386353131 // 0x9E3779B97F4A7C15 as signed
	x ^= x >> 30
	x *= -4658895280553007687 // 0xBF58476D1CE4E5B9 as signed
	x ^= x >> 27
	x *= -7723592293110705685 // 0x94D049BB133111EB as signed
	x ^= x >> 31
	if x < 0 {
		x = -x - 1
	}
	return int(x%6) + 1
}

// hashString is a small FNV-1a hash over a string.
func hashString(s string) int {
	h := 2166136261
	for i := 0; i < len(s); i++ {
		h ^= int(s[i])
		h *= 16777619
	}
	if h < 0 {
		h = -h
	}
	return h
}

// shortAddr renders an address as g1abcd…wxyz for display.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

// sortedPatrons returns a copy of the patron list ordered by score
// (desc), then fewest games, then name — a stable, deterministic
// leaderboard order computed with insertion sort (the hall is small).
func sortedPatrons() []*Patron {
	out := make([]*Patron, len(patronList))
	copy(out, patronList)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && patronLess(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// patronLess reports whether a ranks ahead of b on the leaderboard.
func patronLess(a, b *Patron) bool {
	if a.Score != b.Score {
		return a.Score > b.Score
	}
	if a.Games != b.Games {
		return a.Games < b.Games
	}
	return a.Name < b.Name
}
