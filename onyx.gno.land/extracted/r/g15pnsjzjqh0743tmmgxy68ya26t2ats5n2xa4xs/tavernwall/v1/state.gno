package tavernwall

import (
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g15pnsjzjqh0743tmmgxy68ya26t2ats5n2xa4xs/pixelsvg/v1"
)

// --- Player -----------------------------------------------------------------

// Player is a wall participant, keyed by address. A "brush" realm that paints
// via a cross-call is also a Player (IsBrush = true), with its pixels
// attributed to the brush realm's own address.
type Player struct {
	ID      uint32 // index into the players slice; 0 is "unowned"
	Addr    address
	Name    string
	IsBrush bool
	GuildID uint32 // 0 = no guild (guilds arrive in a later phase)

	// profile / cosmetics
	Title          string
	Frame          uint32
	Badges         []uint32
	AccentUnlocked bool   // "accent colors" perk: lets the player set an accent
	Accent         uint32 // accent color index into the 24-color pixelsvg palette
	TitleUnlocked  bool   // "custom title" perk
	FrameUnlocked  bool   // "frames" perk
	BadgeSlots     int    // extra badge slots unlocked via perk
	LastColor      uint32 // last color painted; used as the Bomb color

	// economy
	Points        int64
	Charges       int
	MaxCharges    int
	RefillSeconds int64
	LastRefill    int64 // block-time seconds at last charge computation
	BagLevel      int
	RefillLevel   int

	// daily counters (reset when DayKey changes)
	DayKey          int64
	DayPoints       int
	DayPixels       int
	DayToolUsed     bool
	DayStencilMatch int
	QuestClaimed    [3]bool
	LastSnapDay     int64
	LastRecharge    int64 // block-time seconds of last Recharge use

	// invites
	InvitesAwarded int    // invite bonuses claimed in InvitesSeason
	InvitesSeason  int    // the season InvitesAwarded counts for (rolled lazily)
	InvitedBy      uint32 // the inviter's player id (0 = none)
	InviteClaimed  bool   // the inviter has already claimed this player's invite bonus

	// invite-qualification tracking (direct paints only, not tool paints)
	DirectPaints int64
	PaintDayKey  int64 // day index of this player's most recent direct paint
	PaintDays    int   // count of distinct days this player made a direct paint

	// lifetime stats
	PixelsPainted int64
	JoinedSeason  int

	// standing is season-scoped and rolled lazily (see rollPlayerSeason): when
	// the player next acts in a new season, the previous season's standing is
	// frozen as a claimable survival reward and the counter resets. This keeps
	// EndSeason O(1) — no loop over all players.
	PixelsStanding    int64 // standing accrued in StandingSeason
	StandingSeason    int   // the season PixelsStanding belongs to
	ClaimableStanding int64 // frozen standing from the last ended season
	ClaimableSeason   int   // the season ClaimableStanding is for (0 = none)
}

// --- Chunk ------------------------------------------------------------------

// Chunk is one 16x16 region of the wall packed into a single fixed 2,176-byte
// slice so gno stores the entire chunk as one binary blob (no wrapper struct or
// extra slice objects):
//
//	[0 .. 127]      128 bytes: packed 4-bit colors (MSB-first, same layout as pixelsvg.Buffer)
//	[128 .. 1151]  1024 bytes: 256 x little-endian uint32 owner player id (0 = unowned)
//	[1152 .. 2175] 1024 bytes: 256 x little-endian uint32 paint sequence
//
// Allocated lazily on first paint; never shrunk or freed.
const (
	chunkColorBytes = 128
	chunkOwnerOff   = chunkColorBytes        // 128
	chunkSeqOff     = chunkOwnerOff + 256*4  // 1152
	chunkTotalBytes = chunkSeqOff + 256*4    // 2176
)

type Chunk []byte

func newChunk() Chunk {
	return make(Chunk, chunkTotalBytes)
}

func (ch Chunk) colorAt(lx, ly int) int {
	li := ly*16 + lx
	b := ch[li>>1]
	if li&1 == 0 {
		return int(b >> 4)
	}
	return int(b & 0x0f)
}

