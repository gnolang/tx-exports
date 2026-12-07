// Package guestbook is a tiny public guestbook. Anyone can sign it with a name and a message;
// the newest entries are shown first. No funds are involved.
package guestbook

import (
	"strconv"
	"strings"
)

const (
	maxNameLen    = 40
	maxMessageLen = 280
	listLimit     = 20
)

// Panic messages, kept as constants so tests and clients can match them.
const (
	errName    = "name must be 1-40 characters, no control characters"
	errMessage = "message must be 1-280 characters, no control characters"
)

// Entry is one signed message.
type Entry struct {
	id      int
	author  address
	name    string
	message string
}

// entries[i] has id i+1.
var entries []*Entry

// Sign adds a message to the guestbook and returns its id.
func Sign(cur realm, name, message string) int {
	name = strings.TrimSpace(name)
	message = strings.TrimSpace(message)
	if name == "" || len(name) > maxNameLen || !cleanText(name) {
		panic(errName)
	}
	if message == "" || len(message) > maxMessageLen || !cleanText(message) {
		panic(errMessage)
	}
	id := len(entries) + 1
	entries = append(entries, &Entry{id: id, author: cur.Previous().Address(), name: name, message: message})
	return id
}

// EntryCount returns how many messages have been signed.
func EntryCount() int {
	return len(entries)
}

// LatestJSON returns the newest messages (up to 20) as a JSON array.
func LatestJSON() string {
	out := "["
	shown := 0
	for i := len(entries) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		e := entries[i]
		out += `{"id":` + strconv.Itoa(e.id) + `,"author":` + jsonString(e.author.String()) + `,"name":` + jsonString(e.name) + `,"message":` + jsonString(e.message) + `}`
		shown++
	}
	return out + "]"
}

// Render shows the guestbook, newest first.
func Render(_ string) string {
	out := "# Guestbook\n\n" + strconv.Itoa(len(entries)) + " message(s).\n\n"
	shown := 0
	for i := len(entries) - 1; i >= 0 && shown < listLimit; i-- {
		e := entries[i]
		out += "**" + escape(e.name) + "**: " + escape(e.message) + "\n\n"
		shown++
	}
	return out
}

// ---- internals ----------------------------------------------------------

// cleanText rejects control characters (and DEL), so values can sit safely in JSON and Markdown.
func cleanText(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

// escape stops user text from turning into Markdown formatting or links.
func escape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			out += "\\"
		}
		out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
	}
	return out
}

// jsonString quotes s as a JSON string. Input has already passed cleanText.
func jsonString(s string) string {
	out := `"`
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			out += `\"`
		case '\\':
			out += `\\`
		default:
			out += s[i : i+1]
		}
	}
	return out + `"`
}
