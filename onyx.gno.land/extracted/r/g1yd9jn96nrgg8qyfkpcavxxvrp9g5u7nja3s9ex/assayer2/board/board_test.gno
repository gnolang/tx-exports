package board

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	hashA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	hashB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	pkg   = "gno.land/r/demo/slowboard"
)

var alice = testutils.TestAddress("alice")

func TestSubmitAndHistory(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))

	id := Submit(cross(cur), pkg, hashA, "assayer/0.1", "40,30,35,70,50",
		"Post|O(n)|200|1500000|7000|1600;Render:|O(n)|200|900000|4300|0",
		"AS-G02|medium|board.gno|21;AS-S01|critical|vault.gno|30", "")
	uassert.Equal(t, 1, id)

	r := GetReport(id)
	uassert.Equal(t, 1, r.Version)
	uassert.Equal(t, 2, len(r.Funcs))
	uassert.Equal(t, "O(n)", r.Funcs[0].Class)
	uassert.Equal(t, int64(1500000), r.Funcs[0].GasAtMaxN)
	uassert.Equal(t, 21, r.Findings[0].Line)

	id2 := Submit(cross(cur), pkg, hashB, "assayer/0.1", "90,95,90,85,80",
		"Post|O(log n)|200|300000|20|180;Render:|O(1)|200|200000|0|0", "", "")
	uassert.Equal(t, 2, Latest(pkg).Version)
	uassert.Equal(t, id2, Latest(pkg).ID)

	score, confs, ok := ScoreBy(pkg, alice)
	uassert.True(t, ok)
	uassert.Equal(t, 90, score)
	uassert.Equal(t, 0, confs)
	_, _, ok = ScoreBy(pkg, testutils.TestAddress("nobody"))
	uassert.False(t, ok, "scores are per submitter")
	uassert.Equal(t, 1, PackageCount())

	page := Render("pkg/" + pkg)
	uassert.True(t, strings.Contains(page, "▼ -80%"), page)
	uassert.True(t, strings.Contains(Render(""), "slowboard"))
	uassert.True(t, strings.Contains(Render("badge/"+pkg), "Assayer 90/100"))
	// gnoweb pages: hallmarks are base64 SVG images, verdicts are alerts.
	report := Render("report/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(report, "](data:image/svg+xml;base64,"), "hallmark image")
	uassert.True(t, strings.Contains(report, "> [!CAUTION]"), "critical finding means caution")
	uassert.True(t, strings.Contains(report, "Nested loops") || strings.Contains(report, "Render walks"), "rule titles")
	uassert.True(t, strings.Contains(Render(""), "<gno-frame>"), "cards on the home page")
	uassert.True(t, strings.Contains(Render("report/999"), "# Not found"))
}

func TestSubmitRejectsBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsContains(t, cur, "sourceHash", func() {
		Submit(cross(cur), pkg, "xyz", "", "1,2,3,4,5", "", "", "")
	})
	uassert.AbortsContains(t, cur, "bad score", func() {
		Submit(cross(cur), pkg, hashA, "", "1,2,3,4,500", "", "", "")
	})
	uassert.AbortsContains(t, cur, "complexity", func() {
		Submit(cross(cur), pkg, hashA, "", "1,2,3,4,5", "Post|O(2^n)|1|1|1|1", "", "")
	})
	uassert.AbortsContains(t, cur, "invalid pkgPath", func() {
		Submit(cross(cur), "evil.com/x", hashA, "", "1,2,3,4,5", "", "", "")
	})
	// Markdown and link injection is refused at the door.
	uassert.AbortsContains(t, cur, "invalid pkgPath", func() {
		Submit(cross(cur), "gno.land/r/x)[pwn](https://evil", hashA, "", "1,2,3,4,5", "", "", "")
	})
	uassert.AbortsContains(t, cur, "bad func name", func() {
		Submit(cross(cur), pkg, hashA, "", "1,2,3,4,5", "**x**|O(1)|1|1|1|1", "", "")
	})
	uassert.AbortsContains(t, cur, "bad file name", func() {
		Submit(cross(cur), pkg, hashA, "", "1,2,3,4,5", "", "AS-S01|high|a`b.gno|1", "")
	})
}