func (ch Chunk) setColor(lx, ly, color int) {
	li := ly*16 + lx
	bi := li >> 1
	if li&1 == 0 {
		ch[bi] = (ch[bi] & 0x0f) | byte(color<<4)
	} else {
		ch[bi] = (ch[bi] & 0xf0) | byte(color&0x0f)
	}
}

func (ch Chunk) hex() string {
	const digits = "0123456789abcdef"
	out := make([]byte, 256)
	for i := 0; i < chunkColorBytes; i++ {
		b := ch[i]
		out[i*2] = digits[b>>4]
		out[i*2+1] = digits[b&0x0f]
	}
	return string(out)
}

func (ch Chunk) colorBuffer() *pixelsvg.Buffer {
	cb, err := pixelsvg.FromHex(16, 16, 4, ch.hex())
	if err != nil {
		return pixelsvg.New(16, 16, 4)
	}
	return cb
}

func (ch Chunk) ownerAt(li int) uint32 {
	o := chunkOwnerOff + li*4
	return uint32(ch[o]) |
		uint32(ch[o+1])<<8 |
		uint32(ch[o+2])<<16 |
		uint32(ch[o+3])<<24
}

func (ch Chunk) setOwner(li int, id uint32) {
	o := chunkOwnerOff + li*4
	ch[o] = byte(id)
	ch[o+1] = byte(id >> 8)
	ch[o+2] = byte(id >> 16)
	ch[o+3] = byte(id >> 24)
}

func (ch Chunk) seqAt(li int) uint32 {
	o := chunkSeqOff + li*4
	return uint32(ch[o]) |
		uint32(ch[o+1])<<8 |
		uint32(ch[o+2])<<16 |
		uint32(ch[o+3])<<24
}

func (ch Chunk) setSeq(li int, s uint32) {
	o := chunkSeqOff + li*4
	ch[o] = byte(s)
	ch[o+1] = byte(s >> 8)
	ch[o+2] = byte(s >> 16)
	ch[o+3] = byte(s >> 24)
}

// --- Season -----------------------------------------------------------------

type Season struct {
	Number    int
	StartTime int64
	EndTime   int64
}

// Guild is a team competing for territory. Minimal here; extended in Phase 5.
type Guild struct {
	ID             uint32
	Name           string
	BannerColor    uint32 // index into the 24-color pixelsvg palette
	Leader         uint32 // player id
	Members        int
	PixelsStanding int64  // standing accrued in StandingSeason
	StandingSeason int    // the season PixelsStanding belongs to (rolled lazily)
	// stencil (Phase 5)
	StencilX, StencilY, StencilW, StencilH int
	StencilHex                             string
	CreatedSeason                          int
}

// SeasonArchive is a compact snapshot stored when a season ends: the full
// packed wall plus the top players and guilds by survival standing.
type SeasonArchive struct {
	Number     int
	StartTime  int64
	EndTime    int64
	WallHex    string
	TopPlayers []archiveRow // by points
	TopGuilds  []archiveRow // by pixels standing
}

type archiveRow struct {
	ID    uint32
	Name  string
	Score int64
}

// cellRec is the tool state of one aligned 4x4 cell (ShieldCellSize):
//
//   - Shield: the cell is shielded while now < ExpiresAt; it cannot be
//     re-shielded until now >= ReshieldAt (30 min after it ends).
//   - Bomb cooldown: no bomb may be CENTERED in the cell while now < BombUntil.
//
// It is a plain value: the stored form is cellBytes fixed-width bytes inside a
// per-chunk []byte (see toolCells), so writes overwrite bytes in place.
type cellRec struct {
	ExpiresAt  int64
	ReshieldAt int64
	BombUntil  int64
	Owner      uint32
}

// cellBytes is the packed size of one cellRec (3 x int64 + uint32, little-endian).
const cellBytes = 28

// --- live feed (fixed-size ring buffer) -------------------------------------

