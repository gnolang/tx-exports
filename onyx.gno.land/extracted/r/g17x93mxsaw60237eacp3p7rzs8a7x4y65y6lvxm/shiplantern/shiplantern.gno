// Package shiplantern is Ship Lantern: a public proof-of-shipping board
// for builders on Gno.land.
//
// The problem it solves: hackathons and retention programs reward teams
// that keep shipping after the demo day, but there is no single public,
// on-chain place where a builder's shipping history lives. Updates are
// scattered across chat, social posts and commit logs, so judges,
// grant reviewers and users cannot see at a glance who is still active.
//
// Ship Lantern gives every project a lantern. Registering a project
// lights it; every shipped release logged with a proof link makes it
// brighter; endorsements from other addresses add glow; and the lantern
// slowly dims when a project goes quiet. The named mechanic is the
// Lantern Score:
//
//	score = 10*ships + 7*endorsements + freshness bonus (0/5/10/20)
//
// Freshness is measured in blocks since the last logged ship, so the
// score rewards recency without needing any off-chain oracle. All state
// lives in this realm; gnoweb renders the board with no frontend.
//
// Honesty note: a "ship" is a builder's public claim with a proof link.
// The realm enforces who may log (only the project owner), prevents
// duplicate realm paths and double endorsements, and timestamps every
// entry by block height — but it cannot verify that a proof link is
// truthful. That is exactly why the log is public: anyone can check.
package shiplantern

import (
	"strconv"
	"strings"

	"chain/runtime"
)

// Project is one registered builder project.
type Project struct {
	ID             int
	Name           string
	RealmPath      string
	Category       string
	Description    string
	Owner          address
	CreatedHeight  int64
	LastShipHeight int64
	Ships          int
	Endorsements   int
}

// Ship is one logged release/update with a public proof link.
type Ship struct {
	ProjectID int
	Title     string
	Proof     string
	Height    int64
}

var (
	projects   []*Project
	ships      []*Ship
	realmPaths = map[string]bool{}
	endorsed   = map[string]bool{}
)

// caller returns the direct user address calling a crossing function,
// rejecting spoofed realms and calls routed through other realms.
func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("shiplantern: spoofed realm")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("shiplantern: only direct user calls are allowed")
	}
	return prev.Address()
}

func clean(s string, max int, field string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic("shiplantern: " + field + " must not be empty")
	}
	if len(s) > max {
		panic("shiplantern: " + field + " is too long (max " + strconv.Itoa(max) + " chars)")
	}
	return s
}

// RegisterProject lights a new lantern for the caller and returns its id.
// The realm path must be unique: one lantern per realm/package.
func RegisterProject(cur realm, name string, realmPath string, category string, description string) int {
	owner := caller(cur)
	name = clean(name, 60, "name")
	category = clean(category, 30, "category")
	description = clean(description, 280, "description")
	realmPath = strings.TrimSpace(realmPath)
	if !strings.HasPrefix(realmPath, "gno.land/r/") && !strings.HasPrefix(realmPath, "gno.land/p/") {
		panic("shiplantern: realmPath must start with gno.land/r/ or gno.land/p/")
	}
	if len(realmPath) > 120 {
		panic("shiplantern: realmPath is too long (max 120 chars)")
	}
	if realmPaths[realmPath] {
		panic("shiplantern: a lantern already exists for " + realmPath)
	}
	id := len(projects) + 1
	projects = append(projects, &Project{
		ID:            id,
		Name:          name,
		RealmPath:     realmPath,
		Category:      category,
		Description:   description,
		Owner:         owner,
		CreatedHeight: runtime.ChainHeight(),
	})
	realmPaths[realmPath] = true
	return id
}

func mustProject(id int) *Project {
	if id < 1 || id > len(projects) {
		panic("shiplantern: no project with id " + strconv.Itoa(id))
	}
	return projects[id-1]
}

