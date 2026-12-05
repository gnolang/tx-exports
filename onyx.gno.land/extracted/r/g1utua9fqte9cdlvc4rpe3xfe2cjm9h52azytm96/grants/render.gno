package grants

import (
	"strconv"
	"strings"

	"gno.land/p/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/qf"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const self = "/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/grants"

func gnot(u uint64) string {
	s := strconv.FormatUint(u/1_000_000, 10)
	frac := u % 1_000_000
	if frac == 0 {
		return s + " GNOT"
	}
	f := strconv.FormatUint(frac, 10)
	for len(f) < 6 {
		f = "0" + f
	}
	return s + "." + strings.TrimRight(f, "0") + " GNOT"
}

// Render serves "" (list of rounds) and "round/<id>".
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if path == "" || path == "/" {
		out := "# Community grants\n\nA small realm that uses the [Versura](/r/g1utua9fqte9cdlvc4rpe3xfe2cjm9h52azytm96/versura/v1) quadratic-funding engine (`p/.../versura/qf`) for its matching, with its own rounds and funds.\n\n"
		if rounds.Size() == 0 {
			return out + "No rounds yet.\n"
		}
		out += "| Round | Status | Pool | Projects |\n|---|---|---|---|\n"
		rounds.ReverseIterate("", "", func(_ string, v any) bool {
			r := v.(*Round)
			out += "| [" + sanitize.TableCell(r.Title) + "](" + self + ":round/" + strconv.Itoa(r.ID) + ") | " + r.Status.String() + " | " + gnot(r.Pool) + " | " + strconv.Itoa(r.Projects.Size()) + " |\n"
			return false
		})
		return out
	}
	if parts[0] == "round" && len(parts) == 2 {
		id, err := strconv.Atoi(parts[1])
		if err != nil || rounds.Get(key(id)) == nil {
			return "# Not found\n\n[All rounds](" + self + ")\n"
		}
		return renderRound(getRound(id))
	}
	return "# Not found\n\n[All rounds](" + self + ")\n"
}

func renderRound(r *Round) string {
	out := "# " + sanitize.InlineText(r.Title) + "\n\nStatus: **" + r.Status.String() + "** · Pool: **" + gnot(r.Pool) + "** · Ends at block " + strconv.FormatInt(r.EndHeight, 10) + "\n\n"
	ps := r.projectList()
	var est []uint64
	head := "| Project | Backers | Backed | Match |\n|---|---|---|---|\n"
	if r.Status == Open {
		est, _ = qf.Allocate(r.Pool, r.excesses(), 0)
		head = "| Project | Backers | Backed | Estimated match |\n|---|---|---|---|\n"
	}
	out += head
	for i, p := range ps {
		m := p.Match
		if est != nil {
			m = est[i]
		}
		out += "| " + sanitize.TableCell(p.Title) + " | " + strconv.Itoa(p.Backers.Size()) + " | " + gnot(p.Donations) + " | " + gnot(m) + " |\n"
	}
	if r.Status == Settled {
		out += "\nRefund to sponsor (unallocated pool and rounding dust): **" + gnot(r.Refund) + "**\n"
	}
	return out + "\n[All rounds](" + self + ")\n"
}