type feedEntry struct {
	Kind   string // "paint", "bomb", "shield", "snap", ...
	X, Y   int
	Color  int
	Player uint32
	Seq    uint32
	Time   int64
}

type feedRing struct {
	buf   []feedEntry
	next  int
	count int
}

func newFeedRing(size int) *feedRing { return &feedRing{buf: make([]feedEntry, size)} }

func (r *feedRing) push(e feedEntry) {
	r.buf[r.next] = e
	r.next = (r.next + 1) % len(r.buf)
	if r.count < len(r.buf) {
		r.count++
	}
}

// recent returns up to n most-recent entries, newest first.
func (r *feedRing) recent(n int) []feedEntry {
	if n > r.count {
		n = r.count
	}
	out := make([]feedEntry, 0, n)
	idx := (r.next - 1 + len(r.buf)) % len(r.buf)
	for i := 0; i < n; i++ {
		out = append(out, r.buf[idx])
		idx = (idx - 1 + len(r.buf)) % len(r.buf)
	}
	return out
}

// --- global state -----------------------------------------------------------

var (
	// admin is the deployer, captured at package init. Used by the between-
	// seasons admin functions in a later phase.
	admin = unsafe.OriginCaller()

	settings = defaultSettings()

	// players[0] is a nil sentinel so that owner id 0 means "unowned".
	players    = []*Player{nil}
	addrIndex  = avl.NewTree() // addr string -> uint32 player id
	nameIndex  = avl.NewTree() // lowercased name -> uint32 player id

	chunks [64]Chunk

	// chunkSeason[ci] is the season a chunk currently holds pixels for. A chunk
	// whose season is not the current one is treated as blank by reads and is
	// cleared in place on its first write of the new season (see liveChunk), so
	// the season wall reset is lazy and never happens in one big loop. 0 = the
	// chunk has never been painted.
	chunkSeason [64]int

	seqCounter uint32 // global paint sequence; also the wall "version"

	season        = Season{Number: 1}
	seasonStarted bool

	archives        = []SeasonArchive{}
	pendingSettings *Settings // applied at the next EndSeason, if set

	feed = newFeedRing(200)

	// toolCells[ci] holds the shield/bomb-cooldown state of the 16 aligned 4x4
	// cells of chunk area ci, as a fixed 16*cellBytes = 448-byte array. It is
	// allocated the first time any tool touches that area (independently of the
	// 23 KB pixel chunk, so shielding blank pixels doesn't allocate a chunk) and
	// then only ever overwritten in place: the whole wall's tool state is bounded
	// at 64 x 448 B, and repeat bombs/shields add ~0 storage bytes.
	toolCells [64][]byte

	// guilds[0] is a nil sentinel so guild id 0 means "no guild". Fully fleshed
	// out in Phase 5; declared here so the standing counters can track guilds.
	guilds         = []*Guild{nil}
	guildNameIndex = avl.NewTree() // lowercased guild name -> uint32 guild id
)

// bumpVersion advances the global sequence so the frontend (which polls
// Version()) refetches after a shared-state change that did not itself paint a
// pixel (e.g. Shield, or the net effect of a Snap).
func bumpVersion() uint32 {
	seqCounter++
	return seqCounter
}

// --- small helpers ----------------------------------------------------------

func nowUnix() int64 { return time.Now().Unix() }

func dayOf(t int64) int64 { return t / (24 * 60 * 60) }

// ensureSeason sets the season window on the first state change, using block
// time (init() cannot rely on a block timestamp). Idempotent.
func ensureSeason(now int64) {
	if seasonStarted {
		return
	}
	season.StartTime = now
	season.EndTime = now + settings.SeasonSeconds
	seasonStarted = true
}

func playerByAddr(addr address) (*Player, bool) {
	v := addrIndex.Get(addr.String())
	if v == nil {
		return nil, false
	}
	id := v.(uint32)
	return players[id], true
}

func mustPlayer(addr address) *Player {
	p, ok := playerByAddr(addr)
	if !ok {
		panic("tavernwall: address is not registered; call Register first")
	}
	return p
}

