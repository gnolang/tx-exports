// Package shiplog is the ShipLog realm: a public, on-chain work log
// for builders. Register a project, check in every day with a short
// progress note, keep your streak alive, earn points, and climb the
// shipping leaderboard. Other builders can give your project kudos.
//
// All day/streak/points rules live in gno.land/p/g1gjsadfkq8ps5hqv0c6umptvfyglepc6xge92k7/shiplogic;
// this realm only owns state, permissions and rendering.
package shiplog

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gjsadfkq8ps5hqv0c6umptvfyglepc6xge92k7/shiplogic"
)

// Limits (counted in runes, not bytes).
const (
	maxNameLen = 40
	maxNoteLen = 280
)

// Entry is a single daily check-in note.
type Entry struct {
	Day  int64
	Note string
}

// Project is one registered project and its shipping stats.
type Project struct {
	ID         int
	Name       string
	RepoURL    string
	Owner      address
	CreatedDay int64
	LastDay    int64 // day of last accepted check-in, shiplogic.NoDay if none
	Streak     int64 // streak after the last accepted check-in
	TotalDays  int64 // total accepted check-ins
	Points     int64
	KudosCount int
	Entries    []Entry
}

var (
	projects   []*Project
	nameIndex  = map[string]int{}  // project name -> project ID
	kudosGiven = map[string]bool{} // "<addr>|<projectID>" -> true
)

// runeLen counts characters the way a human would.
func runeLen(s string) int {
	n := 0
	for range s {
		n++
	}
	return n
}

func getProject(id int) *Project {
	if id < 0 || id >= len(projects) {
		panic("project not found")
	}
	return projects[id]
}

// RegisterProject registers a new project for the caller and returns
// its project ID. Project names are globally unique. One address may
// register any number of projects.
func RegisterProject(cur realm, name, repoURL string) int {
	caller := cur.Previous().Address()

	name = strings.TrimSpace(name)
	if name == "" {
		panic("project name must not be empty")
	}
	if runeLen(name) > maxNameLen {
		panic("project name too long (max 40 characters)")
	}
	if _, taken := nameIndex[name]; taken {
		panic("project name already taken")
	}

	id := len(projects)
	p := &Project{
		ID:         id,
		Name:       name,
		RepoURL:    strings.TrimSpace(repoURL),
		Owner:      caller,
		CreatedDay: shiplogic.Today(time.Now()),
		LastDay:    shiplogic.NoDay,
	}
	projects = append(projects, p)
	nameIndex[name] = id
	return id
}

// CheckIn records today's progress note for a project owned by the
// caller. Only one check-in per project per day counts: a second
// check-in on the same day is a no-op and says so in its return value.
func CheckIn(cur realm, projectID int, note string) string {
	caller := cur.Previous().Address()
	day := shiplogic.Today(time.Now())
	return applyCheckIn(caller, projectID, note, day)
}

// applyCheckIn is the day-explicit core of CheckIn. It is kept
// separate so tests (and future tooling) can simulate any day.
func applyCheckIn(caller address, projectID int, note string, day int64) string {
	p := getProject(projectID)
	if caller != p.Owner {
		panic("only the project owner can check in")
	}
	note = strings.TrimSpace(note)
	if note == "" {
		panic("check-in note must not be empty")
	}
	if runeLen(note) > maxNoteLen {
		panic("check-in note too long (max 280 characters)")
	}

	newStreak, duplicate := shiplogic.ApplyCheckIn(p.LastDay, p.Streak, day)
	if duplicate {
		return "already checked in today; streak stays " + strconv.FormatInt(p.Streak, 10)
	}

	earned := shiplogic.CheckInPoints(newStreak)
	p.LastDay = day
	p.Streak = newStreak
	p.TotalDays++
	p.Points += earned
	p.Entries = append(p.Entries, Entry{Day: day, Note: note})

	return "checked in on " + shiplogic.FormatDay(day) +
		": streak " + strconv.FormatInt(newStreak, 10) +
		", +" + strconv.FormatInt(earned, 10) + " points"
}

// Kudos gives one kudos to a project. Rules: you cannot kudos your
// own project, and each address can kudos a given project only once.
// A kudos earns the project shiplogic.KudosPoints points.
func Kudos(cur realm, projectID int) {
	caller := cur.Previous().Address()
	p := getProject(projectID)
	if caller == p.Owner {
		panic("cannot give kudos to your own project")
	}
	key := caller.String() + "|" + strconv.Itoa(projectID)
	if kudosGiven[key] {
		panic("you already gave kudos to this project")
	}
	kudosGiven[key] = true
	p.KudosCount++
	p.Points += shiplogic.KudosPoints
}

// ProjectCount returns how many projects are registered.
func ProjectCount() int {
	return len(projects)
}

// ProjectSummary returns a one-line summary of a project, used by
// tests and other realms.
func ProjectSummary(projectID int) string {
	p := getProject(projectID)
	return p.Name +
		" by " + p.Owner.String() +
		": streak " + strconv.FormatInt(p.Streak, 10) +
		", days " + strconv.FormatInt(p.TotalDays, 10) +
		", kudos " + strconv.Itoa(p.KudosCount) +
		", points " + strconv.FormatInt(p.Points, 10)
}
