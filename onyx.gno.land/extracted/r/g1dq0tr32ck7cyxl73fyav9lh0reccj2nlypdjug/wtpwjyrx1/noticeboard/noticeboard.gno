// Package noticeboard is a Who Goes There sample realm: a board with a notice
// and posts.
package noticeboard

var (
	notice = "welcome"
	posts  []string
)

// Post pins a message to the board.
func Post(cur realm, s string) {
	if len(s) == 0 || len(s) > 140 {
		panic("post must be 1-140 bytes")
	}
	posts = append(posts, s)
}

// SetNotice replaces the notice at the top of the board.
func SetNotice(s string) {
	notice = s
}

func Render(_ string) string {
	out := "# Notice board\n\nnotice: " + notice + "\n"
	for _, p := range posts {
		out += "\n- " + p
	}
	return out + "\n"
}
