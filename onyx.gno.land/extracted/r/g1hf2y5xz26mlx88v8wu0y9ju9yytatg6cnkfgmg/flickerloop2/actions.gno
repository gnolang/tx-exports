package flickerloop2

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Events emitted by this realm.
const (
	EventLoopCreated   = "LoopCreated"
	EventFrameAdded    = "FrameAdded"
	EventLoopPublished = "LoopPublished"
	EventJamOpened     = "JamOpened"
	EventSlotDrawn     = "SlotDrawn"
	EventApplause      = "Applause"
	EventLoopMinted    = "LoopMinted"
)

// caller returns who crossed into this realm, after checking that cur really
// is this realm's own frame.
func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("flickerloop: spoofed realm")
	}
	return cur.Previous().Address()
}

func newLoop(kind Kind, creator address, title, prompt string, width, height, fps int) *loop {
	nextID++
	l := &loop{
		id:         nextID,
		kind:       kind,
		title:      title,
		prompt:     prompt,
		creator:    creator,
		width:      width,
		height:     height,
		fps:        fps,
		createdAt:  runtime.ChainHeight(),
		applauders: avl.NewTree(),
		slotOwners: avl.NewTree(),
	}
	loops.Set(idKey(l.id), l)
	return l
}

func mustOwnDraft(id int, who address) *loop {
	l := getLoop(id)
	if l.kind != KindSolo {
		panic("flickerloop: this is a jam; draw a slot with DrawSlot instead")
	}
	if l.creator != who {
		panic("flickerloop: only the creator can edit this loop")
	}
	if l.published {
		panic("flickerloop: loop is already published and can no longer change")
	}
	return l
}

func mustIndex(l *loop, index int) {
	if index < 0 || index >= len(l.frames) {
		panic(ufmt.Sprintf("flickerloop: frame %d does not exist (loop has %d)", index, len(l.frames)))
	}
}

// ---- solo loops ----

// CreateLoop starts a draft loop and returns its id. Add frames with
// AddFrame, then call Publish.
func CreateLoop(cur realm, title string, width, height, fps int) int {
	who := caller(cur)
	t := validateTitle(title)
	validateSize(width, height, fps)
	l := newLoop(KindSolo, who, t, "", width, height, fps)
	chain.Emit(EventLoopCreated, "id", strconv.Itoa(l.id), "creator", who.String(), "kind", "solo")
	return l.id
}

// AddFrame appends one frame to a draft loop you created. It returns the new
// frame count.
func AddFrame(cur realm, id int, frame string) int {
	who := caller(cur)
	l := mustOwnDraft(id, who)
	if len(l.frames) >= MaxFrames {
		panic(ufmt.Sprintf("flickerloop: loop already has the maximum of %d frames", MaxFrames))
	}
	l.frames = append(l.frames, normalizeFrame(frame, l.width, l.height))
	l.artists = append(l.artists, who)
	chain.Emit(EventFrameAdded, "id", strconv.Itoa(id), "index", strconv.Itoa(len(l.frames)-1))
	return len(l.frames)
}

// ReplaceFrame redraws one frame of a draft loop you created.
func ReplaceFrame(cur realm, id, index int, frame string) {
	who := caller(cur)
	l := mustOwnDraft(id, who)
	mustIndex(l, index)
	l.frames[index] = normalizeFrame(frame, l.width, l.height)
}

// RemoveFrame deletes one frame of a draft loop you created.
func RemoveFrame(cur realm, id, index int) {
	who := caller(cur)
	l := mustOwnDraft(id, who)
	mustIndex(l, index)
	frames := make([]string, 0, len(l.frames)-1)
	artists := make([]address, 0, len(l.artists)-1)
	for i := range l.frames {
		if i != index {
			frames = append(frames, l.frames[i])
			artists = append(artists, l.artists[i])
		}
	}
	l.frames = frames
	l.artists = artists
}

// Publish freezes a draft loop and hangs it in the gallery. It needs at least
// MinFrames frames. A published loop can be applauded and minted.
func Publish(cur realm, id int) {
	who := caller(cur)
	l := mustOwnDraft(id, who)
	if len(l.frames) < MinFrames {
		panic(ufmt.Sprintf("flickerloop: a loop needs at least %d frames to publish", MinFrames))
	}
	l.markPublished(runtime.ChainHeight())
	chain.Emit(EventLoopPublished, "id", strconv.Itoa(id))
}

// ---- jams (exquisite corpse) ----

