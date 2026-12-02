// Tavern Board — a message board with GNOT tips, on Gno.land.
//
// Anyone can pin a message on the board. Anyone can tip GNOT to a post they
// like; the most-tipped posts rise to the top of the leaderboard.
//
// Design decisions (anti-rug, by design):
//   - Tips are read from the coins sent with the call (origSend), never from
//     an argument — the amount cannot be faked.
//   - Tipped funds stay in the realm. There is NO withdraw function: the
//     realm owner cannot take tips out unilaterally.
//   - Post text is validated (1–280 runes, no control characters) and
//     Markdown-escaped on render, so user text cannot inject links, images,
//     or page chrome into the board.
package tavern

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"

	"gno.land/p/nym-ukkas001/tavernkit"
)

// Post is one message pinned on the tavern board.
type BoardPost struct {
	ID       int
	Author   address
	Text     string
	Height   int64 // block height at posting time
	TotalTip int64 // ugnot tipped to this post
	TipCount int   // number of tips received
}

var (
	posts    map[int]BoardPost
	order    []int // post IDs in creation order
	nextID   int
	tipTotal int64 // total ugnot ever tipped
)

// ensureState lazily initialises realm state. It keeps the realm working in
// every context (tests, gnodev, chain) without depending on init() order.
func ensureState() {
	if posts == nil {
		posts = make(map[int]BoardPost)
	}
	if order == nil {
		order = []int{}
	}
}

// postInternal validates and stores a post. It is the testable core of Post.
func postInternal(text string, author address) (int, error) {
	if err := tavernkit.ValidatePost(text); err != nil {
		return 0, err
	}
	ensureState()
	id := nextID
	nextID++
	posts[id] = BoardPost{
		ID:       id,
		Author:   author,
		Text:     text,
		Height:   runtime.ChainHeight(),
		TotalTip: 0,
		TipCount: 0,
	}
	order = append(order, id)
	return id, nil
}

// Post pins a new message on the board. Returns the post id.
func Post(cur realm, text string) int {
	id, err := postInternal(text, unsafe.OriginCaller())
	if err != nil {
		panic(err.Error())
	}
	return id
}

// tipInternal applies a tip of amount ugnot from tipper to postID.
func tipInternal(postID int, amount int64, tipper address) error {
	ensureState()
	p, ok := posts[postID]
	if !ok {
		return errors.New("post not found")
	}
	if amount < tavernkit.MinTip() {
		return errors.New("tip below minimum 1 GNOT")
	}
	p.TotalTip += amount
	p.TipCount++
	posts[postID] = p
	tipTotal += amount
	return nil
}

// Tip sends a tip to a post. The amount comes from the coins sent with the
// call (origSend), never from an argument.
func Tip(cur realm, postID int) {
	if err := tipInternal(postID, sentUGNot(), unsafe.OriginCaller()); err != nil {
		panic(err.Error())
	}
}

// sentUGNot sums the ugnot sent with the current call.
func sentUGNot() int64 {
	var total int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom == "ugnot" {
			total += c.Amount
		}
	}
	return total
}

// GetPost returns a post by id.
func GetPost(id int) (BoardPost, bool) {
	ensureState()
	p, ok := posts[id]
	return p, ok
}

// PostCount returns how many posts exist.
func PostCount() int {
	ensureState()
	return len(order)
}

// TotalTipped returns the total ugnot ever tipped on the board.
func TotalTipped() int64 {
	ensureState()
	return tipTotal
}

// ListPosts returns posts in creation order. n <= 0 returns all posts.
func ListPosts(n int) []BoardPost {
	ensureState()
	total := len(order)
	if n <= 0 || n > total {
		n = total
	}
	out := make([]BoardPost, 0, n)
	for i := 0; i < n; i++ {
		out = append(out, posts[order[i]])
	}
	return out
}

// TopPosts returns posts sorted by total tip (highest first). Ties are
// broken by lower post id (earlier post first). n <= 0 returns all posts.
func TopPosts(n int) []BoardPost {
	ensureState()
	ids := make([]int, len(order))
	copy(ids, order)
	for i := 0; i < len(ids); i++ {
		best := i
		for j := i + 1; j < len(ids); j++ {
			if posts[ids[j]].TotalTip > posts[ids[best]].TotalTip ||
				(posts[ids[j]].TotalTip == posts[ids[best]].TotalTip && ids[j] < ids[best]) {
				best = j
			}
		}
		ids[i], ids[best] = ids[best], ids[i]
	}
	if n <= 0 || n > len(ids) {
		n = len(ids)
	}
	out := make([]BoardPost, 0, n)
	for i := 0; i < n; i++ {
		out = append(out, posts[ids[i]])
	}
	return out
}

// Render renders the board as Markdown. "" is the whole board,
// "post/<id>" is a single post page.
func Render(path string) string {
	ensureState()
	if len(path) > 5 && path[:5] == "post/" {
		id, err := strconv.Atoi(path[5:])
		if err != nil {
			return "# Tavern Board\n\nUnknown post."
		}
		return renderPost(id)
	}
	return renderBoard()
}

func renderBoard() string {
	out := "# 🍺 Tavern Board\n\n"
	out += "Pin a message on the board. Tip GNOT to the posts you like — the most-tipped posts rise to the top.\n\n"
	out += "Posts: " + strconv.Itoa(len(order)) + " · Total tipped: " + formatGNOT(tipTotal) + " GNOT\n\n"
	top := TopPosts(5)
	if len(top) > 0 {
		out += "## 🏆 Top posts\n\n"
		for i, p := range top {
			out += strconv.Itoa(i+1) + ". #" + strconv.Itoa(p.ID) + " — " + tavernkit.EscapeMD(p.Text) + " (" + formatGNOT(p.TotalTip) + " GNOT, " + strconv.Itoa(p.TipCount) + " " + tipWord(p.TipCount) + ")\n"
		}
		out += "\n"
	}
	out += "## 📜 Board\n\n"
	if len(order) == 0 {
		out += "No messages yet — be the first to post!\n"
		return out
	}
	for _, p := range ListPosts(0) {
		out += "- #" + strconv.Itoa(p.ID) + " — " + tavernkit.EscapeMD(p.Text) + " — by " + string(p.Author) + " — " + formatGNOT(p.TotalTip) + " GNOT (" + strconv.Itoa(p.TipCount) + " " + tipWord(p.TipCount) + ")\n"
	}
	return out
}

func renderPost(id int) string {
	p, ok := posts[id]
	if !ok {
		return "# Tavern Board\n\nPost not found."
	}
	out := "# Post #" + strconv.Itoa(p.ID) + "\n\n"
	out += tavernkit.EscapeMD(p.Text) + "\n\n"
	out += "By " + string(p.Author) + " · " + formatGNOT(p.TotalTip) + " GNOT tipped (" + strconv.Itoa(p.TipCount) + " " + tipWord(p.TipCount) + ")\n"
	return out
}

// tipWord returns "tip" for exactly 1, "tips" otherwise.
func tipWord(n int) string {
	if n == 1 {
		return "tip"
	}
	return "tips"
}

// formatGNOT renders an ugnot amount as GNOT (1 GNOT = 1,000,000 ugnot),
// trimming trailing zeros: 3500000 -> "3.5", 1000000 -> "1", 0 -> "0".
func formatGNOT(amount int64) string {
	whole := amount / 1000000
	frac := amount % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr
}
