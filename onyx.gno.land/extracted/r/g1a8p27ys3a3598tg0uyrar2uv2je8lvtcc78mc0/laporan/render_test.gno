package laporan

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func mustContain(t *testing.T, page, want string) {
	t.Helper()
	if !strings.Contains(page, want) {
		t.Fatalf("page does not contain %q:\n%s", want, page)
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	lineID, id := newReport(cur)
	lid, rid := utoa(lineID), utoa(id)

	home := Render("")
	mustContain(t, home, "# Laporan")
	mustContain(t, home, "[Video crew]("+base+":l/"+lid+")")
	mustContain(t, home, "Worker \\> Lead \\> Boss")

	linePage := Render("l/" + lid)
	mustContain(t, linePage, "# Video crew")
	mustContain(t, linePage, "| 1 | Lead | [`"+lead.String()[:8]+"..."+lead.String()[36:]+"`]("+base+":a/"+lead.String()+") | forward, send back | 1 |")
	mustContain(t, linePage, "| ["+rid+"]("+base+":r/"+rid+") | First cut is ready | waiting on Lead | 1 |")

	reportPage := Render("r/" + rid)
	mustContain(t, reportPage, "Status: **waiting on Lead**, revision 1")
	mustContain(t, reportPage, "> First cut is ready")
	mustContain(t, reportPage, "`"+hashA+"`")
	mustContain(t, reportPage, "[forward]("+base+"$help&func=Forward&reportID="+rid+")")
	mustContain(t, reportPage, "1. **Worker** filed: First cut is ready (hash `111111111111`)")

	testing.SetRealm(testing.NewUserRealm(lead))
	Forward(cross(cur), id, "")
	mustContain(t, Render("r/"+rid), "[accept]("+base+"$help&func=Accept&reportID="+rid+")")

	testing.SetRealm(testing.NewUserRealm(boss))
	SendBack(cross(cur), id, "Audio clips")
	returned := Render("r/" + rid)
	mustContain(t, returned, "Status: **sent back to Worker**")
	mustContain(t, returned, "[revise]("+base+"$help&func=Revise&reportID="+rid+")")
	mustContain(t, returned, "3. **Boss** sent back: Audio clips")

	inboxPage := Render("a/" + worker.String())
	mustContain(t, inboxPage, "`"+worker.String()+"`")
	mustContain(t, inboxPage, "| ["+rid+"]("+base+":r/"+rid+") | Video crew | First cut is ready | sent back to Worker |")

	mustContain(t, Render("help"), "-func CreateLine")
	mustContain(t, Render("help"), "Inbox(")
}

func TestRenderUnknownPaths(t *testing.T) {
	for _, path := range []string{"nope", "l/0", "l/abc", "r/1/extra", "l/1/p/x", "p/-1", "a"} {
		mustContain(t, Render(path), "# Not found")
	}
	mustContain(t, Render("l/999999"), "# Line 999999 not found")
	mustContain(t, Render("r/999999"), "# Report 999999 not found")
	mustContain(t, Render("a/<script>"), "# Not an address")
	mustContain(t, Render("a/g1short"), "# Not an address")
	mustContain(t, Render("a/"+testutils.TestAddress("nobody").String()), "This address holds no seat.")
	mustContain(t, Render("?foo=bar"), "# Laporan")
	mustContain(t, Render("l"), "# Laporan")
	mustContain(t, Render("r/"), "# Laporan")
}

func TestRenderEscapesUserText(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	lineID := CreateLine(cross(cur), "[x](javascript:alert(1)) C|D", "A|B:"+worker.String()+",# Boss:"+boss.String())
	testing.SetRealm(testing.NewUserRealm(worker))
	id := File(cross(cur), lineID, "| a | b | <script>alert(1)</script> **bold**", hashA)
	testing.SetRealm(testing.NewUserRealm(boss))
	SendBack(cross(cur), id, "`code` | [link](http://evil.example)")

	// A bare pipe in a name would open a new table column.
	mustContain(t, Render(""), "C\\|D](")
	mustContain(t, Render("a/"+worker.String()), "C\\|D](")
	mustContain(t, Render("l/"+utoa(lineID)), "| A\\|B |")
	mustContain(t, Render("l/"+utoa(lineID)), "| \\| a \\| b \\|")

	for _, page := range []string{
		Render(""),
		Render("l/" + utoa(lineID)),
		Render("r/" + utoa(id)),
		Render("a/" + worker.String()),
	} {
		for _, raw := range []string{"[x](javascript", "<script>", "**bold**", "[link](http"} {
			if strings.Contains(page, raw) {
				t.Fatalf("page contains unescaped %q:\n%s", raw, page)
			}
		}
	}
}

func TestRenderSeatHandovers(cur realm, t *testing.T) {
	lineID := newLine(cur)
	if strings.Contains(Render("l/"+utoa(lineID)), "Seat handovers") {
		t.Fatalf("a new line has no handovers to show")
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	Reassign(cross(cur), lineID, 1, owner)
	page := Render("l/" + utoa(lineID))
	mustContain(t, page, "## Seat handovers")
	mustContain(t, page, "**Lead** went from "+addrLink(lead)+" to "+addrLink(owner))
}

func TestRenderPagination(cur realm, t *testing.T) {
	lineID := newLine(cur)
	lid := utoa(lineID)
	testing.SetRealm(testing.NewUserRealm(worker))
	var first, last uint64
	for i := 0; i < pageSize+1; i++ {
		last = File(cross(cur), lineID, "Report", hashA)
		if i == 0 {
			first = last
		}
	}

	page1 := Render("l/" + lid)
	mustContain(t, page1, "Page 1 of 2. [Older]("+base+":l/"+lid+"/p/2)")
	mustContain(t, page1, "| ["+utoa(last)+"](")
	if strings.Contains(page1, "| ["+utoa(first)+"](") {
		t.Fatalf("the oldest report should be on page 2")
	}

	page2 := Render("l/" + lid + "/p/2")
	mustContain(t, page2, "Page 2 of 2. [Newer]("+base+":l/"+lid+"/p/1)")
	mustContain(t, page2, "| ["+utoa(first)+"](")

	// A page past the end shows the last page.
	mustContain(t, Render("l/"+lid+"/p/99"), "Page 2 of 2.")
}
