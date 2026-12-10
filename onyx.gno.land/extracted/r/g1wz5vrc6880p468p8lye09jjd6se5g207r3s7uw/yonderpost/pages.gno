package yonderpost

import (
	"strconv"
	"strings"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos"
	yonder "gno.land/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder"
)

// Render routes gnoweb paths to pages:
//
//	""                 home: latest postcards, forms to write and check mail
//	"write/X/Y"        write a postcard from star (X, Y) (also write?x=&y=)
//	"card/N"           postcard number N
//	"mail/ADDR"        the postcards sent to ADDR (also mail?addr=)
//	"api/..."          the same records as JSON, for apps (see api.gno)
func Render(path string) string {
	route, query, _ := strings.Cut(path, "?")
	if route == "api" || strings.HasPrefix(route, "api/") {
		return renderAPI(route, query)
	}
	parts := strings.Split(strings.Trim(route, "/"), "/")
	body := ""
	switch {
	case route == "":
		body = renderHome()
	case route == "write":
		body = renderWrite(queryValue(query, "x"), queryValue(query, "y"))
	case len(parts) == 3 && parts[0] == "write":
		body = renderWrite(parts[1], parts[2])
	case len(parts) == 2 && parts[0] == "card":
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err == nil {
			body = renderCard(id)
		}
	case route == "mail":
		body = renderMail(strings.Trim(queryValue(query, "addr"), " +")) // a form sends spaces as +
	case len(parts) == 2 && parts[0] == "mail":
		body = renderMail(parts[1])
	}
	if body == "" {
		body = "# Return to sender\n\nThere is no page at `" + plain(path) + "`.\n\n" + writeForm()
	}
	return nav() + body + footer()
}

func nav() string {
	return button(postURL, "Yonder Post", "outline") + " " + button(yonderURL, "Back to Yonder", "outline") + " " +
		button(yonderURL+":warp?n=1", "Warp to a star", "outline") + "\n\n"
}

func footer() string {
	return "\n\n---\n\n*Yonder Post · a separate realm built on [Yonder](" + yonderURL + ")'s universe · [source](" + postURL + "$source)*\n"
}

func renderHome() string {
	out := "# Yonder Post\n\n"
	if k := len(recent); k > 0 {
		c := recent[k-1]
		s, _ := cosmos.SystemAt(c.X, c.Y)
		out += image("The latest postcard: greetings from "+s.Name, cardSVG(s, c, 0)) + "\n\n"
	} else {
		s, _ := cosmos.SystemAt(22, -51)
		out += image("A sample postcard: greetings from "+s.Name, cardSVG(s, nil, 0)) + "\n\n"
	}
	out += "Send a postcard from any star in [Yonder](" + yonderURL + ") to a friend's wallet. "
	out += "Each card shows the real star and its worlds, carries a stamp for the star's class, "
	out += "and is postmarked with the block it was sent in. "
	out += "**" + plural(int(total), "postcard") + "** sent so far.\n\n"
	out += button(postURL+"#write-a-postcard", "Write a postcard", "") + " " + button(postURL+"#how-it-works", "How it works", "outline") + "\n\n"

	out += "<gno-columns>\n"
	out += "### Write a postcard\n\nPick a star by its coordinates, or press **Send a postcard** on any star page in Yonder.\n\n" + writeForm()
	out += "<gno-columns-sep>\n"
	out += "### Check your mail\n\nPaste a wallet address to see the postcards it has received.\n\n"
	out += "<gno-form path=\"mail\">\n  <gno-input name=\"addr\" placeholder=\"g1... wallet address\" />\n</gno-form>\n"
	out += "</gno-columns>\n\n"

	out += "## Latest postcards\n\n"
	if len(recent) == 0 {
		out += "*The mailbag is empty. Send the first one.*\n\n"
	}
	for i := len(recent) - 1; i >= 0; i-- {
		out += "- " + cardLine(recent[i]) + "\n"
	}

	out += "\n## How it works\n\n"
	out += "Yonder Post is its own realm, with its own state, but it lives in Yonder's universe. "
	out += "It **copies nothing**: it computes the very same stars by importing Yonder's `cosmos` package, "
	out += "and asks the Yonder realm who discovered each one.\n\n"
	out += "```go\nimport (\n\t\"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/cosmos\" // the same universe\n"
	out += "\t\"gno.land/r/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder\"        // who discovered what\n)\n\n"
	out += "s, _ := cosmos.SystemAt(x, y)                 // the star, its planets, its light\n"
	out += "by, block, found := yonder.DiscoveredBy(x, y) // its discoverer, if any\n```\n\n"
	out += "| Part | What it shows |\n|---|---|\n"
	out += "| The picture side | The star in its true colour and its worlds, sized by radius; habitable ones circled in green |\n"
	out += "| The stamp | The star's spectral class, from O (blue giants) to M (red dwarfs) |\n"
	out += "| The postmark | The block the card was sent in |\n"
	out += "| The note at the bottom | Who discovered the star on Yonder, read live from the Yonder realm |\n\n"
	out += "<gno-details summary=\"Rules\">\n\n"
	out += "- Postcards are sent from wallets, not from other contracts.\n"
	out += "- One postcard per sender per block (about 4 seconds).\n"
	out += "- Messages are chosen from six set lines, so there is nothing to spam or moderate.\n"
	out += "- A postcard can come from any real star, discovered or not.\n\n"
	out += "</gno-details>\n"
	return out
}

