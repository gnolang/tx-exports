// Package shiplog is an on-chain ship log for hackathon builders.
//
// Teams register a project once, then post dated ship updates (title,
// summary, proof link). Anyone can endorse an update once. The realm
// holds no funds: it is a public, append-only proof-of-progress ledger
// that judges, sponsors and future collaborators can read on gnoweb
// without trusting a screenshot or a private repo history.
//
// Built for the Gnome Tavern Hackathon (Gno.land, DoraHacks).
package shiplog

import (
	"strconv"
	"strings"
	"time"
)

type Project struct {
	ID        int
	Owner     address
	Name      string
	Tagline   string
	RepoURL   string
	CreatedAt int64
	Updates   int
}

type Update struct {
	ID           int
	ProjectID    int
	Author       address
	Title        string
	Summary      string
	ProofURL     string
	PostedAt     int64
	Endorsements int
}

var (
	projects     []Project
	updates      []Update
	endorsedBy   = map[string]bool{} // "<updateID>|<address>" -> true
	projectByOwn = map[address]int{} // owner -> project ID (one project per owner)
)

func now() int64 { return time.Now().Unix() }

// RegisterProject creates the caller's project. One project per address
// keeps the board readable and prevents spam registrations.
func RegisterProject(cur realm, name, tagline, repoURL string) int {
	owner := cur.Previous().Address()
	if _, exists := projectByOwn[owner]; exists {
		panic("address already has a project; post updates to it instead")
	}
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 80 {
		panic("name must be 1-80 characters")
	}
	if len(tagline) > 160 {
		panic("tagline must be at most 160 characters")
	}
	// Name/tagline render inside a Markdown table on the board; a pipe
	// or newline would break the table layout for every visitor.
	if strings.Contains(name, "|") || strings.Contains(name, "\n") ||
		strings.Contains(tagline, "|") || strings.Contains(tagline, "\n") {
		panic("name and tagline must not contain '|' or newlines")
	}
	if !strings.HasPrefix(repoURL, "https://") {
		panic("repoURL must be an https:// link")
	}
	id := len(projects)
	projects = append(projects, Project{
		ID: id, Owner: owner, Name: name, Tagline: tagline,
		RepoURL: repoURL, CreatedAt: now(),
	})
	projectByOwn[owner] = id
	return id
}

// PostUpdate appends a ship update to the caller's own project.
// proofURL should point at verifiable evidence: a commit, a deployed
// realm page, a demo video or a release.
func PostUpdate(cur realm, title, summary, proofURL string) int {
	owner := cur.Previous().Address()
	pid, exists := projectByOwn[owner]
	if !exists {
		panic("register a project first")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 120 {
		panic("title must be 1-120 characters")
	}
	if strings.Contains(title, "\n") {
		panic("title must be a single line")
	}
	if len(summary) > 600 {
		panic("summary must be at most 600 characters")
	}
	if !strings.HasPrefix(proofURL, "https://") {
		panic("proofURL must be an https:// link")
	}
	id := len(updates)
	updates = append(updates, Update{
		ID: id, ProjectID: pid, Author: owner, Title: title,
		Summary: summary, ProofURL: proofURL, PostedAt: now(),
	})
	projects[pid].Updates++
	return id
}

// Endorse adds one endorsement to an update. Each address may endorse a
// given update at most once, and authors cannot endorse their own work.
func Endorse(cur realm, updateID int) int {
	if updateID < 0 || updateID >= len(updates) {
		panic("no such update")
	}
	caller := cur.Previous().Address()
	if updates[updateID].Author == caller {
		panic("authors cannot endorse their own update")
	}
	key := strconv.Itoa(updateID) + "|" + string(caller)
	if endorsedBy[key] {
		panic("already endorsed")
	}
	endorsedBy[key] = true
	updates[updateID].Endorsements++
	return updates[updateID].Endorsements
}

// ProjectCount and UpdateCount are read helpers for dashboards/agents.
func ProjectCount() int { return len(projects) }
func UpdateCount() int  { return len(updates) }

// Render serves the gnoweb UI. Paths: "" board, "project/<id>",
// "stats". Render returns Markdown.
func Render(path string) string {
	trimmed := strings.Trim(path, "/")
	switch {
	case trimmed == "":
		return renderBoard()
	case trimmed == "stats":
		return renderStats()
	case strings.HasPrefix(trimmed, "project/"):
		id, err := strconv.Atoi(strings.TrimPrefix(trimmed, "project/"))
		if err != nil || id < 0 || id >= len(projects) {
			return "# ShipLog\n\nNo such project.\n"
		}
		return renderProject(id)
	default:
		return "# ShipLog\n\nUnknown page. Try the board or `stats`.\n"
	}
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# ShipLog — proof of progress, on-chain\n\n")
	b.WriteString("Hackathon teams register once and post dated ship updates with proof links. ")
	b.WriteString("No funds are held by this realm; it is a public ledger of who shipped what, when.\n\n")
	if len(projects) == 0 {
		b.WriteString("No projects yet. Be the first: call `RegisterProject` from the Actions tab.\n")
		return b.String()
	}
	b.WriteString("| # | Project | Tagline | Updates | Repo |\n|---|---|---|---|---|\n")
	for _, p := range projects {
		b.WriteString("| " + strconv.Itoa(p.ID) + " | " + p.Name + " | " + p.Tagline +
			" | " + strconv.Itoa(p.Updates) + " | " + p.RepoURL + " |\n")
	}
	b.WriteString("\nLatest updates:\n\n")
	shown := 0
	for i := len(updates) - 1; i >= 0 && shown < 10; i-- {
		u := updates[i]
		b.WriteString("- **" + projects[u.ProjectID].Name + "** — " + u.Title +
			" (" + strconv.Itoa(u.Endorsements) + " endorsements) " + u.ProofURL + "\n")
		shown++
	}
	return b.String()
}

func renderProject(id int) string {
	p := projects[id]
	var b strings.Builder
	b.WriteString("# " + p.Name + "\n\n" + p.Tagline + "\n\n")
	b.WriteString("- Owner: `" + string(p.Owner) + "`\n- Repo: " + p.RepoURL + "\n\n## Ship updates\n\n")
	found := false
	for _, u := range updates {
		if u.ProjectID != id {
			continue
		}
		found = true
		b.WriteString("### " + u.Title + "\n\n" + u.Summary + "\n\nProof: " + u.ProofURL +
			" · Endorsements: " + strconv.Itoa(u.Endorsements) + "\n\n")
	}
	if !found {
		b.WriteString("No updates yet.\n")
	}
	return b.String()
}

func renderStats() string {
	total := 0
	for _, u := range updates {
		total += u.Endorsements
	}
	return "# ShipLog stats\n\n- Projects: " + strconv.Itoa(len(projects)) +
		"\n- Updates: " + strconv.Itoa(len(updates)) +
		"\n- Endorsements: " + strconv.Itoa(total) + "\n"
}