// LogShip records a shipped release for a project. Only the project
// owner may log, and every ship needs a public proof link.
func LogShip(cur realm, projectID int, title string, proof string) int {
	who := caller(cur)
	p := mustProject(projectID)
	if p.Owner != who {
		panic("shiplantern: only the project owner can log a ship")
	}
	title = clean(title, 100, "title")
	proof = strings.TrimSpace(proof)
	if !strings.HasPrefix(proof, "https://") && !strings.HasPrefix(proof, "gno.land/") {
		panic("shiplantern: proof must be an https:// link or a gno.land/ path")
	}
	if len(proof) > 200 {
		panic("shiplantern: proof is too long (max 200 chars)")
	}
	h := runtime.ChainHeight()
	ships = append(ships, &Ship{ProjectID: projectID, Title: title, Proof: proof, Height: h})
	p.Ships++
	p.LastShipHeight = h
	return p.Ships
}

// Endorse adds one unit of glow from the caller to a project.
// One endorsement per address per project; owners cannot endorse
// their own lantern.
func Endorse(cur realm, projectID int) int {
	who := caller(cur)
	p := mustProject(projectID)
	if p.Owner == who {
		panic("shiplantern: owners cannot endorse their own project")
	}
	key := strconv.Itoa(projectID) + ":" + string(who)
	if endorsed[key] {
		panic("shiplantern: this address already endorsed project " + strconv.Itoa(projectID))
	}
	endorsed[key] = true
	p.Endorsements++
	return p.Endorsements
}

// ProjectCount returns how many lanterns are lit.
func ProjectCount() int { return len(projects) }

// ShipCount returns how many ships have been logged in total.
func ShipCount() int { return len(ships) }

// freshnessBonus rewards recent shipping, measured in blocks since the
// last logged ship. A project that never shipped earns no bonus.
func freshnessBonus(p *Project) int {
	if p.LastShipHeight == 0 {
		return 0
	}
	age := runtime.ChainHeight() - p.LastShipHeight
	if age < 0 {
		age = 0
	}
	switch {
	case age <= 10000:
		return 20
	case age <= 50000:
		return 10
	case age <= 200000:
		return 5
	default:
		return 0
	}
}

// LanternScore is the named mechanic: 10 per ship, 7 per endorsement,
// plus the freshness bonus. It is computed live, so a quiet project's
// score visibly dims over time.
func LanternScore(projectID int) int {
	p := mustProject(projectID)
	return p.Ships*10 + p.Endorsements*7 + freshnessBonus(p)
}

// Milestone names a lantern's brightness tier from its score.
func Milestone(projectID int) string {
	s := LanternScore(projectID)
	switch {
	case s >= 150:
		return "Beacon"
	case s >= 80:
		return "Bright"
	case s >= 30:
		return "Lit"
	case s > 0:
		return "Flickering"
	default:
		return "Dark"
	}
}

// esc neutralises user text before it is echoed into Render markdown.
func esc(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "#", "\\#")
	s = strings.ReplaceAll(s, "[", "\\[")
	s = strings.ReplaceAll(s, "]", "\\]")
	return s
}

// ranked returns project ids sorted by Lantern Score (desc), then id.
func ranked() []int {
	ids := make([]int, len(projects))
	for i := range projects {
		ids[i] = i + 1
	}
	for i := 1; i < len(ids); i++ {
		for j := i; j > 0; j-- {
			a, b := ids[j-1], ids[j]
			sa, sb := LanternScore(a), LanternScore(b)
			if sb > sa || (sb == sa && b < a) {
				ids[j-1], ids[j] = b, a
			} else {
				break
			}
		}
	}
	return ids
}

