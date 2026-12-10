package guestbook

import (
	"strconv"
	"strings"
)

type Entry struct {
	Author  address
	Message string
}

var entries []Entry

// Sign adds a message to the guestbook.
func Sign(cur realm, message string) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	message = strings.TrimSpace(message)
	if message == "" {
		panic("message is empty")
	}
	if len(message) > 200 {
		panic("message is too long (max 200 bytes)")
	}
	entries = append(entries, Entry{
		Author:  cur.Previous().Address(),
		Message: message,
	})
}

var escaper = strings.NewReplacer(
	"\n", " ", "\r", " ",
	"\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_",
	"[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;",
	"#", "\\#", "|", "\\|", "!", "\\!",
)

// Render is the web page. It shows the newest 20 messages.
func Render(path string) string {
	out := "# Guestbook\n\n"
	out += "Messages: " + strconv.Itoa(len(entries)) + "\n\n"
	if len(entries) == 0 {
		return out + "No messages yet. Be the first!\n"
	}
	for i := len(entries) - 1; i >= 0 && i >= len(entries)-20; i-- {
		e := entries[i]
		out += "---\n\n" + escaper.Replace(e.Message) + "\n\n"
		out += "by " + e.Author.String() + "\n\n"
	}
	return out
}