func writeForm() string {
	return "<gno-form path=\"write\">\n  <gno-input name=\"x\" placeholder=\"x: east-west, -1000000 to 1000000\" />\n  <gno-input name=\"y\" placeholder=\"y: south-north, -1000000 to 1000000\" />\n</gno-form>\n"
}

// renderWrite shows a postcard preview from star (x, y) and a send button
// for each message.
func renderWrite(xs, ys string) string {
	x, okx := parseCoord(xs)
	y, oky := parseCoord(ys)
	if !okx || !oky {
		return "# Write a postcard\n\nThose are not coordinates. Use whole numbers from -1000000 to 1000000.\n\n" + writeForm()
	}
	s, ok := cosmos.SystemAt(x, y)
	if !ok {
		return "# No star at (" + itoa(x) + ", " + itoa(y) + ")\n\nThere is nothing to send a postcard from here. " +
			"[Look around on Yonder](" + yonderURL + ":system/" + itoa(x) + "/" + itoa(y) + ") for the nearest stars, or try other coordinates.\n\n" + writeForm()
	}
	out := "# A postcard from " + s.Name + "\n\n"
	out += image("A postcard from "+s.Name+", a "+s.Star.Kind(), cardSVG(s, nil, 0)) + "\n\n"
	out += "**" + s.Name + "**"
	if nick := yonder.StarNickname(x, y); nick != "" {
		out += " (*" + nick + "*)"
	}
	out += " is " + article(s.Star.Spectral()) + " " + facts(s) + ", at (" + itoa(x) + ", " + itoa(y) + "). "
	out += "[Visit it on Yonder](" + yonderURL + ":system/" + itoa(x) + "/" + itoa(y) + ").\n\n"
	out += "## Pick a message\n\n"
	out += "| Message | |\n|---|---|\n"
	for i, m := range messages {
		href := postURL + "$help&func=Send&x=" + itoa(x) + "&y=" + itoa(y) + "&message=" + strconv.Itoa(i)
		out += "| *" + m[0] + " " + m[1] + "* | [Send this one](" + href + ") |\n"
	}
	out += "\n## How to send\n\n"
	out += "1. Press **Send this one** next to the message you like. A form opens with the star and message filled in.\n"
	out += "2. Fill in **to** with your friend's wallet address (it starts with `g1`).\n"
	out += "3. Press **Execute** and approve in your wallet. The card arrives in a few seconds.\n\n"
	out += "New to wallets? Yonder's [How to play](" + yonderURL + ":guide) page sets one up in a few minutes. Sending costs a little free test GNOT.\n"
	return out
}

