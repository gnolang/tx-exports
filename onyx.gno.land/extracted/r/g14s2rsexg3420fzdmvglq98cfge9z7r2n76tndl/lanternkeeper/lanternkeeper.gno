// Package lanternkeeper is Lantern Keeper （守灯人）, a daily on-chain
// lantern-lighting game.
//
// Every epoch (a fixed span of blocks, roughly a day) the realm derives a
// fresh 5x5 lantern board from a deterministic seed: sha256 of the epoch
// number. The board is the same for every player, but each player lights
// their own copy of it, choosing up to MovesPerEpoch cells. A cell hides
// one of four lantern kinds:
//
//	golden 🌟  10 points   (rare)
//	red    🏮   3 points
//	plain  🕯️   1 point
//	dark   🌑   0 points, and it breaks your combo
//
// Lighting a scoring cell next to your previous pick grows a combo
// multiplier, so routing matters: a well-planned path across the board
// beats random tapping. Playing on consecutive epochs builds a streak,
// which pays a small bonus on the first move of each epoch.
//
// Anti-spam: one board per address per epoch, a hard move cap, and a
// minimum block gap between moves, so a script cannot brute-force the
// board inside a single block.
package lanternkeeper

import (
	"crypto/sha256"
	"strconv"
	"strings"

	"chain"
	"chain/runtime"
)

const (
	// BoardSize is the side length of the square lantern board.
	BoardSize = 5
	// Cells is the total number of lanterns on the board.
	Cells = BoardSize * BoardSize
	// MovesPerEpoch caps how many lanterns one address may light per epoch.
	MovesPerEpoch = 8
	// EpochBlocks is the length of one epoch in blocks. At roughly
	// 5 seconds per block on the Onyx testnet this is about 14 hours,
	// close enough to a day while still rolling over during a demo.
	EpochBlocks = 10000
	// MinMoveGap is the minimum number of blocks between two moves by
	// the same address.
	MinMoveGap = 2
	// MaxStreakBonus caps the streak bonus paid on an epoch's first move.
	MaxStreakBonus = 10
	// LeaderboardSize is how many players Render lists.
	LeaderboardSize = 10
)

// Lantern kinds hidden under board cells.
const (
	KindDark = iota
	KindPlain
	KindRed
	KindGolden
)

// kindPoints is the base score of each lantern kind, indexed by kind.
var kindPoints = [4]int{0, 1, 3, 10}

// kindEmoji is the Render glyph of each lantern kind, indexed by kind.
var kindEmoji = [4]string{"🌑", "🕯️", "🏮", "🌟"}

// Player is the persistent record of one keeper.
type Player struct {
	Addr        address
	TotalScore  int   // all-time score
	EpochScore  int   // score in LastEpoch
	LastEpoch   int64 // epoch of the most recent move, -1 if never played
	Streak      int   // consecutive epochs played, ending at LastEpoch
	BestStreak  int
	MovesUsed   int    // moves made in LastEpoch
	LitMask     uint32 // bitmask of cells lit in LastEpoch
	LastCell    int    // most recent cell lit in LastEpoch, -1 if none
	Combo       int    // current combo multiplier in LastEpoch
	LastMoveBlk int64  // block height of the most recent move
}

var (
	players   = map[address]*Player{}
	playerIdx []address // insertion order, for leaderboard scans
	totalLit  int       // lanterns lit by everyone, all time
)

// CurrentEpoch returns the epoch containing the current block.
func CurrentEpoch() int64 {
	return runtime.ChainHeight() / EpochBlocks
}

// BlocksLeftInEpoch returns how many blocks remain in the current epoch.
func BlocksLeftInEpoch() int64 {
	return EpochBlocks - runtime.ChainHeight()%EpochBlocks
}

// cellKind derives the hidden lantern kind of a cell for an epoch from
// the deterministic board seed. It is pure: same epoch and cell always
// give the same kind, for every player.
func cellKind(epoch int64, cell int) int {
	seed := "lanternkeeper:" + strconv.FormatInt(epoch, 10) + ":" + strconv.Itoa(cell)
	sum := sha256.Sum256([]byte(seed))
	roll := int(sum[0]) % 100
	switch {
	case roll < 8:
		return KindGolden
	case roll < 38:
		return KindRed
	case roll < 85:
		return KindPlain
	default:
		return KindDark
	}
}

// BoardSeed returns the public seed hash of an epoch's board, so anyone
// can verify after the fact that the board was fixed in advance.
func BoardSeed(epoch int64) string {
	sum := sha256.Sum256([]byte("lanternkeeper-board:" + strconv.FormatInt(epoch, 10)))
	return hexEncode(sum[:8])
}

func hexEncode(b []byte) string {
	const digits = "0123456789abcdef"
	var sb strings.Builder
	for _, c := range b {
		sb.WriteByte(digits[c>>4])
		sb.WriteByte(digits[c&0xf])
	}
	return sb.String()
}