// Render is the public board gnoweb shows. Paths: "" (leaderboard),
// "how" (how it works), "project/<id>" (one lantern + its ship log).
func Render(path string) string {
	path = strings.Trim(path, "/ ")
	switch {
	case path == "" || path == "leaderboard":
		return renderBoard()
	case path == "how":
		return renderHow()
	case strings.HasPrefix(path, "project/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "project/"))
		if err != nil || id < 1 || id > len(projects) {
			return "# Ship Lantern\n\nNo lantern with that id. See the leaderboard at the realm root.\n"
		}
		return renderProject(projects[id-1])
	default:
		return "# Ship Lantern\n\nUnknown page. Try the realm root, `how`, or `project/<id>`.\n"
	}
}

func renderBoard() string {
	out := "# Ship Lantern — proof-of-shipping board\n\n"
	out += "Every project is a lantern. Ships make it brighter, endorsements add glow, "
	out += "and silence makes it dim. **Lantern Score = 10×ships + 7×endorsements + freshness (0/5/10/20).**\n\n"
	out += strconv.Itoa(len(projects)) + " lanterns lit · " + strconv.Itoa(len(ships)) + " ships logged\n\n"
	if len(projects) == 0 {
		out += "_No lanterns yet. Be the first: call `RegisterProject` from the Actions tab._\n"
		return out
	}
	out += "| # | Lantern | Category | Ships | Endorsements | Score | Tier |\n"
	out += "|---|---------|----------|-------|--------------|-------|------|\n"
	for rank, id := range ranked() {
		p := projects[id-1]
		out += "| " + strconv.Itoa(rank+1) + " | " + esc(p.Name) + " (`" + esc(p.RealmPath) + "`) | " +
			esc(p.Category) + " | " + strconv.Itoa(p.Ships) + " | " + strconv.Itoa(p.Endorsements) +
			" | **" + strconv.Itoa(LanternScore(id)) + "** | " + Milestone(id) + " |\n"
	}
	out += "\nOpen `project/<id>` for a lantern's full ship log, or `how` for the rules.\n"
	return out
}

func renderProject(p *Project) string {
	out := "# " + esc(p.Name) + "\n\n"
	out += esc(p.Description) + "\n\n"
	out += "- Realm: `" + esc(p.RealmPath) + "`\n"
	out += "- Category: " + esc(p.Category) + "\n"
	out += "- Owner: `" + string(p.Owner) + "`\n"
	out += "- Lantern Score: **" + strconv.Itoa(LanternScore(p.ID)) + "** (" + Milestone(p.ID) + ")\n"
	out += "- Ships: " + strconv.Itoa(p.Ships) + " · Endorsements: " + strconv.Itoa(p.Endorsements) + "\n"
	out += "- Registered at height " + strconv.FormatInt(p.CreatedHeight, 10)
	if p.LastShipHeight > 0 {
		out += " · last ship at height " + strconv.FormatInt(p.LastShipHeight, 10)
	}
	out += "\n\n## Ship log (newest first)\n\n"
	found := false
	for i := len(ships) - 1; i >= 0; i-- {
		s := ships[i]
		if s.ProjectID != p.ID {
			continue
		}
		found = true
		out += "- **" + esc(s.Title) + "** — proof: " + esc(s.Proof) +
			" (height " + strconv.FormatInt(s.Height, 10) + ")\n"
	}
	if !found {
		out += "_No ships logged yet — this lantern is waiting for its first release._\n"
	}
	return out
}

func renderHow() string {
	return "# How Ship Lantern works\n\n" +
		"1. **RegisterProject(name, realmPath, category, description)** — light your lantern. One lantern per realm path.\n" +
		"2. **LogShip(projectID, title, proof)** — owner-only. Every release/update with a public proof link (https:// or gno.land/).\n" +
		"3. **Endorse(projectID)** — one endorsement per address; owners cannot endorse themselves.\n\n" +
		"**Lantern Score = 10×ships + 7×endorsements + freshness bonus.** Freshness: +20 if the last ship is within " +
		"10,000 blocks, +10 within 50,000, +5 within 200,000, else 0. Tiers: Dark 0 · Flickering 1–29 · Lit 30–79 · " +
		"Bright 80–149 · Beacon 150+.\n\n" +
		"A ship is a public claim, not a verified fact — the proof link is there so anyone can check it. " +
		"The realm enforces ownership, uniqueness and timestamps; the community enforces honesty.\n"
}