func renderCard(id int64) string {
	c := cardByID(id)
	if c == nil {
		return ""
	}
	s, _ := cosmos.SystemAt(c.X, c.Y)
	out := "# Postcard #" + itoa(c.ID) + "\n\n"
	out += image("Postcard #"+itoa(c.ID)+" from "+s.Name+": "+messages[c.Message][0]+" "+messages[c.Message][1], cardSVG(s, c, 0)) + "\n\n"
	out += "Sent from [" + s.Name + "](" + yonderURL + ":system/" + itoa(c.X) + "/" + itoa(c.Y) + ") by " + mailLink(c.From) + " to " + mailLink(c.To) + ", block " + itoa(c.Height) + ".\n\n"
	out += button(postURL+":write/"+itoa(c.X)+"/"+itoa(c.Y), "Send one from "+s.Name, "") + " " +
		button(postURL+":mail/"+c.To.String(), "Open this mailbox", "outline") + " " +
		button(yonderURL+":system/"+itoa(c.X)+"/"+itoa(c.Y), "Visit "+s.Name, "outline") + "\n"
	return out
}

// mailShown is how many cards a mailbox page draws in full; older ones are
// listed.
const mailShown = 5

// mailListed is how many more cards a mailbox page lists as links.
const mailListed = 50

func renderMail(addr string) string {
	if !address(addr).IsValid() {
		return "# Mailbox\n\n`" + plain(addr) + "` is not a wallet address. Addresses start with `g1`.\n\n"
	}
	count := mailCount(addr)
	box := mailOf(addr, mailShown+mailListed)
	a := address(addr)
	out := "# Mailbox of " + cardName(a) + "\n\n`" + addr + "` · **" + plural(int(count), "postcard") + "**\n\n"
	if count == 0 {
		return out + "*No postcards yet.* Send one to a friend and ask them to send one back.\n\n" + button(postURL+"#write-a-postcard", "Write a postcard", "") + "\n"
	}
	for i := 0; i < len(box) && i < mailShown; i++ {
		c := box[i]
		s, _ := cosmos.SystemAt(c.X, c.Y)
		out += image("Postcard #"+itoa(c.ID)+" from "+s.Name, cardSVG(s, c, 0)) + "\n\n"
		out += cardLine(c) + "\n\n"
	}
	if len(box) > mailShown {
		out += "## Older postcards\n\n"
		for _, c := range box[mailShown:] {
			out += "- " + cardLine(c) + "\n"
		}
		if more := count - int64(len(box)); more > 0 {
			out += "\n*And " + plural(int(more), "older postcard") + ".*\n"
		}
	}
	return out
}

// cardLine is a one-line summary of a card, linking to it.
func cardLine(c *Postcard) string {
	return "[Postcard #" + itoa(c.ID) + "](" + postURL + ":card/" + itoa(c.ID) + ") from **" + c.Star + "**, " + mailLink(c.From) + " to " + mailLink(c.To) + ", block " + itoa(c.Height)
}

func mailLink(a address) string {
	return "[" + cardName(a) + "](" + postURL + ":mail/" + a.String() + ")"
}

func button(href, label, variant string) string {
	if variant == "" {
		return "<gno-button href=\"" + href + "\" label=\"" + label + "\" />"
	}
	return "<gno-button href=\"" + href + "\" label=\"" + label + "\" variant=\"" + variant + "\" />"
}

func plural(k int, noun string) string {
	if k == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(k) + " " + noun + "s"
}

// plain keeps only harmless characters of something a visitor typed, so a
// page can show it back. Without this, a crafted link could add its own
// headings, links or forms to a page that looks like ours.
func plain(s string) string {
	out := ""
	for i := 0; i < len(s) && len(out) < 60; i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.IndexByte("/_-.,@=?& ", c) >= 0 {
			out += s[i : i+1]
		}
	}
	if out == "" {
		return "?"
	}
	return out
}

// queryValue returns the value of key in a URL query like "x=1&y=2".
func queryValue(query, key string) string {
	for _, kv := range strings.Split(query, "&") {
		k, v, _ := strings.Cut(kv, "=")
		if k == key {
			return v
		}
	}
	return ""
}

func parseCoord(s string) (int64, bool) {
	v, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
	if err != nil || v < -cosmos.MaxCoord || v > cosmos.MaxCoord {
		return 0, false
	}
	return v, true
}

// article is "an" before a spectral type said with a vowel sound (an A0,
// an F5, an M3, an O9) and "a" otherwise.
func article(spectral string) string {
	if spectral != "" && strings.ContainsAny(spectral[:1], "AFMO") {
		return "an"
	}
	return "a"
}
