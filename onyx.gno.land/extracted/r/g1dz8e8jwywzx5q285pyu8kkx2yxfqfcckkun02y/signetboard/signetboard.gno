// Package signetboard is a composable Gno.land showcase realm importing r/signet.
// It implements Signet's ActionTarget interface so hardware Passkey Smart Accounts can
// post hardware-attested Guild Wall notes and send 1-tap TouchID native ugnot tips
// directly from their isolated cur.Sub() g1... identities.
package signetboard

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet"
)

const (
	PkgPath          = "gno.land/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signetboard"
	DefaultAdminAddr = address("g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y")
	MaxNoteLen       = 280
)

type Note struct {
	ID               int
	AuthorAddr       address
	SignetAccountID  string // non-empty when posted via Signet cur.Sub()
	HardwareAttested bool
	Body             string
	CreatedHeight    int64
	TipsUgnot        int64
	TipCount         int
}

type boardTarget struct{}

var (
	admin         address = DefaultAdminAddr
	paused        bool
	successorPath string
	registered    bool
	notes         []*Note
	totalTips     int64
	singleton     = &boardTarget{}
)

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("signetboard: caller is not admin")
	}
}

func SetPaused(cur realm, p bool) {
	assertAdmin(cur)
	paused = p
}

func SetSuccessorPath(cur realm, path string) {
	assertAdmin(cur)
	successorPath = path
}

// RegisterWithSignet registers signetboard as a first-class ActionTarget on r/signet.
// Safe to call once right after deployment (or from tests).
func RegisterWithSignet(cur realm) {
	signet.RegisterActionTarget(
		cross(cur),
		"signetboard",
		"Hardware-Attested Guild Wall & 1-Tap TouchID Native ugnot Micro-Tips",
		singleton,
	)
	registered = true
}

// OnSignetAction implements signet.ActionTarget.
// Invoked by r/signet via target.OnSignetAction(cross(cur.Sub(accountID)), action, payload).
func (b *boardTarget) OnSignetAction(cur realm, action string, payload string) string {
	if paused {
		panic("signetboard: paused")
	}
	prev := cur.Previous()
	host, subpath, isSub := chain.SplitPkgSubPath(prev.PkgPath())
	if !isSub || host != signet.PkgPath || subpath == "" {
		panic("signetboard: OnSignetAction may only be invoked by a Signet cur.Sub() identity")
	}

	switch action {
	case "POST":
		id := appendNote(prev.Address(), subpath, true, payload)
		return "posted:" + strconv.Itoa(id)

	case "TIP":
		// payload format: "<noteID>|<amountUgnot>"
		parts := strings.Split(payload, "|")
		if len(parts) != 2 {
			panic("signetboard: TIP payload must be '<noteID>|<amountUgnot>'")
		}
		noteID, err := strconv.Atoi(strings.TrimSpace(parts[0]))
		if err != nil || noteID < 1 || noteID > len(notes) {
			panic("signetboard: invalid noteID")
		}
		tipAmt, err := strconv.ParseInt(strings.TrimSpace(parts[1]), 10, 64)
		if err != nil || tipAmt <= 0 {
			panic("signetboard: tip amount must be positive")
		}
		note := notes[noteID-1]
		// Forward native ugnot sent by Signet's cur.Sub() account directly to the note author
		rb := banker.NewReadonlyBanker()
		if rb.GetCoin(cur.Address(), "ugnot") < tipAmt {
			panic("signetboard: insufficient escrowed tip balance on board realm")
		}
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), note.AuthorAddr, chain.NewCoins(chain.NewCoin("ugnot", tipAmt)))
		note.TipsUgnot += tipAmt
		note.TipCount++
		totalTips += tipAmt
		return "tipped:" + strconv.Itoa(noteID) + ":" + strconv.FormatInt(tipAmt, 10)

	default:
		panic("signetboard: unsupported action: " + action)
	}
}

// PostDirect allows a standard Adena / gnokey EOA caller to post (without hardware Passkey badge)
// for side-by-side comparison in gnoweb.
func PostDirect(cur realm, body string) int {
	if paused {
		panic("signetboard: paused")
	}
	return appendNote(cur.Previous().Address(), "", false, body)
}

