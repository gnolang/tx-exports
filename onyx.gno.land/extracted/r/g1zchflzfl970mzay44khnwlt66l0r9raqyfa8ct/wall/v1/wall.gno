// Package wall is a public message wall where only people with a real X
// account can post. It is a small example of another realm using Callsign
// as its identity and sybil filter: no sign-up, no moderator, one import.
package wall

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/callsign/v1"
)

const (
	// MinAccountAgeDays keeps throwaway X accounts out.
	MinAccountAgeDays int64 = 30
	MaxLen                  = 280
	Cooldown          int64 = 60 // seconds between posts per account
	PageSize                = 20
)

type Post struct {
	ID     int
	Author address
	Name   string // "alice@x" when posted
	Text   string
	At     int64
}

var (
	posts    = avl.NewTree() // key(id) -> *Post
	lastPost = avl.NewTree() // address -> int64
	nextID   = 1
)

// Post writes a message. The caller must have linked an X account that is at
// least MinAccountAgeDays old.
func Write(cur realm, text string) int {
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	if !callsign.IsLinked(caller) {
		panic("wall: link your X account with Callsign first")
	}
	if !callsign.IsVerified(caller, MinAccountAgeDays) {
		panic("wall: your X account must be at least 30 days old")
	}
	text = strings.TrimSpace(text)
	if text == "" || len(text) > MaxLen {
		panic("wall: posts are 1 to 280 bytes")
	}
	if v := lastPost.Get(caller.String()); v != nil && now-v.(int64) < Cooldown {
		panic("wall: one post per minute")
	}
	p := &Post{ID: nextID, Author: caller, Name: callsign.NameOf(caller), Text: text, At: now}
	posts.Set(key(p.ID), p)
	lastPost.Set(caller.String(), now)
	nextID++
	return p.ID
}

func Count() int { return posts.Size() }

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# The Wall\n\n")
	b.WriteString("Only real X accounts can write here: posting needs an X account at least 30 days old, linked with ")
	b.WriteString("[Callsign](/r/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/callsign/v1). No sign-up, no moderator, one import.\n\n")
	b.WriteString("[Write on the wall](" + txlink.NewLink("Write").URL() + ")\n\n")
	if posts.Size() == 0 {
		b.WriteString("_The wall is empty._\n")
		return b.String()
	}
	n := 0
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Post)
		handle := strings.TrimSuffix(p.Name, "@x")
		b.WriteString("**[" + p.Name + "](/r/g1zchflzfl970mzay44khnwlt66l0r9raqyfa8ct/callsign/v1:x/" + handle + ")** · ")
		b.WriteString(time.Unix(p.At, 0).UTC().Format("Jan 2 15:04 UTC") + "\n\n")
		b.WriteString("> " + escape(p.Text) + "\n\n")
		n++
		return n >= PageSize
	})
	return b.String()
}

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func escape(s string) string {
	r := strings.NewReplacer("\n", " ", "\r", " ", "[", "\\[", "]", "\\]", "(", "\\(", ")", "\\)", "<", "&lt;", ">", "&gt;", "#", "\\#", "*", "\\*", "_", "\\_", "`", "\\`", "|", "\\|")
	return r.Replace(s)
}
