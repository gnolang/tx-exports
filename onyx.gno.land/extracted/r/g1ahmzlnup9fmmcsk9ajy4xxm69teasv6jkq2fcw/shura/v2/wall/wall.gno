// Package wall is a tiny public wall moderated by the Shura room "tavern".
// It is the reference integration: about ten lines touch Shura.
package wall

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g1ahmzlnup9fmmcsk9ajy4xxm69teasv6jkq2fcw/shura/v2"
)

const (
	room     = "tavern"
	maxText  = 280
	maxPosts = 20 // posts per author
	pageSize = 30
)

type post struct {
	ID     int
	Author address
	Text   string
	At     int64
}

// appPath is this realm's path, as Shura records it. The deploy script
// rewrites it together with gnomod.toml.
const appPath = "gno.land/r/g1ahmzlnup9fmmcsk9ajy4xxm69teasv6jkq2fcw/shura/v2/wall"

var (
	posts []*post
	byWho = map[address]int{}
	self  = strings.TrimPrefix(appPath, "gno.land")
)

// Post writes on the wall.
func Post(cur realm, text string) int {
	caller := cur.Previous().Address()
	text = strings.TrimSpace(text)
	if text == "" {
		panic("write something")
	}
	if len(text) > maxText {
		panic("keep it under 280 characters")
	}
	if byWho[caller] >= maxPosts {
		panic("20 posts per person on this demo wall")
	}
	byWho[caller]++
	p := &post{ID: len(posts) + 1, Author: caller, Text: text, At: runtime.ChainHeight()}
	posts = append(posts, p)
	chain.Emit("Posted", "id", strconv.Itoa(p.ID), "author", caller.String())
	return p.ID
}

// Report sends a post to the tavern room, citing one of its rules (0 for
// "other"). Nothing is hidden until the room votes.
func Report(cur realm, id int, rule int, reason string) int {
	p := mustPost(id)
	reporter := cur.Previous().Address()
	link := self + ":post/" + strconv.Itoa(p.ID)
	return shura.Flag(cross(cur), room, strconv.Itoa(p.ID), p.Author, p.Text, link, reporter, rule, reason)
}

func mustPost(id int) *post {
	if id < 1 || id > len(posts) {
		panic("no post #" + strconv.Itoa(id))
	}
	return posts[id-1]
}

func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "api/posts" {
		return postsJSON()
	}
	if strings.HasPrefix(path, "post/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "post/"))
		if err != nil || id < 1 || id > len(posts) {
			return "# Not found\n\n[Back to the Wall](" + self + ")\n"
		}
		var b strings.Builder
		b.WriteString("[The Wall](" + self + ") / Post #" + strconv.Itoa(id) + "\n\n")
		writePost(&b, posts[id-1], true)
		return b.String()
	}

	var b strings.Builder
	b.WriteString("# The Wall\n\n")
	b.WriteString("Say something to everyone. This wall has no admin: if a post is reported, ")
	b.WriteString("the [tavern](" + shuraPath() + ":room/tavern) room decides together on [Shura](" + shuraPath() + ").\n\n")
	b.WriteString("<gno-form exec=\"Post\">\n<gno-textarea name=\"text\" placeholder=\"What is on your mind? (280 characters)\" rows=\"3\" required=\"true\" />\n</gno-form>\n\n")

	if len(posts) == 0 {
		b.WriteString("The wall is empty. Be the first.\n")
		return b.String()
	}
	b.WriteString("## Latest\n\n")
	shown := 0
	for i := len(posts) - 1; i >= 0 && shown < pageSize; i-- {
		writePost(&b, posts[i], false)
		shown++
	}
	return b.String()
}

func writePost(b *strings.Builder, p *post, full bool) {
	id := strconv.Itoa(p.ID)
	who := p.Author.String()
	head := ufmt.Sprintf("**#%d** · [%s…%s](/u/%s) · block %d", p.ID, who[:7], who[len(who)-4:], who, p.At)

	// The whole Shura integration on the read side: two calls.
	if shura.IsHidden(room, appPath, id) {
		b.WriteString(head + "\n\n> " + shura.Notice(room, appPath, id) + "\n\n---\n\n")
		return
	}
	b.WriteString(head + "\n\n")
	b.WriteString(sanitize.Blockquote(p.Text) + "\n\n")
	if n := shura.Notice(room, appPath, id); n != "" {
		b.WriteString(n + "\n\n")
	} else {
		b.WriteString("[Report](" + self + ":post/" + id + ")\n\n")
	}
	if full && shura.CaseOf(room, appPath, id) == 0 {
		if rules := shura.Rules(room); len(rules) > 0 {
			b.WriteString("**The tavern's rules**\n\n")
			for i, rule := range rules {
				b.WriteString(strconv.Itoa(i+1) + ". " + sanitize.InlineText(rule) + "\n")
			}
			b.WriteString("\n")
		}
		b.WriteString("<gno-form exec=\"Report\">\n<gno-input name=\"id\" type=\"number\" placeholder=\"Post\" value=\"" + id + "\" readonly=\"true\" />\n")
		desc := " description=\"Which rule does it break? (0 if none fits)\""
		for i := 0; i <= len(shura.Rules(room)); i++ {
			b.WriteString("<gno-select name=\"rule\" value=\"" + strconv.Itoa(i) + "\"" + desc + " />\n")
			desc = ""
		}
		b.WriteString("<gno-input name=\"reason\" placeholder=\"Why should the room look at this?\" required=\"true\" />\n</gno-form>\n\n")
	}
	b.WriteString("---\n\n")
}

func shuraPath() string { return strings.TrimSuffix(self, "/wall") }

// postsJSON is the wall's feed for web apps: newest first, with each post's
// Shura status. Hidden posts carry no text.
func postsJSON() string {
	var b strings.Builder
	b.WriteString("{\"room\":\"" + room + "\",\"app\":\"" + appPath + "\",\"posts\":[")
	for i := len(posts) - 1; i >= 0 && i >= len(posts)-100; i-- {
		p := posts[i]
		id := strconv.Itoa(p.ID)
		text := p.Text
		if shura.IsHidden(room, appPath, id) {
			text = ""
		}
		if i != len(posts)-1 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf("{\"id\":%d,\"author\":\"%s\",\"at\":%d,\"text\":%s,\"status\":\"%s\",\"case\":%d}",
			p.ID, p.Author.String(), p.At, jsonStr(text), shura.StatusOf(room, appPath, id), shura.CaseOf(room, appPath, id)))
	}
	b.WriteString("]}")
	return b.String()
}

func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, c := range s {
		switch {
		case c == '"':
			b.WriteString("\\\"")
		case c == '\\':
			b.WriteString("\\\\")
		case c == '\n':
			b.WriteString("\\n")
		case c < 0x20:
			b.WriteString(" ")
		default:
			b.WriteRune(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
