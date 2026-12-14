// Package taverncrew is a split-bill state machine for a tavern table:
// open a tab, add crew members, record payments, and settle up. Every
// state change is kept on-chain so the crew can audit who paid what.
// Written from scratch for the Gnome Tavern hackathon entry.
package taverncrew

import "strconv"

type Member struct {
	Name string
	Paid int
}

type Tab struct {
	ID      int
	Title   string
	Total   int
	Members []Member
	Closed  bool
}

var (
	tabs   []Tab
	nextID int
)

func init() {
	nextID = 1
}

// OpenTab starts a new bill. Total is in the smallest unit the crew
// agrees on (e.g. cents). Returns the new tab ID.
func OpenTab(_ realm, title string, total int) int {
	if total <= 0 {
		panic("total must be positive")
	}
	id := nextID
	nextID++
	tabs = append(tabs, Tab{ID: id, Title: title, Total: total})
	return id
}

func findTab(id int) int {
	for i := range tabs {
		if tabs[i].ID == id {
			return i
		}
	}
	panic("tab not found")
}

// AddMember seats a crew member at an open tab.
func AddMember(_ realm, tabID int, name string) {
	t := &tabs[findTab(tabID)]
	if t.Closed {
		panic("tab is closed")
	}
	for _, m := range t.Members {
		if m.Name == name {
			panic("member already seated")
		}
	}
	t.Members = append(t.Members, Member{Name: name})
}

// Pay records a payment by a seated member toward the tab.
func Pay(_ realm, tabID int, name string, amount int) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	t := &tabs[findTab(tabID)]
	if t.Closed {
		panic("tab is closed")
	}
	for i := range t.Members {
		if t.Members[i].Name == name {
			t.Members[i].Paid += amount
			return
		}
	}
	panic("member not seated")
}

// Share is each member's equal share; the remainder goes to the first
// members one unit at a time so shares always sum to the total.
func shareOf(t Tab, idx int) int {
	n := len(t.Members)
	if n == 0 {
		return 0
	}
	base := t.Total / n
	if idx < t.Total%n {
		base++
	}
	return base
}

func paidTotal(t Tab) int {
	sum := 0
	for _, m := range t.Members {
		sum += m.Paid
	}
	return sum
}

// CloseTab settles the tab once payments cover the total.
func CloseTab(_ realm, tabID int) {
	t := &tabs[findTab(tabID)]
	if t.Closed {
		panic("tab already closed")
	}
	if paidTotal(*t) < t.Total {
		panic("tab not fully paid")
	}
	t.Closed = true
}

// Render shows every tab with per-member share, paid and balance.
func Render(_ string) string {
	out := "# TavernCrew — split the bill, keep the peace\n\n"
	if len(tabs) == 0 {
		out += "No tabs yet. Open one with OpenTab(title, total).\n"
	}
	for _, t := range tabs {
		status := "open"
		if t.Closed {
			status = "settled"
		}
		out += "## Tab " + strconv.Itoa(t.ID) + ": " + t.Title +
			" — total " + strconv.Itoa(t.Total) +
			", paid " + strconv.Itoa(paidTotal(t)) +
			" (" + status + ")\n\n"
		if len(t.Members) == 0 {
			out += "No crew seated yet.\n\n"
			continue
		}
		out += "| member | share | paid | balance |\n|---|---|---|---|\n"
		for i, m := range t.Members {
			share := shareOf(t, i)
			out += "| " + m.Name + " | " + strconv.Itoa(share) +
				" | " + strconv.Itoa(m.Paid) +
				" | " + strconv.Itoa(m.Paid-share) + " |\n"
		}
		out += "\n"
	}
	out += "Built on gno.land\n"
	return out
}
