// Package pledgeboard is the Tavern Pledge Board realm.
//
// The Tavern Pledge Board is a public, on-chain commitment board:
// anyone can post a pledge (a promise plus a deadline in blocks),
// mark their own pledge as done once they have kept it, and anyone
// else can publicly support (attest to) a pledge. All state lives in
// the realm, and Render() draws the board for gnoweb.
package pledgeboard

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Pledge is a single commitment posted on the board.
type Pledge struct {
	ID         uint64
	Author     address
	Text       string
	CreatedAt  int64 // block height when the pledge was posted
	Deadline   int64 // block height by which the author pledges to be done
	Done       bool
	DoneAt     int64 // block height when the pledge was marked done (0 while open)
	Supporters []address
}

// pledges holds every pledge ever posted; a pledge's ID is its index+1.
var pledges []*Pledge

// ---------------------------------------------------------------------------
// Write functions (callable via MsgCall)
// ---------------------------------------------------------------------------

// MakePledge posts a new pledge on the board and returns its ID.
// deadlineBlocks is how many blocks from now the author gives
// themselves to keep the pledge.
func MakePledge(cur realm, text string, deadlineBlocks int64) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
	caller := unsafe.OriginCaller()
	text = strings.TrimSpace(text)
	if text == "" {
		panic("pledge text must not be empty")
	}
	if len(text) > 280 {
		panic("pledge text must be at most 280 characters")
	}
	if deadlineBlocks <= 0 {
		panic("deadline must be at least 1 block in the future")
	}
	now := runtime.ChainHeight()
	p := &Pledge{
		ID:         uint64(len(pledges)) + 1,
		Author:     caller,
		Text:       text,
		CreatedAt:  now,
		Deadline:   now + deadlineBlocks,
		Supporters: []address{},
	}
	pledges = append(pledges, p)
	return p.ID
}

// CompletePledge marks one of the caller's own pledges as done.
func CompletePledge(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
	caller := unsafe.OriginCaller()
	p := mustPledge(id)
	if p.Author != caller {
		panic("only the pledge author can complete it")
	}
	if p.Done {
		panic("pledge is already done")
	}
	p.Done = true
	p.DoneAt = runtime.ChainHeight()
}

// SupportPledge publicly attests support for someone else's pledge.
// One address can support a given pledge at most once, and authors
// cannot support their own pledge.
func SupportPledge(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("invalid non-user call")
	}
	caller := unsafe.OriginCaller()
	p := mustPledge(id)
	if p.Author == caller {
		panic("you cannot support your own pledge")
	}
	for _, s := range p.Supporters {
		if s == caller {
			panic("you already support this pledge")
		}
	}
	p.Supporters = append(p.Supporters, caller)
}

// ---------------------------------------------------------------------------
// Read functions
// ---------------------------------------------------------------------------

// PledgeCount returns how many pledges have been posted in total.
func PledgeCount() uint64 {
	return uint64(len(pledges))
}

// SupportCount returns how many supporters a pledge has.
func SupportCount(id uint64) int {
	return len(mustPledge(id).Supporters)
}

// IsDone reports whether a pledge has been marked done.
func IsDone(id uint64) bool {
	return mustPledge(id).Done
}

// ---------------------------------------------------------------------------
// Rendering (gnoweb)
// ---------------------------------------------------------------------------

// Render draws the board. The root path shows every pledge; the path
// "pledge/<id>" shows a single pledge with its supporters.
func Render(path string) string {
	if path == "" {
		return renderBoard()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "pledge" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err == nil {
			if p := findPledge(id); p != nil {
				return renderPledge(p)
			}
		}
		return "# Tavern Pledge Board\n\nPledge not found: `" + path + "`\n"
	}
	return "# Tavern Pledge Board\n\nUnknown path: `" + path + "`\n"
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Tavern Pledge Board\n\n")
	b.WriteString("A public board of on-chain commitments. Make a pledge, keep it, mark it done — and cheer on everyone else's.\n\n")

	open, done := 0, 0
	for _, p := range pledges {
		if p.Done {
			done++
		} else {
			open++
		}
	}
	b.WriteString("**Pledges:** " + strconv.Itoa(len(pledges)) +
		" total · " + strconv.Itoa(open) + " open · " + strconv.Itoa(done) + " kept\n\n")

	if len(pledges) == 0 {
		b.WriteString("_The board is empty. Be the first to make a pledge!_\n")
		return b.String()
	}

	b.WriteString("## Pledges\n\n")
	// Newest first.
	for i := len(pledges) - 1; i >= 0; i-- {
		p := pledges[i]
		b.WriteString("### Pledge #" + strconv.FormatUint(p.ID, 10) + " — " + statusOf(p) + "\n\n")
		b.WriteString("> " + p.Text + "\n\n")
		b.WriteString("- By: `" + p.Author.String() + "`\n")
		b.WriteString("- Posted at block: " + strconv.FormatInt(p.CreatedAt, 10) + "\n")
		b.WriteString("- Deadline block: " + strconv.FormatInt(p.Deadline, 10) + "\n")
		if p.Done {
			b.WriteString("- Kept at block: " + strconv.FormatInt(p.DoneAt, 10) + "\n")
		}
		b.WriteString("- Supporters: " + strconv.Itoa(len(p.Supporters)) + "\n")
		b.WriteString("- Details: [pledge/" + strconv.FormatUint(p.ID, 10) + "](pledge/" + strconv.FormatUint(p.ID, 10) + ")\n\n")
	}
	return b.String()
}

func renderPledge(p *Pledge) string {
	var b strings.Builder
	b.WriteString("# Pledge #" + strconv.FormatUint(p.ID, 10) + " — " + statusOf(p) + "\n\n")
	b.WriteString("> " + p.Text + "\n\n")
	b.WriteString("- By: `" + p.Author.String() + "`\n")
	b.WriteString("- Posted at block: " + strconv.FormatInt(p.CreatedAt, 10) + "\n")
	b.WriteString("- Deadline block: " + strconv.FormatInt(p.Deadline, 10) + "\n")
	if p.Done {
		b.WriteString("- Kept at block: " + strconv.FormatInt(p.DoneAt, 10) + "\n")
	}
	b.WriteString("\n## Supporters (" + strconv.Itoa(len(p.Supporters)) + ")\n\n")
	if len(p.Supporters) == 0 {
		b.WriteString("_No supporters yet._\n")
	} else {
		for _, s := range p.Supporters {
			b.WriteString("- `" + s.String() + "`\n")
		}
	}
	b.WriteString("\n[Back to the board](../)\n")
	return b.String()
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func statusOf(p *Pledge) string {
	if p.Done {
		return "KEPT"
	}
	if runtime.ChainHeight() > p.Deadline {
		return "OVERDUE"
	}
	return "OPEN"
}

func findPledge(id uint64) *Pledge {
	if id == 0 || id > uint64(len(pledges)) {
		return nil
	}
	return pledges[id-1]
}

func mustPledge(id uint64) *Pledge {
	p := findPledge(id)
	if p == nil {
		panic("pledge not found")
	}
	return p
}