func nameTaken(lower string) bool { return nameIndex.Has(lower) }

// newPlayer creates, indexes and returns a player with starting economy state.
func newPlayer(addr address, name, lower string, isBrush bool, now int64) *Player {
	id := uint32(len(players))
	p := &Player{
		ID:            id,
		Addr:          addr,
		Name:          name,
		IsBrush:       isBrush,
		Charges:       settings.StartMaxCharges,
		MaxCharges:    settings.StartMaxCharges,
		RefillSeconds: settings.RefillSeconds,
		LastRefill:    now,
		DayKey:         dayOf(now),
		JoinedSeason:   season.Number,
		StandingSeason: season.Number,
		LastColor:      1,  // ink, until the player paints something
		PaintDayKey:    -1, // sentinel: no direct paint yet (distinct-day counter)
	}
	players = append(players, p)
	addrIndex.Set(addr.String(), id)
	nameIndex.Set(lower, id)
	return p
}

// --- wall coordinate helpers ------------------------------------------------

func inWall(x, y int) bool {
	return x >= 0 && x < settings.WallSize && y >= 0 && y < settings.WallSize
}

// chunkIndexOf returns the chunk index (0..63) containing wall pixel (x,y).
func chunkIndexOf(x, y int) int {
	cx := x / settings.ChunkSize
	cy := y / settings.ChunkSize
	return cy*settings.ChunksPerSide + cx
}

// localOf returns the (lx, ly) coordinate of (x,y) within its chunk.
func localOf(x, y int) (int, int) {
	return x % settings.ChunkSize, y % settings.ChunkSize
}

// adjustStanding moves a "pixels standing" delta onto a player and their guild,
// rolling each into the current season first so the counters never mix seasons.
// id 0 (unowned) is a no-op.
func adjustStanding(id uint32, delta int64) {
	if id == 0 {
		return
	}
	p := players[id]
	rollPlayerSeason(p)
	p.PixelsStanding += delta
	if gid := p.GuildID; gid != 0 && int(gid) < len(guilds) && guilds[gid] != nil {
		g := guilds[gid]
		rollGuildSeason(g)
		g.PixelsStanding += delta
	}
}

// rollPlayerSeason brings a player's season-scoped standing up to the current
// season. If the counter belongs to an earlier (now-ended) season, that
// standing is frozen as a claimable survival reward (only the most recent ended
// season is retained) and the live counter resets to 0. Idempotent within a
// season, so it is cheap to call on every action.
func rollPlayerSeason(p *Player) {
	if p.StandingSeason == season.Number {
		return
	}
	if p.PixelsStanding > 0 {
		p.ClaimableStanding = p.PixelsStanding
		p.ClaimableSeason = p.StandingSeason
	}
	p.PixelsStanding = 0
	p.StandingSeason = season.Number
}

// rollGuildSeason resets a guild's standing at the season boundary. The ended
// season's guild totals are read for the archive before any roll happens, so
// nothing is lost.
func rollGuildSeason(g *Guild) {
	if g.StandingSeason == season.Number {
		return
	}
	g.PixelsStanding = 0
	g.StandingSeason = season.Number
}

// standingNow returns a player's standing in the current season without
// mutating (safe for reads): stale counters from an earlier season read as 0.
func standingNow(p *Player) int64 {
	if p.StandingSeason != season.Number {
		return 0
	}
	return p.PixelsStanding
}

// guildStandingNow is the guild analogue of standingNow.
func guildStandingNow(g *Guild) int64 {
	if g.StandingSeason != season.Number {
		return 0
	}
	return g.PixelsStanding
}

// chunkIsCurrent reports whether a chunk holds pixels for the current season.
// Reads treat non-current chunks as blank (the lazy season reset).
func chunkIsCurrent(ci int) bool {
	return chunks[ci] != nil && chunkSeason[ci] == season.Number
}

