// Package updates lets a funded Versura project publish what it planned and what happened next.
//
// It is a separate realm on purpose: the funding realm allocates money, this one keeps a public record of
// what a project says about the work. It reads the Versura v4 realm to find out who may post (the project's
// payout address) and whether the project was actually funded; it holds no funds.
//
// What an update proves: that the project's payout address published this text and link at this block.
// It does NOT prove the work was done or that anyone verified it. Readers judge the links.
package updates

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	versura "gno.land/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v4"
)

// Limits keep storage and Render cost bounded.
const (
	MaxUpdatesPerProject = 50
	MaxMilestoneLen      = 80
	MaxTextLen           = 600
	MaxLinkLen           = 200
)

// Update is one published statement about a project.
type Update struct {
	ID        int
	Height    int64
	Milestone string // optional: the milestone this is about
	Status    string // planned | in-progress | done | dropped | note
	Text      string
	Link      string // optional https:// link to evidence
}

var (
	feeds = avl.NewTree() // "<round>/<project>" zero-padded -> *avl.Tree of *Update (padded id)
)

func pad(i int) string {
	s := strconv.Itoa(i)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func feedKey(roundID, projectID int) string { return pad(roundID) + "/" + pad(projectID) }

func validStatus(s string) bool {
	return s == "planned" || s == "in-progress" || s == "done" || s == "dropped" || s == "note"
}

// payoutOf reads a project's payout address from the Versura v4 project page. The page prints the project
// description first and the real payout line after it, so the LAST occurrence of the marker is the real one
// (a description cannot come after it, and the donor table below holds only addresses and numbers).
func payoutOf(roundID, projectID int) address {
	page := versura.Render("round/" + strconv.Itoa(roundID) + "/project/" + strconv.Itoa(projectID))
	const marker = "Payout address: `"
	i := strings.LastIndex(page, marker)
	if i < 0 {
		panic("updates: could not read the project's payout address")
	}
	rest := page[i+len(marker):]
	j := strings.Index(rest, "`")
	if j < 0 {
		panic("updates: could not read the project's payout address")
	}
	a := address(rest[:j])
	if !a.IsValid() {
		panic("updates: could not read the project's payout address")
	}
	return a
}

// PostUpdate publishes an update for a project. Only the project's payout address may post, only after the
// round has been paid out, and only for a project that received gifts. status is one of planned, in-progress,
// done, dropped or note. milestone and link are optional (link must start with https://).
func PostUpdate(cur realm, roundID, projectID int, milestone, status, text, link string) int {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("updates: only user calls (maketx call) are accepted")
	}
	caller := prev.Address()
	if !validStatus(status) {
		panic("updates: status must be planned, in-progress, done, dropped or note")
	}
	if status != "note" && milestone == "" {
		panic("updates: name the milestone, or use status note")
	}
	if len(milestone) > MaxMilestoneLen {
		panic("updates: milestone longer than " + strconv.Itoa(MaxMilestoneLen) + " characters")
	}
	if text == "" || len(text) > MaxTextLen {
		panic("updates: text required, at most " + strconv.Itoa(MaxTextLen) + " characters")
	}
	if link != "" && (len(link) > MaxLinkLen || !strings.HasPrefix(link, "https://")) {
		panic("updates: link must start with https:// and be at most " + strconv.Itoa(MaxLinkLen) + " characters")
	}
	status0, _, _, _, _, _ := versura.RoundInfo(roundID)
	if status0 != "Distributed" {
		panic("updates: the round has not been paid out yet")
	}
	_, donations, _, _ := versura.ProjectInfo(roundID, projectID)
	if donations == 0 {
		panic("updates: this project received no gifts")
	}
	if payoutOf(roundID, projectID) != caller {
		panic("updates: only the project's payout address can post updates")
	}
	k := feedKey(roundID, projectID)
	var tree *avl.Tree
	if v := feeds.Get(k); v != nil {
		tree = v.(*avl.Tree)
	} else {
		tree = avl.NewTree()
		feeds.Set(k, tree)
	}
	if tree.Size() >= MaxUpdatesPerProject {
		panic("updates: too many updates for this project")
	}
	id := tree.Size() + 1
	tree.Set(pad(id), &Update{ID: id, Height: runtime.ChainHeight(), Milestone: milestone, Status: status, Text: text, Link: link})
	chain.Emit("UpdatePosted", "round", strconv.Itoa(roundID), "project", strconv.Itoa(projectID), "update", strconv.Itoa(id))
	return id
}

func feed(roundID, projectID int) []*Update {
	v := feeds.Get(feedKey(roundID, projectID))
	if v == nil {
		return nil
	}
	out := make([]*Update, 0, v.(*avl.Tree).Size())
	v.(*avl.Tree).Iterate("", "", func(_ string, x any) bool { out = append(out, x.(*Update)); return false })
	return out
}

// UpdateCount returns how many updates a project has published.
func UpdateCount(roundID, projectID int) int { return len(feed(roundID, projectID)) }

// UpdatesJSON returns a project's updates, oldest first, as JSON.
func UpdatesJSON(roundID, projectID int) string {
	b := "["
	for i, u := range feed(roundID, projectID) {
		if i > 0 {
			b += ","
		}
		b += "{\"id\":" + strconv.Itoa(u.ID) + ",\"height\":" + strconv.FormatInt(u.Height, 10) +
			",\"milestone\":" + strconv.Quote(u.Milestone) + ",\"status\":" + strconv.Quote(u.Status) +
			",\"text\":" + strconv.Quote(u.Text) + ",\"link\":" + strconv.Quote(u.Link) + "}"
	}
	return b + "]"
}

// Render serves markdown: "" explains the realm, "round/<id>/project/<pid>" shows one project's updates.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 4 && parts[0] == "round" && parts[2] == "project" {
		r, e1 := strconv.Atoi(parts[1])
		p, e2 := strconv.Atoi(parts[3])
		if e1 != nil || e2 != nil {
			return "# Not found\n"
		}
		out := "# Project updates\n\nRound " + strconv.Itoa(r) + ", project " + strconv.Itoa(p) + ".\n\n" +
			"> Published by the project's payout address. **Not independently verified:** an update shows what the project said, not that the work was done.\n\n"
		us := feed(r, p)
		if len(us) == 0 {
			return out + "No updates yet.\n"
		}
		for _, u := range us {
			out += "### " + sanitize.InlineText(statusLabel(u.Status)) + " · block " + strconv.FormatInt(u.Height, 10) + "\n"
			if u.Milestone != "" {
				out += "**" + sanitize.InlineText(u.Milestone) + "**\n\n"
			}
			out += sanitize.Block(u.Text) + "\n"
			if u.Link != "" {
				out += "\n[Evidence](" + sanitize.URL(u.Link) + ")\n"
			}
			out += "\n"
		}
		return out
	}
	return "# Versura project updates\n\nFunded projects publish what they planned and what happened next. " +
		"Only a project's payout address can post, and only after its round has been paid out. " +
		"Updates are the project's own statements and are not independently verified.\n"
}

func statusLabel(s string) string {
	switch s {
	case "planned":
		return "Planned"
	case "in-progress":
		return "In progress"
	case "done":
		return "Reported done"
	case "dropped":
		return "Dropped"
	}
	return "Note"
}