func appendNote(author address, accountID string, attested bool, body string) int {
	clean := strings.TrimSpace(body)
	if clean == "" || len(clean) > MaxNoteLen {
		panic("signetboard: note must be 1-280 characters")
	}
	id := len(notes) + 1
	notes = append(notes, &Note{
		ID:               id,
		AuthorAddr:       author,
		SignetAccountID:  accountID,
		HardwareAttested: attested,
		Body:             clean,
		CreatedHeight:    runtime.ChainHeight(),
	})
	return id
}

func NoteCount() int {
	return len(notes)
}

func GetNotesJSON() string {
	var sb strings.Builder
	sb.Grow(512 + len(notes)*180)
	sb.WriteString(`{"registered":` + strconv.FormatBool(registered))
	sb.WriteString(`,"totalNotes":` + strconv.Itoa(len(notes)))
	sb.WriteString(`,"totalTipsUgnot":` + strconv.FormatInt(totalTips, 10))
	sb.WriteString(`,"notes":[`)
	// Newest first
	for idx := len(notes) - 1; idx >= 0; idx-- {
		if idx < len(notes)-1 {
			sb.WriteByte(',')
		}
		n := notes[idx]
		sb.WriteString(`{"id":` + strconv.Itoa(n.ID))
		sb.WriteString(`,"author":"` + n.AuthorAddr.String() + `"`)
		sb.WriteString(`,"accountId":"` + escJSON(n.SignetAccountID) + `"`)
		sb.WriteString(`,"hardwareAttested":` + strconv.FormatBool(n.HardwareAttested))
		sb.WriteString(`,"body":"` + escJSON(n.Body) + `"`)
		sb.WriteString(`,"height":` + strconv.FormatInt(n.CreatedHeight, 10))
		sb.WriteString(`,"tipsUgnot":` + strconv.FormatInt(n.TipsUgnot, 10))
		sb.WriteString(`,"tipCount":` + strconv.Itoa(n.TipCount) + `}`)
	}
	sb.WriteString(`]}`)
	return sb.String()
}

func Render(path string) string {
	var sb strings.Builder
	sb.Grow(2048)

	sb.WriteString("# SignetBoard — Hardware-Attested Guild Wall\n\n")
	sb.WriteString("> Composable showcase realm importing [`r/signet`](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet). Every Passkey post and 1-tap TouchID `ugnot` micro-tip arrives from an isolated `cur.Sub()` `g1...` identity.\n\n")

	sb.WriteString("<gno-columns>\n")
	sb.WriteString("### Total Notes\n**" + strconv.Itoa(len(notes)) + "**\n\n")
	sb.WriteString("|||\n")
	sb.WriteString("### Total TouchID Tips\n**" + strconv.FormatInt(totalTips, 10) + " ugnot**\n\n")
	sb.WriteString("|||\n")
	sb.WriteString("### Signet Bus Status\n")
	if registered {
		sb.WriteString("**Connected** (`ActionTarget`)\n\n")
	} else {
		sb.WriteString("_Pending `RegisterWithSignet`_\n\n")
	}
	sb.WriteString("</gno-columns>\n\n---\n\n")

	if len(notes) == 0 {
		sb.WriteString("_No notes posted yet. Tap TouchID in the Signet web app to sign the first hardware-attested post!_\n")
		return sb.String()
	}

	for i := len(notes) - 1; i >= 0; i-- {
		n := notes[i]
		badge := "EOA"
		authorLink := "`" + n.AuthorAddr.String() + "`"
		if n.HardwareAttested {
			badge = "PASSKEY HARDWARE-ATTESTED"
			authorLink = "[`" + n.SignetAccountID + "`](/r/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/signet:account/" + n.SignetAccountID + ") (`" + n.AuthorAddr.String() + "`)"
		}
		sb.WriteString("### #" + strconv.Itoa(n.ID) + " — [" + badge + "]\n")
		sb.WriteString(n.Body + "\n\n")
		sb.WriteString("- **Author:** " + authorLink + " · **Block:** `" + strconv.FormatInt(n.CreatedHeight, 10) + "` · **Tips:** `" + strconv.FormatInt(n.TipsUgnot, 10) + " ugnot` (" + strconv.Itoa(n.TipCount) + ")\n\n---\n\n")
	}
	return sb.String()
}

func escJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", `\r`)
	return s
}
