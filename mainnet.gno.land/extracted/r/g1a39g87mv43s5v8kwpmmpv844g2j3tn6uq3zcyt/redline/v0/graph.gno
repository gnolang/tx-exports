package redline

import (
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Commit graph as an SVG data-URI image (SPIKES §8: gnoweb's CSP allows
// `img-src data:`). One row per commit, newest first, in seq order (a
// parent always has a lower seq than its children, so seq order is a
// topological order). Lanes are assigned like `git log --graph`: a commit
// takes the leftmost lane that expects it, its first parent inherits the
// lane, a second parent (merge) takes the lane already expecting it or a
// free one. An edge runs down the lane it was reserved in and bends into
// the parent's lane on the last row.
//
// The SVG contains no '#', '%' or '&' of its own (colors are names), and
// user text is escaped by svgText, so markdown.PercentEncodeURL (native,
// via sanitize.ImageURL) is the only encoding pass over the whole image.

const (
	gLaneW = 14
	gRowH  = 20
	gTop   = 12
	gLeft  = 10
	gWidth = 660
)

var laneColors = []string{"crimson", "royalblue", "seagreen", "darkorange", "purple", "teal"}

type gnode struct {
	id      string
	parents []string
	msg     string
	lane    int
}

type gedge struct {
	from int    // child row
	lane int    // lane the edge was reserved in
	to   string // parent id
}

// graphImage renders the newest `rows` commits of r as a markdown image.
// It returns "" for an empty repo, plus the number of commits drawn.
func (r *Repo) graphImage(rows int) (string, int) {
	if r.seq == 0 {
		return "", 0
	}
	n := rows
	if n > r.seq {
		n = r.seq
	}
	nodes := make([]gnode, n)
	rowOf := map[string]int{}
	for i := 0; i < n; i++ {
		c := r.commitAtSeq(r.seq - i)
		nodes[i] = gnode{id: c.ID, parents: c.Parents, msg: c.Msg}
		rowOf[c.ID] = i
	}

	var lanes []string // id each lane is waiting for ("" = free)
	var edges []gedge
	width := 1
	for i := range nodes {
		nd := &nodes[i]
		l := -1
		for j, want := range lanes {
			if want == nd.id {
				if l < 0 {
					l = j
				} else {
					lanes[j] = "" // other children's edges converge here
				}
			}
		}
		if l < 0 {
			l = freeLane(&lanes)
		}
		nd.lane = l
		lanes[l] = ""
		for k, p := range nd.parents {
			pl := l
			if k > 0 {
				pl = -1
				for j, want := range lanes {
					if want == p {
						pl = j
						break
					}
				}
				if pl < 0 {
					pl = freeLane(&lanes)
				}
			}
			lanes[pl] = p
			edges = append(edges, gedge{from: i, lane: pl, to: p})
		}
		if len(lanes) > width {
			width = len(lanes)
		}
		for len(lanes) > 0 && lanes[len(lanes)-1] == "" {
			lanes = lanes[:len(lanes)-1]
		}
	}

	heads := map[string]string{} // raw head id -> " main bob/x"
	for _, name := range sortedKeys(r.refs) {
		if b, _ := r.branch(name); b.Head != "" {
			heads[b.Head] += " " + name
		}
	}

	h := gTop + (n-1)*gRowH + 12
	var sb strings.Builder
	sb.WriteString("<svg xmlns='http://www.w3.org/2000/svg' width='" + itoa(gWidth) + "' height='" + itoa(h) +
		"' font-family='monospace' font-size='11'><rect width='" + itoa(gWidth) + "' height='" + itoa(h) +
		"' fill='white'/><g fill='none' stroke-width='2'>")
	for _, e := range edges {
		lc := nodes[e.from].lane
		pts := []int{gx(lc), gy(e.from)}
		if pr, ok := rowOf[e.to]; ok {
			lp := nodes[pr].lane
			if pr > e.from+1 {
				if e.lane != lc {
					pts = append(pts, gx(e.lane), gy(e.from+1))
				}
				pts = append(pts, gx(e.lane), gy(pr-1))
			}
			pts = append(pts, gx(lp), gy(pr))
		} else { // parent is older than the window: run off the bottom
			if e.lane != lc {
				pts = append(pts, gx(e.lane), gy(e.from)+gRowH/2)
			}
			pts = append(pts, gx(e.lane), h)
		}
		sb.WriteString("<path d='M")
		for k := 0; k < len(pts); k += 2 {
			if k > 0 {
				sb.WriteString("L")
			}
			sb.WriteString(itoa(pts[k]) + "," + itoa(pts[k+1]))
		}
		sb.WriteString("' stroke='" + laneColors[e.lane%len(laneColors)] + "'/>")
	}
	sb.WriteString("</g>")
	tx := gLeft + width*gLaneW
	for i, nd := range nodes {
		color := laneColors[nd.lane%len(laneColors)]
		rad := "4"
		if len(nd.parents) > 1 {
			rad = "6"
		}
		sb.WriteString("<circle cx='" + itoa(gx(nd.lane)) + "' cy='" + itoa(gy(i)) + "' r='" + rad + "' fill='" + color + "'/>")
		sb.WriteString("<text x='" + itoa(tx) + "' y='" + itoa(gy(i)+4) + "'>" + hexID(nd.id)[:8] + " " +
			svgText(clip(nd.msg, 48)))
		if hs := heads[nd.id]; hs != "" {
			sb.WriteString("<tspan fill='" + color + "' font-weight='bold'>" + svgText(hs) + "</tspan>")
		}
		sb.WriteString("</text>")
	}
	sb.WriteString("</svg>")
	return "![commit graph](" + sanitize.ImageURL("data:image/svg+xml;utf8,"+sb.String()) + ")", n
}

func gx(lane int) int { return gLeft + lane*gLaneW }
func gy(row int) int  { return gTop + row*gRowH }

// freeLane returns the first free lane, growing lanes if none is free.
func freeLane(lanes *[]string) int {
	for j, want := range *lanes {
		if want == "" {
			return j
		}
	}
	*lanes = append(*lanes, "")
	return len(*lanes) - 1
}

// svgText XML-escapes user text for an SVG text node that will sit in a
// data: URL: '&' '<' '>' become entities whose '&' is pre-encoded as %26,
// and '%' / '#' are pre-encoded so the URL keeps them literally.
func svgText(s string) string {
	var b []byte
	for i := 0; i < len(s); i++ {
		switch c := s[i]; c {
		case '&':
			b = append(b, "%26amp;"...)
		case '<':
			b = append(b, "%26lt;"...)
		case '>':
			b = append(b, "%26gt;"...)
		case '%':
			b = append(b, "%25"...)
		case '#':
			b = append(b, "%23"...)
		default:
			b = append(b, c)
		}
	}
	return string(b)
}

// clip shortens s to at most n bytes without splitting a UTF-8 sequence.
func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && s[n]&0xC0 == 0x80 {
		n--
	}
	return s[:n] + "…"
}
