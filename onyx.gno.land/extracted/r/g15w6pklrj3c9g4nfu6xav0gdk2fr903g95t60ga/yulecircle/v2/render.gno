package yulecircle

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Render shows public pages for gnoweb.
//
//	""              list of circles
//	"c/<id>"        one circle (no assignment list)
//	"c/<id>/for/<addr>"  that address's assignment after the draw
//
// Assignments are still public on-chain. The /for/ page exists so a
// member can look their own up, and so we are honest about transparency.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if parts[0] == "c" && len(parts) == 2 {
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "Unknown page."
		}
		return renderCircle(id)
	}
	if parts[0] == "c" && len(parts) == 4 && parts[2] == "for" {
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "Unknown page."
		}
		return renderAssignment(id, address(parts[3]))
	}
	return "Unknown page."
}

func basePath() string {
	// PkgPath is "gno.land/r/..."; gnoweb links omit the domain.
	// Render has no cur, so this is the documented way to read our path.
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

func renderHome() string {
	out := "# Yule Circle\n\n"
	out += "A Secret Santa for groups on Gno.land. Join a circle, reveal your nonce, and get one person to give a gift to.\n\n"
	out += "**Fairness:** the draw is a public commit-reveal plus a single cycle, so nobody can rig who they get. "
	out += "**Not secret on-chain:** anyone who reads the chain can recompute the matching. Pages here just don't list other people's assignments.\n\n"
	out += "To join from the **Actions** tab: open `CommitOf`, type a secret nonce, and read the hex in the live **Result** (or click **Eval**). "
	out += "That is a free read-only query — do not click **Execute** for `CommitOf`, or your nonce would be broadcast. "
	out += "Copy the hex into `Join` along with the exact deposit.\n\n"
	n := CircleCount()
	if n == 0 {
		out += "No circles yet. Create one with `CreateCircle`.\n"
		return out
	}
	out += "## Circles\n\n"
	for id := 1; id <= n; id++ {
		c := mustCircle(id)
		out += "- [#" + strconv.Itoa(id) + " " + c.name + "](" + basePath() + ":c/" + strconv.Itoa(id) + ") — "
		out += c.status + ", " + strconv.Itoa(len(c.members)) + " members\n"
	}
	return out
}

func renderCircle(id int) string {
	if id <= 0 || id >= len(allCircles) || allCircles[id] == nil {
		return "Circle not found."
	}
	c := allCircles[id]
	out := "# " + c.name + "\n\n"
	out += "- Status: **" + c.status + "**\n"
	out += "- Organizer: `" + c.organizer.String() + "`\n"
	out += "- Deposit: " + strconv.FormatInt(c.deposit, 10) + " ugnot\n"
	out += "- Signup deadline: " + c.signupDeadline.UTC().Format(time.RFC3339) + "\n"
	out += "- Reveal deadline: " + c.revealDeadline.UTC().Format(time.RFC3339) + "\n"
	out += "- Confirm deadline: " + c.confirmDeadline.UTC().Format(time.RFC3339) + "\n"
	out += "- Members: " + strconv.Itoa(len(c.members)) + "\n\n"
	if len(c.members) == 0 {
		out += "Nobody has joined yet.\n"
		return out
	}
	out += "## Members\n\n"
	for _, m := range c.members {
		out += "- **" + m.name + "** (`" + m.addr.String() + "`)"
		if c.status == statusRevealing || c.status == statusDrawn {
			if m.revealed {
				out += " — revealed"
			} else {
				out += " — waiting to reveal"
			}
		}
		if c.status == statusDrawn {
			if m.receivedGift {
				out += ", gift confirmed"
			} else if m.depositReturned {
				out += ", deposit resolved"
			} else {
				out += ", waiting for gift confirmation"
			}
		}
		out += "\n"
		if m.wishlist != "" {
			out += "  - Wishlist: " + m.wishlist + "\n"
		}
	}
	if c.status == statusDrawn {
		out += "\nThe draw is done. Look up who someone gives to at "
		out += "`" + basePath() + ":c/" + strconv.Itoa(c.id) + "/for/<address>`"
		out += ". That page is public, because the chain is public.\n"
		if c.seedHex != "" {
			out += "\nDraw seed: `" + c.seedHex + "`\n"
		}
	}
	out += "\n[All circles](" + basePath() + ")\n"
	return out
}

func renderAssignment(id int, giver address) string {
	if id <= 0 || id >= len(allCircles) || allCircles[id] == nil {
		return "Circle not found."
	}
	c := allCircles[id]
	if c.status != statusDrawn {
		return "Names have not been drawn yet."
	}
	i := memberIndex(c, giver)
	if i < 0 {
		return "That address is not a member of this circle."
	}
	toAddr, toName := Gifttee(id, giver)
	out := "# Assignment in " + c.name + "\n\n"
	out += "`" + giver.String() + "` (**" + c.members[i].name + "**) gives a gift to "
	out += "**" + toName + "** (`" + toAddr.String() + "`).\n\n"
	wish := c.members[c.assignment[i]].wishlist
	if wish != "" {
		out += "Their wishlist: " + wish + "\n\n"
	}
	out += "_This matching is computed from the public seed and is readable on-chain._\n\n"
	out += "[Back to circle](" + basePath() + ":c/" + strconv.Itoa(c.id) + ")\n"
	return out
}
