package hub

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nym-noren001/noren/v0"
)

func reactionIndex(kind string) int {
	for i, k := range reactionKinds {
		if k == kind {
			return i
		}
	}
	panic("unknown reaction; use sakura, sparkle, matcha or party")
}

// React adds the caller's reaction of one kind to page. Each wallet can react
// once with each kind.
func React(cur realm, page address, kind string) {
	refuseCoins(0, cur)
	p := mustPage(page.String())
	i := reactionIndex(kind)
	fan := callerOf(0, cur).String()
	key := "r/"+p.owner.String()+"/"
	bits := int64(0)
	if f, ok := getRecord(key, fan); ok {
		bits = atoi64(f[0])
	}
	if bits&(1<<uint(i)) != 0 {
		panic("you have already reacted with " + kind)
	}
	setRecord(key, fan, []string{i64(bits | 1<<uint(i))})
	p.reactions[i]++
	chain.Emit("React", "page", p.owner.String(), "fan", fan, "kind", kind)
}

func emaKey(p *page, chunk int) string {
	return "e/" + p.owner.String() + "/" + padded(chunk)
}

func getChunk(p *page, chunk int) *emaChunk {
	if v := st.ema.Get(emaKey(p, chunk)); v != nil {
		return v.(*emaChunk)
	}
	return nil
}

// newestEntries returns up to n of the most recent wishes, newest first.
func newestEntries(p *page, n int) []emaEntry {
	out := []emaEntry{}
	if p.emaSeq == 0 {
		return out
	}
	for c := (p.emaSeq - 1) / EmaChunkSize; c >= p.emaFirst && len(out) < n; c-- {
		ch := getChunk(p, c)
		if ch == nil {
			continue
		}
		for i := len(ch.entries) - 1; i >= 0 && len(out) < n; i-- {
			out = append(out, ch.entries[i])
		}
	}
	return out
}

// HangEma hangs a wish (絵馬) on page's wall. A wallet can hang one wish per
// page every 10 blocks. The wall keeps the newest 100 wishes and every pinned
// one.
func HangEma(cur realm, page address, text string) {
	refuseCoins(0, cur)
	p := mustPage(page.String())
	fan := callerOf(0, cur)
	t := checkText(text, noren.MaxMessageLen, "wish")
	now := runtime.ChainHeight()
	for _, e := range newestEntries(p, EmaChunkSize) {
		if e.fan == fan && now-e.at < EmaCooldownBlocks {
			panic("you just hung a wish here; wait a few blocks")
		}
	}
	chunk := p.emaSeq / EmaChunkSize
	ch := getChunk(p, chunk)
	if ch == nil {
		ch = &emaChunk{}
		// Keep at most EmaChunks chunks; dropping the oldest releases its deposit.
		if chunk-p.emaFirst >= EmaChunks {
			st.ema.Remove(emaKey(p, p.emaFirst))
			p.emaFirst++
		}
	}
	p.emaSeq++
	ch.entries = append(ch.entries, emaEntry{id: p.emaSeq, fan: fan, text: t, at: now})
	st.ema.Set(emaKey(p, chunk), ch)
	chain.Emit("Ema", "page", p.owner.String(), "fan", fan.String(), "id", i64(int64(p.emaSeq)))
}

func findEma(p *page, id int) (*emaChunk, int) {
	if id < 1 || id > p.emaSeq {
		panic("no such wish")
	}
	c := (id - 1) / EmaChunkSize
	ch := getChunk(p, c)
	if ch == nil {
		panic("that wish has left the wall")
	}
	for i, e := range ch.entries {
		if e.id == id {
			return ch, i
		}
	}
	panic("no such wish")
}

// PinEma pins (or unpins) a wish on the caller's wall. At most 3 are pinned,
// and pinned wishes stay when older ones leave the wall.
func PinEma(cur realm, id int) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	for i, e := range p.pinned {
		if e.id == id {
			p.pinned = append(p.pinned[:i:i], p.pinned[i+1:]...)
			chain.Emit("EmaUnpinned", "page", p.owner.String(), "id", i64(int64(id)))
			return
		}
	}
	if len(p.pinned) >= MaxPinned {
		panic("unpin a wish first: at most 3 are pinned")
	}
	ch, i := findEma(p, id)
	p.pinned = append(p.pinned, ch.entries[i])
	chain.Emit("EmaPinned", "page", p.owner.String(), "id", i64(int64(id)))
}

// HideEma hides (or shows again) a wish on the caller's wall.
func HideEma(cur realm, id int) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	// A pinned wish can outlive its chunk; it is then hidden in the pinned list only.
	if id >= 1 && (id-1)/EmaChunkSize < p.emaFirst {
		for j := range p.pinned {
			if p.pinned[j].id == id {
				p.pinned[j].hidden = !p.pinned[j].hidden
				chain.Emit("EmaHidden", "page", p.owner.String(), "id", i64(int64(id)), "hidden", boolStr(p.pinned[j].hidden))
				return
			}
		}
	}
	ch, i := findEma(p, id)
	ch.entries[i].hidden = !ch.entries[i].hidden
	for j := range p.pinned {
		if p.pinned[j].id == id {
			p.pinned[j].hidden = ch.entries[i].hidden
		}
	}
	st.ema.Set(emaKey(p, (id-1)/EmaChunkSize), ch)
	chain.Emit("EmaHidden", "page", p.owner.String(), "id", i64(int64(id)), "hidden", boolStr(ch.entries[i].hidden))
}