// liveChunk returns the chunk for (x,y) ready to be written in the current
// season, allocating it on first use and clearing it in place on its first
// write of a new season (lazy season reset — bytes are overwritten, never
// freed, so the storage-deposit refund rule holds).
func liveChunk(x, y int) Chunk {
	ci := chunkIndexOf(x, y)
	if chunks[ci] == nil {
		chunks[ci] = newChunk()
		chunkSeason[ci] = season.Number
		return chunks[ci]
	}
	if chunkSeason[ci] != season.Number {
		clearChunk(chunks[ci])
		chunkSeason[ci] = season.Number
	}
	return chunks[ci]
}

// clearChunk overwrites every pixel of a chunk back to blank. It does NOT touch
// standing counters (those roll per player/guild) and frees no storage.
func clearChunk(ch Chunk) {
	for li := 0; li < 256; li++ {
		if ch.seqAt(li) == 0 && ch.ownerAt(li) == 0 {
			continue
		}
		lx := li % settings.ChunkSize
		ly := li / settings.ChunkSize
		ch.setColor(lx, ly, 0)
		ch.setOwner(li, 0)
		ch.setSeq(li, 0)
	}
}

// --- shield helpers ---------------------------------------------------------

func coordKey(a, b int) string { return itoa(a) + ":" + itoa(b) }

// shieldCellOf returns the aligned 4x4 cell (cellX, cellY) containing (x,y).
func shieldCellOf(x, y int) (int, int) {
	return x / settings.ShieldCellSize, y / settings.ShieldCellSize
}

// toolCellSlot returns the chunk-area index and byte offset of aligned cell
// (cellX, cellY) inside toolCells.
func toolCellSlot(cellX, cellY int) (int, int) {
	perChunk := settings.ChunkSize / settings.ShieldCellSize // 4 cells per chunk side
	ci := (cellY/perChunk)*settings.ChunksPerSide + cellX/perChunk
	slot := (cellY%perChunk)*perChunk + cellX%perChunk
	return ci, slot * cellBytes
}

// getCell returns the cell's state, and false if no tool has touched its chunk
// area yet (equivalent to an all-zero record).
func getCell(cellX, cellY int) (cellRec, bool) {
	ci, off := toolCellSlot(cellX, cellY)
	buf := toolCells[ci]
	if buf == nil {
		return cellRec{}, false
	}
	return cellRec{
		ExpiresAt:  int64(getU(buf, off, 8)),
		ReshieldAt: int64(getU(buf, off+8, 8)),
		BombUntil:  int64(getU(buf, off+16, 8)),
		Owner:      uint32(getU(buf, off+24, 4)),
	}, true
}

// putCell overwrites the cell's state in place, allocating its chunk area's
// fixed array on first use.
func putCell(cellX, cellY int, c cellRec) {
	ci, off := toolCellSlot(cellX, cellY)
	buf := toolCells[ci]
	if buf == nil {
		perChunk := settings.ChunkSize / settings.ShieldCellSize
		buf = make([]byte, perChunk*perChunk*cellBytes)
		toolCells[ci] = buf
	}
	putU(buf, off, uint64(c.ExpiresAt), 8)
	putU(buf, off+8, uint64(c.ReshieldAt), 8)
	putU(buf, off+16, uint64(c.BombUntil), 8)
	putU(buf, off+24, uint64(c.Owner), 4)
}

func putU(b []byte, off int, v uint64, n int) {
	for i := 0; i < n; i++ {
		b[off+i] = byte(v >> (8 * uint(i)))
	}
}

func getU(b []byte, off int, n int) uint64 {
	var v uint64
	for i := 0; i < n; i++ {
		v |= uint64(b[off+i]) << (8 * uint(i))
	}
	return v
}

// shieldOwnerAt returns (owner id, true) if the pixel's cell is actively
// shielded at time now, else (0, false).
func shieldOwnerAt(x, y int, now int64) (uint32, bool) {
	cx, cy := shieldCellOf(x, y)
	s, ok := getCell(cx, cy)
	if !ok || now >= s.ExpiresAt {
		return 0, false
	}
	return s.Owner, true
}