func TestNoDuplicateSubmission(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	h := "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
	Submit(cross(cur), "gno.land/r/demo/x", h, "", "1,2,3,4,5", "", "", "")
	uassert.AbortsContains(t, cur, "already submitted", func() {
		Submit(cross(cur), "gno.land/r/demo/x", h, "", "1,2,3,4,5", "", "", "")
	})
}

func TestJSONAPI(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("carol")))
	h := "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
	id := Submit(cross(cur), "gno.land/r/demo/json", h, "assayer/0.1", "70,80,60,75,90",
		"AddPost|O(n)|10|100|5|50", "AS-T01|high|a.gno|3;AS-S06|medium|a.gno|9", "")

	full := Render("api/report/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(full, `"pkgpath":"gno.land/r/demo/json"`), full)
	uassert.True(t, strings.Contains(full, `"name":"AddPost"`), full)
	uassert.Equal(t, `"a\"b\\c\n"`, jstr("a\"b\\c\n"), "JSON escaping")
	uassert.True(t, strings.Contains(full, `"counts":{"high":1,"medium":1}`), full)
	uassert.True(t, strings.Contains(full, `{"rule":"AS-T01","severity":"high","file":"a.gno","line":3}`), full)

	list := Render("api/reports?page=1&size=2")
	uassert.True(t, strings.HasPrefix(list, `{"total":`), list)
	uassert.True(t, strings.Contains(list, `"limit":2`), list)
	uassert.False(t, strings.Contains(list, `"findings"`), "list items are summaries")

	uassert.True(t, strings.Contains(Render("api/pkg/gno.land/r/demo/json"), `"version":1`))
	uassert.True(t, strings.Contains(Render("api/stats"), `"reports":`))
	uassert.Equal(t, `{"error":"not found"}`, Render("api/report/9999"))
}

func TestConfirmNeedsAnIdenticalRerunByAnotherAddress(cur realm, t *testing.T) {
	dave, erin := testutils.TestAddress("dave"), testutils.TestAddress("erin")
	h := "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
	scores, funcs, findings := "70,80,60,75,90", "AddPost|O(n)|10|100|5|50", "AS-T01|high|a.gno|3"
	workload := `{"sizes":[10,50,100],"setup":{"func":"AddPost","args":["x {i}"]},"calls":[{"func":"AddPost","args":["y"]}]}`

	testing.SetRealm(testing.NewUserRealm(dave))
	id := Submit(cross(cur), "gno.land/r/demo/confirm", h, "assayer/0.2.0 engine:0123456789ab gno:1.8.0", scores, funcs, findings, workload)
	uassert.Equal(t, workload, GetReport(id).Workload)
	uassert.AbortsContains(t, cur, "cannot confirm their own", func() {
		Confirm(cross(cur), id, scores, funcs, findings)
	})

	testing.SetRealm(testing.NewUserRealm(erin))
	uassert.AbortsContains(t, cur, "result differs", func() {
		Confirm(cross(cur), id, "70,80,60,75,91", funcs, findings)
	})
	uassert.Equal(t, 1, Confirm(cross(cur), id, scores, funcs, findings))
	uassert.AbortsContains(t, cur, "already confirmed", func() {
		Confirm(cross(cur), id, scores, funcs, findings)
	})
	_, confs, _ := ScoreBy("gno.land/r/demo/confirm", dave)
	uassert.Equal(t, 1, confs)

	page := Render("report/" + strconv.Itoa(id))
	uassert.True(t, strings.Contains(page, "Re-run and confirmed by 1"), page)
	uassert.True(t, strings.Contains(page, "assayer verify "+strconv.Itoa(id)), page)
	uassert.True(t, strings.Contains(Render("api/report/"+strconv.Itoa(id)), `"confirmations":1`))

	uassert.AbortsContains(t, cur, "invalid workload", func() {
		Submit(cross(cur), "gno.land/r/demo/confirm2", h, "", "1,2,3,4,5", "", "", "```")
	})
}
