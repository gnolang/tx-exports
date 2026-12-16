package mintquest

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

var (
	pkgPath string // e.g. "gno.land/r/nym-scottof001/mintquest/v0"
	webPath string // gnoweb path, e.g. "/r/nym-scottof001/mintquest/v0"
)

func init() {
	pkgPath = unsafe.CurrentRealm().PkgPath()
	webPath = strings.TrimPrefix(pkgPath, "gno.land")
}

func Render(path string) string {
	router := mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("{symbol}", renderLaunch)
	router.HandleFunc("{symbol}/play/{address}", renderPlay)
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	var sb strings.Builder
	sb.WriteString("# MintQuest\n\n")
	sb.WriteString("**Fair launches you have to play for.** Every token here is minted only by solving a sliding-tile puzzle that the realm generates and verifies on-chain. No owner, no admin mint, no presale beyond a capped creator share.\n\n")
	sb.WriteString("> [!NOTE] Proof of play, not proof of personhood\n")
	sb.WriteString("> Each mint costs a real solve, a wallet transaction and a cooldown, and every address has a cap. That makes farming slow and visible; it does not make it impossible.\n\n")

	sb.WriteString("## Launches (" + strconv.Itoa(len(order)) + ")\n\n")
	if len(order) == 0 {
		sb.WriteString("No tokens yet. Be the first to launch one below.\n\n")
	} else {
		sb.WriteString("| Token | Minted | Miners | Solves | Puzzle |\n|:--|:--|--:|--:|:--|\n")
		for i := len(order) - 1; i >= 0 && i >= len(order)-50; i-- {
			l := mustGet(order[i])
			sb.WriteString("| [" + sanitize.TableCell(l.name) + " ($" + l.symbol + ")](" + webPath + ":" + l.symbol + ") | ")
			sb.WriteString(progressBar(l.token.TotalSupply(), l.maxSupply, 10) + " " + percent(l.token.TotalSupply(), l.maxSupply) + " | ")
			sb.WriteString(strconv.Itoa(l.miners.Size()) + " | " + strconv.FormatInt(l.solves, 10) + " | ")
			sb.WriteString(strconv.Itoa(l.size) + "x" + strconv.Itoa(l.size) + ", depth " + strconv.Itoa(l.depth) + " |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Launch a token\n\n")
	sb.WriteString("Amounts are whole tokens (" + strconv.Itoa(Decimals) + " decimals). Once launched, parameters cannot change.\n\n")
	sb.WriteString("<gno-form exec=\"Launch\">\n")
	sb.WriteString("<gno-input name=\"name\" placeholder=\"Name, e.g. Tavern Coin\" required=\"true\" />\n")
	sb.WriteString("<gno-input name=\"symbol\" placeholder=\"Symbol, e.g. TAVERN\" required=\"true\" />\n")
	sb.WriteString("<gno-input name=\"maxSupply\" type=\"number\" value=\"1000000\" placeholder=\"Max supply\" />\n")
	sb.WriteString("<gno-input name=\"rewardPerSolve\" type=\"number\" value=\"100\" placeholder=\"Reward per solve\" />\n")
	sb.WriteString("<gno-input name=\"creatorShareBps\" type=\"number\" value=\"0\" placeholder=\"Creator share in basis points (max 1000 = 10%)\" />\n")
	sb.WriteString("<gno-input name=\"puzzleSize\" type=\"number\" value=\"3\" placeholder=\"Puzzle size (3 or 4)\" />\n")
	sb.WriteString("<gno-input name=\"puzzleDepth\" type=\"number\" value=\"20\" placeholder=\"Scramble depth (5 to 60)\" />\n")
	sb.WriteString("<gno-input name=\"cooldownBlocks\" type=\"number\" value=\"10\" placeholder=\"Cooldown in blocks between solves\" />\n")
	sb.WriteString("<gno-input name=\"maxPerAddress\" type=\"number\" value=\"10000\" placeholder=\"Max tokens per address (0 = no cap)\" />\n")
	sb.WriteString("<gno-input name=\"startDelayBlocks\" type=\"number\" value=\"0\" placeholder=\"Blocks before minting opens\" />\n")
	sb.WriteString("</gno-form>\n")
	res.Write(sb.String())
}

func renderLaunch(res *mux.ResponseWriter, req *mux.Request) {
	l := lookup(req.GetVar("symbol"))
	if l == nil {
		res.Write("# Not found\n\nNo launch with this symbol. [Back to MintQuest](" + webPath + ")\n")
		return
	}
	minted := l.token.TotalSupply()
	height := runtime.ChainHeight()

	var sb strings.Builder
	sb.WriteString("# " + sanitize.InlineText(l.name) + " ($" + l.symbol + ")\n\n")
	sb.WriteString(progressBar(minted, l.maxSupply, 24) + " **" + percent(minted, l.maxSupply) + "** minted\n\n")
	switch {
	case minted >= l.maxSupply:
		sb.WriteString("> [!SUCCESS] Fully minted\n> All " + amount(l.maxSupply) + " $" + l.symbol + " have been mined.\n\n")
	case height < l.startAt:
		sb.WriteString("> [!INFO] Opens soon\n> Minting opens at block " + strconv.FormatInt(l.startAt, 10) + " (now " + strconv.FormatInt(height, 10) + ").\n\n")
	default:
		sb.WriteString("> [!TIP] Minting is live\n> Solve the puzzle to mint " + amount(l.reward) + " $" + l.symbol + ". Open `" + webPath + ":" + l.symbol + "/play/<your address>` to play here, or use the MintQuest app.\n\n")
	}

	sb.WriteString("| | |\n|:--|:--|\n")
	sb.WriteString("| Minted | " + amount(minted) + " / " + amount(l.maxSupply) + " |\n")
	sb.WriteString("| Reward per solve | " + amount(l.reward) + " |\n")
	sb.WriteString("| Creator share | " + amount(l.creatorShare) + " |\n")
	if l.maxPerAddr > 0 {
		sb.WriteString("| Cap per address | " + amount(l.maxPerAddr) + " |\n")
	} else {
		sb.WriteString("| Cap per address | none |\n")
	}
	sb.WriteString("| Cooldown | " + strconv.FormatInt(l.cooldown, 10) + " blocks |\n")
	sb.WriteString("| Puzzle | " + strconv.Itoa(l.size) + "x" + strconv.Itoa(l.size) + ", scramble depth " + strconv.Itoa(l.depth) + " |\n")
	sb.WriteString("| Miners / solves | " + strconv.Itoa(l.miners.Size()) + " / " + strconv.FormatInt(l.solves, 10) + " |\n")
	sb.WriteString("| Creator | " + l.creator.String() + " |\n")
	sb.WriteString("| GRC20 registry key | `" + pkgPath + "." + l.symbol + "` |\n\n")

	sb.WriteString("## Leaderboard\n\n")
	if len(l.leaderboard) == 0 {
		sb.WriteString("Nobody has solved a puzzle yet.\n\n")
	} else {
		sb.WriteString("| # | Miner | Minted | Solves | Best moves |\n|--:|:--|--:|--:|--:|\n")
		for i, m := range l.leaderboard {
			sb.WriteString("| " + strconv.Itoa(i+1) + " | " + m.addr.String() + " | " + amount(m.minted) + " | " + strconv.FormatInt(m.solves, 10) + " | " + strconv.Itoa(m.bestMoves) + " |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Recent solves\n\n")
	if len(l.recent) == 0 {
		sb.WriteString("None yet.\n")
	} else {
		for _, r := range l.recent {
			sb.WriteString("- block " + strconv.FormatInt(r.height, 10) + ": " + r.addr.String() + " mined " + amount(r.amount) + " in " + strconv.Itoa(r.moves) + " moves\n")
		}
	}
	sb.WriteString("\n[Back to all launches](" + webPath + ")\n")
	res.Write(sb.String())
}

func renderPlay(res *mux.ResponseWriter, req *mux.Request) {
	l := lookup(req.GetVar("symbol"))
	if l == nil {
		res.Write("# Not found\n")
		return
	}
	addr := address(req.GetVar("address"))
	if !addr.IsValid() {
		res.Write("# Invalid address\n\nUse `" + webPath + ":" + l.symbol + "/play/<your g1 address>`.\n")
		return
	}
	c := Challenge(l.symbol, addr)
	var solves int64
	if m := l.getMiner(addr); m != nil {
		solves = m.solves
	}

	var sb strings.Builder
	sb.WriteString("# Play $" + l.symbol + "\n\n")
	sb.WriteString("Puzzle for " + addr.String() + ", epoch " + strconv.FormatInt(c.Epoch, 10) + ". Valid until block " + strconv.FormatInt(c.ExpiresAt, 10) + " (now " + strconv.FormatInt(c.Height, 10) + ").\n\n")
	sb.WriteString(l.board(addr, solves, c.Epoch).Markdown())
	sb.WriteString("\nGoal: tiles in order 1, 2, 3... with the empty cell (·) bottom right. Moves are the direction the **empty cell** moves: `U` `D` `L` `R`. Example: `ULDR`.\n\n")
	if !c.CanSolve {
		sb.WriteString("> [!WARNING] You cannot mint right now\n> " + c.Reason + ".\n\n")
	}
	sb.WriteString("<gno-form exec=\"Solve\">\n")
	sb.WriteString("<gno-input name=\"symbol\" value=\"" + l.symbol + "\" readonly=\"true\" placeholder=\"Token\" />\n")
	sb.WriteString("<gno-input name=\"epoch\" type=\"number\" value=\"" + strconv.FormatInt(c.Epoch, 10) + "\" readonly=\"true\" placeholder=\"Epoch\" />\n")
	sb.WriteString("<gno-input name=\"moves\" placeholder=\"Your moves, e.g. ULDR\" required=\"true\" />\n")
	sb.WriteString("</gno-form>\n\n")
	sb.WriteString("Prefer dragging tiles? Use the MintQuest app. [Back to $" + l.symbol + "](" + webPath + ":" + l.symbol + ")\n")
	res.Write(sb.String())
}

func lookup(symbol string) *launch {
	v := launches.Get(symbol)
	if v == nil {
		return nil
	}
	return v.(*launch)
}

// basisPoints returns n/total in 1/10000ths, clamped to [0, 10000]. Supplies
// reach 1e18 base units, so n*10000 would overflow int64; for large values
// divide total first instead.
func basisPoints(n, total int64) int64 {
	if total <= 0 || n <= 0 {
		return 0
	}
	var bp int64
	if n > math.MaxInt64/10_000 {
		bp = n / (total / 10_000)
	} else {
		bp = n * 10_000 / total
	}
	if bp > 10_000 {
		bp = 10_000
	}
	return bp
}

func progressBar(n, total int64, width int) string {
	filled := int(basisPoints(n, total) * int64(width) / 10_000)
	return "`" + strings.Repeat("█", filled) + strings.Repeat("░", width-filled) + "`"
}

func percent(n, total int64) string {
	bp := basisPoints(n, total)
	return strconv.FormatInt(bp/100, 10) + "." + pad2(bp%100) + "%"
}

func pad2(v int64) string {
	if v < 10 {
		return "0" + strconv.FormatInt(v, 10)
	}
	return strconv.FormatInt(v, 10)
}

// amount formats base units as whole tokens with up to 6 decimals and
// thousands separators, e.g. 1234500000 -> "1,234.5".
func amount(base int64) string {
	whole := base / unit
	frac := base % unit
	s := groupThousands(strconv.FormatInt(whole, 10))
	if frac == 0 {
		return s
	}
	f := strconv.FormatInt(frac+unit, 10)[1:] // zero padded to 6 digits
	f = strings.TrimRight(f, "0")
	return s + "." + f
}

func groupThousands(s string) string {
	if len(s) <= 3 {
		return s
	}
	var sb strings.Builder
	pre := len(s) % 3
	if pre > 0 {
		sb.WriteString(s[:pre])
	}
	for i := pre; i < len(s); i += 3 {
		if sb.Len() > 0 {
			sb.WriteString(",")
		}
		sb.WriteString(s[i : i+3])
	}
	return sb.String()
}
