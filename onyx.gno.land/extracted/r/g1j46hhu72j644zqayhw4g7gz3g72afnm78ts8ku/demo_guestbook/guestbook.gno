package demo_guestbook

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1j46hhu72j644zqayhw4g7gz3g72afnm78ts8ku/blueprint"
)

// Entry represents a single signed message on the demo guestbook realm.
type Entry struct {
	ID      int
	Author  address
	Message string
	Height  int64
}

var entries []Entry

// Sign appends a new guestbook entry from the calling origin account.
func Sign(cur realm, message string) int {
	runtime.AssertOriginCall()
	caller := cur.Previous().Address()

	trimmed := strings.TrimSpace(message)
	if len(trimmed) < 2 || len(trimmed) > 200 {
		panic("message must be between 2 and 200 characters")
	}

	id := len(entries) + 1
	entries = append(entries, Entry{
		ID:      id,
		Author:  caller,
		Message: trimmed,
		Height:  runtime.ChainHeight(),
	})
	return id
}

// EntryCount returns the total number of signed entries.
func EntryCount() int {
	return len(entries)
}

// Render renders the guestbook UI using the shared blueprint SVG badge helper.
func Render(_ string) string {
	var sb strings.Builder
	sb.WriteString("# Onyx Guestbook (Built with RealmWorkbench)\n\n")
	sb.WriteString(blueprint.RenderStatusBadgeSVG(blueprint.StatusVerified, 2, 2))
	sb.WriteString("\n\n")
	sb.WriteString("Total signatures: **")
	sb.WriteString(strconv.Itoa(len(entries)))
	sb.WriteString("** · [Sign Guestbook](?help&__func=Sign)\n\n")

	if len(entries) == 0 {
		sb.WriteString("_No signatures yet. Be the first to sign!_\n")
		return sb.String()
	}

	sb.WriteString("| # | Author | Message | Block |\n")
	sb.WriteString("| :---: | :--- | :--- | :---: |\n")
	for i := len(entries) - 1; i >= 0; i-- {
		e := entries[i]
		sb.WriteString("| ")
		sb.WriteString(strconv.Itoa(e.ID))
		sb.WriteString(" | `")
		sb.WriteString(e.Author.String())
		sb.WriteString("` | ")
		sb.WriteString(strings.ReplaceAll(e.Message, "|", "/"))
		sb.WriteString(" | ")
		sb.WriteString(strconv.FormatInt(e.Height, 10))
		sb.WriteString(" |\n")
	}
	return sb.String()
}