func adjacent(a, b int) bool {
	ax, ay := a%BoardSize, a/BoardSize
	bx, by := b%BoardSize, b/BoardSize
	dx := ax - bx
	if dx < 0 {
		dx = -dx
	}
	dy := ay - by
	if dy < 0 {
		dy = -dy
	}
	return dx+dy == 1
}

func getOrCreatePlayer(addr address) *Player {
	if p, ok := players[addr]; ok {
		return p
	}
	p := &Player{Addr: addr, LastEpoch: -1, LastCell: -1}
	players[addr] = p
	playerIdx = append(playerIdx, addr)
	return p
}

// Light lights one lantern on the current epoch's board for the caller
// and returns the points scored by this move (including any streak
// bonus on the epoch's first move).
//
// Cells are numbered 0..24, left to right, top to bottom.
func Light(cur realm, cell int) int {
	if !cur.Previous().IsUser() {
		panic("only user accounts can light lanterns")
	}
	return light(cur.Previous().Address(), runtime.ChainHeight(), cell)
}

// light is the game logic behind Light, split out so it can be unit
// tested without a crossing call.
func light(caller address, height int64, cell int) int {
	epoch := height / EpochBlocks

	if cell < 0 || cell >= Cells {
		panic("cell out of range: want 0..24")
	}

	p := getOrCreatePlayer(caller)

	if p.LastMoveBlk != 0 && height-p.LastMoveBlk < MinMoveGap {
		panic("too fast: wait a couple of blocks between moves")
	}

	points := 0

	if p.LastEpoch != epoch {
		// First move of a new epoch: roll the streak, reset the board.
		if p.LastEpoch == epoch-1 {
			p.Streak++
		} else {
			p.Streak = 1
		}
		if p.Streak > p.BestStreak {
			p.BestStreak = p.Streak
		}
		bonus := p.Streak - 1
		if bonus > MaxStreakBonus {
			bonus = MaxStreakBonus
		}
		points += bonus

		p.LastEpoch = epoch
		p.EpochScore = 0
		p.MovesUsed = 0
		p.LitMask = 0
		p.LastCell = -1
		p.Combo = 0
	}

	if p.MovesUsed >= MovesPerEpoch {
		panic("no moves left this epoch: come back next epoch")
	}
	if p.LitMask&(1<<uint(cell)) != 0 {
		panic("that lantern is already lit")
	}

	kind := cellKind(epoch, cell)
	base := kindPoints[kind]
	if base == 0 {
		p.Combo = 0
	} else if p.LastCell >= 0 && adjacent(p.LastCell, cell) {
		p.Combo++
	} else {
		p.Combo = 1
	}
	points += base * p.Combo

	p.LitMask |= 1 << uint(cell)
	p.LastCell = cell
	p.MovesUsed++
	p.LastMoveBlk = height
	p.EpochScore += points
	p.TotalScore += points
	totalLit++

	chain.Emit("LanternLit",
		"player", string(caller),
		"epoch", strconv.FormatInt(epoch, 10),
		"cell", strconv.Itoa(cell),
		"kind", strconv.Itoa(kind),
		"points", strconv.Itoa(points),
		"combo", strconv.Itoa(p.Combo),
	)
	return points
}

// PlayerInfo returns a snapshot of one player's record. The second
// return value is false if the address has never played.
func PlayerInfo(addr address) (totalScore, epochScore, streak, bestStreak, movesUsed int, lastEpoch int64, found bool) {
	p, ok := players[addr]
	if !ok {
		return 0, 0, 0, 0, 0, -1, false
	}
	return p.TotalScore, p.EpochScore, p.Streak, p.BestStreak, p.MovesUsed, p.LastEpoch, true
}

// Stats returns global counters: registered keepers and lanterns lit.
func Stats() (keepers int, lanternsLit int) {
	return len(playerIdx), totalLit
}

// topPlayers returns up to n players sorted by total score, descending.
// Ties break by best streak, then by registration order, so the result
// is deterministic.
func topPlayers(n int) []*Player {
	ranked := make([]*Player, 0, len(playerIdx))
	for _, addr := range playerIdx {
		ranked = append(ranked, players[addr])
	}
	// Insertion sort: player counts here are small and this avoids any
	// dependence on sort stability.
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && ranksAbove(ranked[j], ranked[j-1]); j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	if len(ranked) > n {
		ranked = ranked[:n]
	}
	return ranked
}

func ranksAbove(a, b *Player) bool {
	if a.TotalScore != b.TotalScore {
		return a.TotalScore > b.TotalScore
	}
	return a.BestStreak > b.BestStreak
}

