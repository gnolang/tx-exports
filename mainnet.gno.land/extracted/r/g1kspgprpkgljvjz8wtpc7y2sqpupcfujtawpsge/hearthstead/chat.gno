package hearthstead

import (
	"chain"
	"strings"
	"time"
)

// On-chain social layer: Town Square public chat (with animated speech bubbles
// on the live SVG map), direct villager mail (Whisper), and Mason/Elder town
// motto notices. Strictly sanitized and ring-buffered for O(1) bounded storage.

const (
	maxChat      = 24
	maxInbox     = 10
	maxMsgLen    = 120
	maxMottoLen  = 80
	chatCooldown = 10 * time.Second
	bubbleTTL    = 30 * time.Minute
	MottoMinRep  = int64(200) // Mason rank
)

type ChatMessage struct {
	From address
	Name string
	At   time.Time
	Text string
}

var (
	townChat  []ChatMessage
	mailboxes = map[address][]ChatMessage{}
	townMotto string
)

// sanitizeMsg accepts 1..maxLen safe printable ASCII chars, rejecting HTML,
// Markdown control symbols, quotes and backslashes so messages can never break
// SVG, gnoweb Markdown tables, or JSON API output.
func sanitizeMsg(s string, maxLen int) (string, bool) {
	s = strings.TrimSpace(s)
	if len(s) == 0 || len(s) > maxLen {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 32 || c > 126 {
			return "", false
		}
		switch c {
		case '<', '>', '"', '\\', '`', '[', ']', '|':
			return "", false
		}
	}
	return s, true
}

// Say posts a message in the Hearthstead Town Square chat and shows an animated
// speech bubble above your villager on the map for 30 minutes.
func Say(cur realm, message string) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	mustNotBeMuted(v, now)
	clean, ok := sanitizeMsg(message, maxMsgLen)
	if !ok {
		panic("message must be 1-120 plain ASCII characters without < > \" \\ ` [ ] |")
	}
	if !v.LastSaidAt.IsZero() && now.Sub(v.LastSaidAt) < chatCooldown {
		panic("slow down: wait a few seconds before speaking again")
	}
	msg := ChatMessage{From: v.Addr, Name: v.Name, At: now, Text: clean}
	townChat = append(townChat, msg)
	if len(townChat) > maxChat {
		townChat = townChat[len(townChat)-maxChat:]
	}
	v.LastSaid = clean
	v.LastSaidAt = now
	chain.Emit("Say", "villager", v.Addr.String(), "name", v.Name)
}

// Whisper sends a direct note to another villager's mailbox.
func Whisper(cur realm, toName, message string) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	mustNotBeMuted(v, now)
	if !validName(toName) {
		panic("unknown recipient")
	}
	dstAddr, ok := byName[lowerStr(toName)]
	if !ok {
		panic("nobody named " + toName)
	}
	if dstAddr == v.Addr {
		panic("you cannot whisper to yourself")
	}
	clean, ok := sanitizeMsg(message, maxMsgLen)
	if !ok {
		panic("message must be 1-120 plain ASCII characters without < > \" \\ ` [ ] |")
	}
	box := append(mailboxes[dstAddr], ChatMessage{From: v.Addr, Name: v.Name, At: now, Text: clean})
	if len(box) > maxInbox {
		box = box[len(box)-maxInbox:]
	}
	mailboxes[dstAddr] = box
	chain.Emit("Whisper", "from", v.Addr.String(), "to", dstAddr.String())
}

// SetMotto lets a Mason or Elder pin a live Town Motto banner on the home page.
func SetMotto(cur realm, motto string) {
	v := mustVillager(caller())
	now := time.Now()
	rollDay(now)
	if v.Rep < MottoMinRep {
		panic("setting the town motto needs the rank Mason (" + i64(MottoMinRep) + " reputation)")
	}
	clean, ok := sanitizeMsg(motto, maxMottoLen)
	if !ok {
		panic("motto must be 1-80 plain ASCII characters without < > \" \\ ` [ ] |")
	}
	townMotto = clean
	logEvent(v.Name + " set the town motto: " + clean)
	chain.Emit("SetMotto", "villager", v.Addr.String())
}

// recentSpeaker reports whether a villager spoke recently enough for a map speech bubble.
func recentSpeaker(v *Villager, now time.Time) bool {
	return !v.LastSaidAt.IsZero() && now.Sub(v.LastSaidAt) < bubbleTTL
}