// OpenJam opens a collaborative loop with a fixed number of empty frame
// slots. Each address may draw exactly one slot. While the jam is open the
// gallery shows only the bottom row of each drawn frame, so artists continue
// each other's motion half-blind. When the last slot is filled the loop is
// complete and published.
func OpenJam(cur realm, title, prompt string, width, height, fps, slots int) int {
	who := caller(cur)
	t := validateTitle(title)
	p := validatePrompt(prompt)
	validateSize(width, height, fps)
	if slots < MinSlots || slots > MaxSlots {
		panic(ufmt.Sprintf("flickerloop: a jam needs %d-%d slots", MinSlots, MaxSlots))
	}
	l := newLoop(KindJam, who, t, p, width, height, fps)
	l.frames = make([]string, slots)
	l.artists = make([]address, slots)
	openJams.Set(idKey(l.id), l)
	chain.Emit(EventJamOpened, "id", strconv.Itoa(l.id), "creator", who.String(), "slots", strconv.Itoa(slots))
	return l.id
}

// DrawSlot claims an empty slot in an open jam and draws its frame in the
// same transaction. One slot per address per jam. It returns how many slots
// are still empty.
func DrawSlot(cur realm, id, slot int, frame string) int {
	who := caller(cur)
	l := getLoop(id)
	if l.kind != KindJam {
		panic("flickerloop: this loop is not a jam")
	}
	if l.published {
		panic("flickerloop: this jam is already complete")
	}
	if slot < 0 || slot >= len(l.frames) {
		panic(ufmt.Sprintf("flickerloop: slot %d does not exist (jam has %d)", slot, len(l.frames)))
	}
	if l.frames[slot] != "" {
		panic(ufmt.Sprintf("flickerloop: slot %d is already drawn", slot))
	}
	if l.slotOwners.Has(who.String()) {
		panic("flickerloop: you already drew a slot in this jam")
	}
	l.frames[slot] = normalizeFrame(frame, l.width, l.height)
	l.artists[slot] = who
	l.slotOwners.Set(who.String(), slot)
	chain.Emit(EventSlotDrawn, "id", strconv.Itoa(id), "slot", strconv.Itoa(slot), "artist", who.String())

	left := len(l.frames) - l.filledCount()
	if left == 0 {
		openJams.Remove(idKey(id))
		l.markPublished(runtime.ChainHeight())
		chain.Emit(EventLoopPublished, "id", strconv.Itoa(id))
	}
	return left
}

// ---- applause ----

// Applaud gives a published loop one clap. One clap per address per loop, and
// you cannot clap for a loop you made or drew in. It returns the new count.
func Applaud(cur realm, id int) int {
	who := caller(cur)
	l := getLoop(id)
	if !l.published {
		panic("flickerloop: only published loops can be applauded")
	}
	for _, a := range l.artists {
		if a == who {
			panic("flickerloop: you cannot applaud your own loop")
		}
	}
	if l.creator == who {
		panic("flickerloop: you cannot applaud your own loop")
	}
	if l.applauders.Has(who.String()) {
		panic("flickerloop: you already applauded this loop")
	}
	ranking.Remove(rankKey(l))
	l.applause++
	l.applauders.Set(who.String(), true)
	ranking.Set(rankKey(l), l)
	chain.Emit(EventApplause, "id", strconv.Itoa(id), "from", who.String(), "total", strconv.Itoa(l.applause))
	return l.applause
}

// ---- read-only helpers (callable with gnokey query vm/qeval) ----

// LoopCount returns how many loops (drafts, jams and published) exist.
func LoopCount() int { return loops.Size() }

// PublishedCount returns how many loops hang in the gallery.
func PublishedCount() int { return gallery.Size() }

// FrameCount returns the number of frames (or jam slots) of a loop.
func FrameCount(id int) int { return len(getLoop(id).frames) }

// CurrentFrame returns the index of the frame a published loop shows at the
// current block height.
func CurrentFrame(id int) int {
	l := getLoop(id)
	if !l.published {
		panic("flickerloop: loop is not published yet")
	}
	return l.frameIndexAt(runtime.ChainHeight())
}

// Frame returns one frame of a published loop.
func Frame(id, index int) string {
	l := getLoop(id)
	if !l.published {
		panic("flickerloop: loop is not published yet")
	}
	mustIndex(l, index)
	return l.frames[index]
}

// Applause returns a loop's clap count.
func Applause(id int) int { return getLoop(id).applause }

// HasApplauded reports whether addr already clapped for a loop.
func HasApplauded(id int, addr address) bool {
	return getLoop(id).applauders.Has(addr.String())
}

// Contributors returns every distinct artist of a loop, in frame order.
func Contributors(id int) []address { return getLoop(id).contributors() }
