// RealmLens exposes a small, persistent public notebook and its native view.
package realmlens

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1vwa03qsae725dmzfyupr9rs5jggpswx6svdhkw/lensfmt"
)

const (
	MaxEntries   = 50
	MaxMsgLength = 140
	MaxTagLength = 24
)

type Entry struct {
	ID          int
	Author      string
	Tag         string
	Message     string
	BlockHeight int64
	Upvotes     int
}

// GnoVM persists these package-level variables across transactions.
var (
	entries     []Entry
	totalCalls  int
	totalVotes  int
	lastCaller  string
	lastAction  string
	nextEntryID = 1
)

// RecordEntry appends a public note and returns its permanent ID.
func RecordEntry(cur realm, tag, message string) int {
	message = lensfmt.CleanText(message, MaxMsgLength)
	if message == "" {
		panic("message cannot be empty")
	}
	tag = lensfmt.CleanText(tag, MaxTagLength)
	if tag == "" {
		tag = "general"
	}

	id := nextEntryID
	caller := cur.Previous().Address().String()
	entry := Entry{
		ID:          id,
		Author:      caller,
		Tag:         tag,
		Message:     message,
		BlockHeight: runtime.ChainHeight(),
	}

	// Reuse the existing slots after the window fills.
	if len(entries) == MaxEntries {
		copy(entries, entries[1:])
		entries[MaxEntries-1] = entry
	} else {
		entries = append(entries, entry)
	}
	nextEntryID++
	totalCalls++
	lastCaller = caller
	lastAction = "RecordEntry(#" + strconv.Itoa(id) + ")"
	chain.Emit("RealmLensRecord", "entry_id", strconv.Itoa(id))
	return id
}

// UpvoteEntry increments an entry's vote count and the lifetime total.
func UpvoteEntry(cur realm, entryID int) int {
	for i := range entries {
		if entries[i].ID == entryID {
			entries[i].Upvotes++
			totalCalls++
			totalVotes++
			lastCaller = cur.Previous().Address().String()
			lastAction = "UpvoteEntry(#" + strconv.Itoa(entryID) + ")"
			chain.Emit("RealmLensVote", "entry_id", strconv.Itoa(entryID))
			return entries[i].Upvotes
		}
	}
	panic("entry not found")
}

// GetSnapshotJSON returns a machine-readable view of the same globals as Render.
func GetSnapshotJSON() string {
	var out strings.Builder
	out.WriteString("{\"totalCalls\":" + strconv.Itoa(totalCalls))
	out.WriteString(",\"totalVotes\":" + strconv.Itoa(totalVotes))
	out.WriteString(",\"nextEntryID\":" + strconv.Itoa(nextEntryID))
	out.WriteString(",\"lastCaller\":\"" + lensfmt.EscapeJSON(lastCaller) + "\"")
	out.WriteString(",\"lastAction\":\"" + lensfmt.EscapeJSON(lastAction) + "\"")
	out.WriteString(",\"entries\":[")
	for i, entry := range entries {
		if i > 0 {
			out.WriteByte(',')
		}
		out.WriteString("{\"id\":" + strconv.Itoa(entry.ID))
		out.WriteString(",\"author\":\"" + lensfmt.EscapeJSON(entry.Author) + "\"")
		out.WriteString(",\"tag\":\"" + lensfmt.EscapeJSON(entry.Tag) + "\"")
		out.WriteString(",\"message\":\"" + lensfmt.EscapeJSON(entry.Message) + "\"")
		out.WriteString(",\"blockHeight\":" + strconv.FormatInt(entry.BlockHeight, 10))
		out.WriteString(",\"upvotes\":" + strconv.Itoa(entry.Upvotes) + "}")
	}
	out.WriteString("]}")
	return out.String()
}

// Render serves the notebook from the realm itself as GitHub-flavored Markdown.
func Render(_ string) string {
	var out strings.Builder
	out.WriteString("# RealmLens — On-chain State Lab\n\n")
	out.WriteString("This notebook is rendered by Gno from persistent realm state.\n\n")
	out.WriteString("## Persistent globals\n\n")
	out.WriteString("| Variable | Current value |\n| :--- | :--- |\n")
	out.WriteString("| " + code("totalCalls") + " | **" + strconv.Itoa(totalCalls) + "** |\n")
	out.WriteString("| " + code("totalVotes") + " | **" + strconv.Itoa(totalVotes) + "** |\n")
	out.WriteString("| " + code("entries") + " capacity | " + code(lensfmt.FormatStateBadge(len(entries), MaxEntries)) + " |\n")
	out.WriteString("| " + code("lastAction") + " | " + code(lastAction) + " |\n")
	out.WriteString("| " + code("lastCaller") + " | " + code(lastCaller) + " |\n\n")
	out.WriteString("## Recent entries\n\n")
	if len(entries) == 0 {
		out.WriteString("_No entries yet. Call " + code("RecordEntry(tag, message)") + " to add a note._\n")
		return out.String()
	}

	out.WriteString("| ID | Tag | Message | Block | Upvotes |\n")
	out.WriteString("| :--- | :--- | :--- | ---: | ---: |\n")
	for i := len(entries) - 1; i >= 0; i-- {
		entry := entries[i]
		out.WriteString("| #" + strconv.Itoa(entry.ID))
		out.WriteString(" | " + lensfmt.EscapeMarkdown(entry.Tag))
		out.WriteString(" | " + lensfmt.EscapeMarkdown(entry.Message))
		out.WriteString(" | " + strconv.FormatInt(entry.BlockHeight, 10))
		out.WriteString(" | " + strconv.Itoa(entry.Upvotes) + " |\n")
	}
	return out.String()
}

func code(text string) string {
	if text == "" {
		return "—"
	}
	return "\x60" + text + "\x60"
}
