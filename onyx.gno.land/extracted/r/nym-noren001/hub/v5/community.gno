package hub

import (
	"chain"
	"chain/runtime"

	"gno.land/p/nym-noren001/noren/v2"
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
	key := "r/" + p.owner.String() + "/"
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

// newestEntries returns up to n of the most recent wishes, newest first.
func newestEntries(p *page, n int) []emaEntry {
	out := []emaEntry{}
	if p.emaSeq == 0 {
		return out
	}
	for c := (p.emaSeq - 1) / EmaChunkSize; c >= p.emaFirst && len(out) < n; c-- {
		entries, ok := getChunk(p, c)
		if !ok {
			continue
		}
		for i := len(entries) - 1; i >= 0 && len(out) < n; i-- {
			out = append(out, entries[i])
		}
	}
	return out
}

// HangEma hangs a wish (絵馬) on page's wall. A wallet can hang one wish per
// page every 10 blocks. Wallets that do not support the page (other than its
// owner) share a budget of EmaOpenPerWindow wishes per EmaOpenWindowBlocks,
// each of them one per window, and the owner can close the wall to them
// (SetEmaWall). The wall keeps the newest 100 wishes and every pinned one.
func HangEma(cur realm, page address, text string) {
	refuseCoins(0, cur)
	p := mustPage(page.String())
	fan := callerOf(0, cur)
	t := checkText(text, noren.MaxMessageLen, "wish")
	now := runtime.ChainHeight()
	// The cooldown is kept per wallet and page, so it holds however busy the wall is.
	wKey := "w/" + p.owner.String() + "/"
	if f, ok := getRecord(wKey, fan.String()); ok && now-atoi64(f[0]) < EmaCooldownBlocks {
		panic("you just hung a wish here; wait a few blocks")
	}
	if fan != p.owner && !IsSupporter(p.owner.String(), fan.String()) {
		if p.emaSupportersOnly {
			panic("only this page's supporters can hang wishes here")
		}
		if now-p.emaOpenFrom >= EmaOpenWindowBlocks {
			p.emaOpenFrom, p.emaOpenCount = now, 0
		}
		// The log holds at most the budget's worth of wishes, newest last.
		kept := []openWish{}
		for _, w := range p.emaOpenLog {
			if now-w.at < EmaOpenWindowBlocks {
				if w.fan == fan {
					panic("you can hang one wish here every few minutes; support the page to skip the wait")
				}
				kept = append(kept, w)
			}
		}
		if p.emaOpenCount >= EmaOpenPerWindow {
			panic("this wall has had many new visitors; try again in a few minutes, or support the page to skip the wait")
		}
		p.emaOpenCount++
		if len(kept) >= EmaOpenPerWindow {
			kept = kept[1:]
		}
		p.emaOpenLog = append(kept, openWish{fan: fan, at: now})
	}
	chunk := p.emaSeq / EmaChunkSize
	entries, ok := getChunk(p, chunk)
	if !ok {
		// Keep at most EmaChunks chunks; dropping the oldest releases its deposit.
		if chunk-p.emaFirst >= EmaChunks {
			st.ema.Remove(emaKey(p, p.emaFirst))
			p.emaFirst++
		}
	}
	// Recorded only once the wish is accepted, after every check above.
	setRecord(wKey, fan.String(), []string{i64(now)})
	p.emaSeq++
	st.wishes++
	setChunk(p, chunk, append(entries, emaEntry{id: p.emaSeq, fan: fan, text: t, at: now}))
	chain.Emit("Ema", "page", p.owner.String(), "fan", fan.String(), "id", i64(int64(p.emaSeq)))
}

// findEma returns the chunk holding wish id, and the wish's index in it.
func findEma(p *page, id int) ([]emaEntry, int) {
	if id < 1 || id > p.emaSeq {
		panic("no such wish")
	}
	entries, ok := getChunk(p, (id-1)/EmaChunkSize)
	if !ok {
		panic("that wish has left the wall")
	}
	for i, e := range entries {
		if e.id == id {
			return entries, i
		}
	}
	panic("no such wish")
}

// PinEma pins (or unpins) a wish on the caller's wall. At most 3 are pinned,
// and pinned wishes stay when older ones leave the wall.
func PinEma(cur realm, id int) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	pinned := pinnedOf(p)
	for i, e := range pinned {
		if e.id == id {
			setPinned(p, append(pinned[:i:i], pinned[i+1:]...))
			chain.Emit("EmaUnpinned", "page", p.owner.String(), "id", i64(int64(id)))
			return
		}
	}
	if len(pinned) >= MaxPinned {
		panic("unpin a wish first: at most 3 are pinned")
	}
	entries, i := findEma(p, id)
	setPinned(p, append(pinned, entries[i]))
	chain.Emit("EmaPinned", "page", p.owner.String(), "id", i64(int64(id)))
}

// SetEmaWall chooses who can hang wishes on the caller's wall: everyone
// (supportersOnly false, the default) or only the page's supporters.
func SetEmaWall(cur realm, supportersOnly bool) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	p.emaSupportersOnly = supportersOnly
	chain.Emit("EmaWallSet", "page", p.owner.String(), "supportersOnly", boolStr(supportersOnly))
}

// HideEma hides (or shows again) a wish on the caller's wall.
func HideEma(cur realm, id int) {
	refuseCoins(0, cur)
	p := mustPage(callerOf(0, cur).String())
	pinned := pinnedOf(p)
	// A pinned wish can outlive its chunk; it is then hidden in the pinned list only.
	if id >= 1 && (id-1)/EmaChunkSize < p.emaFirst {
		for j := range pinned {
			if pinned[j].id == id {
				pinned[j].hidden = !pinned[j].hidden
				setPinned(p, pinned)
				chain.Emit("EmaHidden", "page", p.owner.String(), "id", i64(int64(id)), "hidden", boolStr(pinned[j].hidden))
				return
			}
		}
	}
	entries, i := findEma(p, id)
	entries[i].hidden = !entries[i].hidden
	for j := range pinned {
		if pinned[j].id == id {
			pinned[j].hidden = entries[i].hidden
			setPinned(p, pinned)
		}
	}
	setChunk(p, (id-1)/EmaChunkSize, entries)
	chain.Emit("EmaHidden", "page", p.owner.String(), "id", i64(int64(id)), "hidden", boolStr(entries[i].hidden))
}