// Render draws the game page.
//
//	Render("")               home: today's board, rules, leaderboard
//	Render("player/<addr>")  one keeper's board and record
func Render(path string) string {
	if strings.HasPrefix(path, "player/") {
		return renderPlayer(address(strings.TrimPrefix(path, "player/")))
	}
	return renderHome()
}

func renderBoard(p *Player, epoch int64) string {
	var sb strings.Builder
	for y := 0; y < BoardSize; y++ {
		for x := 0; x < BoardSize; x++ {
			cell := y*BoardSize + x
			if p != nil && p.LastEpoch == epoch && p.LitMask&(1<<uint(cell)) != 0 {
				sb.WriteString(kindEmoji[cellKind(epoch, cell)])
			} else {
				sb.WriteString("⬛")
			}
		}
		sb.WriteString("  \n")
	}
	return sb.String()
}

func renderHome() string {
	epoch := CurrentEpoch()
	var sb strings.Builder
	sb.WriteString("# 🏮 Lantern Keeper 守灯人\n\n")
	sb.WriteString("A daily lantern-lighting game that lives entirely on-chain. ")
	sb.WriteString("Every epoch a new 5x5 board of river lanterns is derived from a public seed; ")
	sb.WriteString("light up to " + strconv.Itoa(MovesPerEpoch) + " of them, chain adjacent lanterns ")
	sb.WriteString("to grow your combo, and keep your streak alive epoch after epoch.\n\n")

	sb.WriteString("## Epoch " + strconv.FormatInt(epoch, 10) + "\n\n")
	sb.WriteString("Board seed: `" + BoardSeed(epoch) + "` · blocks left in epoch: " +
		strconv.FormatInt(BlocksLeftInEpoch(), 10) + "\n\n")
	sb.WriteString(renderBoard(nil, epoch))
	sb.WriteString("\n⬛ unlit · 🌟 golden (10) · 🏮 red (3) · 🕯️ plain (1) · 🌑 dark (0, breaks combo)\n\n")

	sb.WriteString("## How to play\n\n")
	sb.WriteString("Call `Light(cell)` with a cell number from 0 (top-left) to 24 (bottom-right). ")
	sb.WriteString("Scoring lanterns next to your previous pick multiply: combo x2, x3, ... ")
	sb.WriteString("A dark lantern scores nothing and resets the combo. ")
	sb.WriteString("You get " + strconv.Itoa(MovesPerEpoch) + " moves per epoch, with a short cooldown between moves. ")
	sb.WriteString("Play consecutive epochs to build a streak bonus.\n\n")

	keepers, lit := Stats()
	sb.WriteString("Keepers so far: " + strconv.Itoa(keepers) +
		" · lanterns lit all-time: " + strconv.Itoa(lit) + "\n\n")

	sb.WriteString("## Leaderboard\n\n")
	top := topPlayers(LeaderboardSize)
	if len(top) == 0 {
		sb.WriteString("No keepers yet — be the first to light a lantern.\n")
	} else {
		sb.WriteString("| # | Keeper | Total | This epoch | Streak | Best streak |\n")
		sb.WriteString("|---|--------|-------|------------|--------|-------------|\n")
		for i, p := range top {
			epochScore := 0
			if p.LastEpoch == epoch {
				epochScore = p.EpochScore
			}
			sb.WriteString("| " + strconv.Itoa(i+1) + " | `" + string(p.Addr) + "` | " +
				strconv.Itoa(p.TotalScore) + " | " + strconv.Itoa(epochScore) + " | " +
				strconv.Itoa(p.Streak) + " | " + strconv.Itoa(p.BestStreak) + " |\n")
		}
	}
	sb.WriteString("\nView a keeper's board at `player/<address>`.\n")
	return sb.String()
}

func renderPlayer(addr address) string {
	epoch := CurrentEpoch()
	p, ok := players[addr]
	if !ok {
		return "# 🏮 Lantern Keeper\n\n`" + string(addr) + "` has not lit any lanterns yet.\n"
	}
	var sb strings.Builder
	sb.WriteString("# 🏮 Keeper `" + string(addr) + "`\n\n")
	sb.WriteString("Epoch " + strconv.FormatInt(epoch, 10) + " board:\n\n")
	sb.WriteString(renderBoard(p, epoch))
	epochScore := 0
	moves := 0
	if p.LastEpoch == epoch {
		epochScore = p.EpochScore
		moves = p.MovesUsed
	}
	sb.WriteString("\n- Total score: " + strconv.Itoa(p.TotalScore) + "\n")
	sb.WriteString("- This epoch: " + strconv.Itoa(epochScore) + " points, " +
		strconv.Itoa(moves) + "/" + strconv.Itoa(MovesPerEpoch) + " moves used\n")
	sb.WriteString("- Streak: " + strconv.Itoa(p.Streak) + " (best " + strconv.Itoa(p.BestStreak) + ")\n")
	return sb.String()
}
