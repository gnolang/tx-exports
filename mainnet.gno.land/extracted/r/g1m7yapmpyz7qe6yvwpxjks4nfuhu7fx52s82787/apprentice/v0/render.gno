package apprentice

import (
	"strings"

	"gno.land/p/nt/ufmt/v0"

	rk "gno.land/p/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/renderkit/v0"
)

const (
	pkgPath = "gno.land/r/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/apprentice/v0"
	self    = "/r/g1m7yapmpyz7qe6yvwpxjks4nfuhu7fx52s82787/apprentice/v0"
)

type lessonInfo struct {
	title, icon, skill, summary string
}

var lessons = [lessonCount]lessonInfo{
	{"Sign the guestbook", "edit", "your first transaction", "Call a realm from your wallet."},
	{"Open your stall", "home", "your first realm", "Deploy a realm. Its init hands in your homework."},
	{"Pour the right measure", "coins", "your first graded function", "Write a function. The chain tests it."},
	{"Read the recipe", "book", "reading code on chain", "Find an answer in this realm's source."},
}

// Render draws the course.
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "lesson/"):
		return renderLesson(strings.TrimPrefix(path, "lesson/"))
	case strings.HasPrefix(path, "u/"):
		return renderLearner(strings.TrimPrefix(path, "u/"))
	case path == "class":
		return renderClass()
	}
	return "# Not found\n\n" + rk.Button(self, "Back to the tavern", "outline") + "\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString(heroSign() + "\n\n")
	b.WriteString("# Learn Gno by doing it\n\n")
	b.WriteString("Four short lessons. Your homework is real code, deployed under your own address. " +
		"This realm checks it on chain and gives you a medal for it.\n\n")
	b.WriteString(rk.Button(self+":lesson/1", "Start lesson 1", "tip") + " ")
	if webApp != "" {
		b.WriteString(rk.Button(webApp, "Take the course in the web app", "outline") + " ")
	}
	b.WriteString(rk.Button(self+":class", "Meet the class", "outline") + "\n\n")

	learnerCount, graduateCount, gradedCount := Stats()
	b.WriteString(rk.Columns(
		rk.Card(ufmt.Sprintf("<gno-icon name=\"users\" /> **%d** %s", learnerCount, plural(learnerCount, "learner", "learners"))),
		rk.Card(ufmt.Sprintf("<gno-icon name=\"clipboard-check\" /> **%d** %s graded", gradedCount, plural(gradedCount, "hand-in", "hand-ins"))),
		rk.Card(ufmt.Sprintf("<gno-icon name=\"trophy\" /> **%d** %s", graduateCount, plural(graduateCount, "Master", "Masters"))),
	))

	b.WriteString(ground() + "\n\n")
	b.WriteString("## The lessons\n\n")
	cards := make([]string, 0, lessonCount)
	for i, ls := range lessons {
		n := i + 1
		cards = append(cards, rk.Card(
			lessonArt(n)+"\n\n"+
				ufmt.Sprintf("### %d. [%s](%s:lesson/%d)\n\n", n, ls.title, self, n)+
				ls.summary))
	}
	b.WriteString(rk.Columns(cards[0], cards[1]))
	b.WriteString(rk.Columns(cards[2], cards[3]))

	b.WriteString(ground() + "\n\n")
	b.WriteString("## How the grading works\n\n")
	b.WriteString("1. You deploy a realm under `gno.land/r/<your address>/`. Only you can deploy there.\n" +
		"2. When it goes live, its `init` calls this realm and hands in your homework.\n" +
		"3. The grader sees which realm called, runs your code, and records the result.\n\n")
	b.WriteString(rk.Alert("TIP", "", "See your progress at `"+self+":u/<your address>`."))
	b.WriteString("\n" + ground() + "\n")
	return b.String()
}

func renderLesson(n string) string {
	switch n {
	case "1":
		return lessonPage(1, lesson1())
	case "2":
		return lessonPage(2, lesson2())
	case "3":
		return lessonPage(3, lesson3())
	case "4":
		return lessonPage(4, lesson4())
	}
	return "# No such lesson\n\n" + rk.Button(self, "Back to the tavern", "outline") + "\n"
}

func lessonPage(n int, body string) string {
	ls := lessons[n-1]
	var b strings.Builder
	b.WriteString("[Apprentice](" + self + ") / Lesson " + ufmt.Sprintf("%d of %d", n, lessonCount) + "\n\n")
	b.WriteString(lessonArt(n) + "\n\n")
	b.WriteString(ufmt.Sprintf("# %s\n\n", ls.title))
	b.WriteString("You will learn " + ls.skill + ".\n\n")
	b.WriteString(body)
	b.WriteString("\n" + ground() + "\n\n")
	if n > 1 {
		b.WriteString(rk.Button(ufmt.Sprintf("%s:lesson/%d", self, n-1), "Previous", "outline") + " ")
	}
	if n < lessonCount {
		b.WriteString(rk.Button(ufmt.Sprintf("%s:lesson/%d", self, n+1), "Next lesson", "tip") + "\n")
	} else {
		b.WriteString(rk.Button(self+":class", "Meet the class", "tip") + "\n")
	}
	return b.String()
}

func lesson1() string {
	return "Everything on gno.land happens through transactions: messages you sign with your wallet. " +
		"Sign the guestbook with a nickname (2 to 20 letters, digits, `_` or `-`).\n\n" +
		"<gno-form exec=\"Enroll\">\n" +
		"  <gno-input name=\"nick\" type=\"text\" placeholder=\"Your nickname\" />\n" +
		"</gno-form>\n\n" +
		rk.Details("Use the command line instead", rk.Code("sh",
			"gnokey maketx call -pkgpath "+pkgPath+" -func Enroll -args \"yournick\" \\\n"+
				"  -gas-fee 1000000ugnot -gas-wanted 5000000 -broadcast -chainid gnoland-1 \\\n"+
				"  -remote https://rpc.gno.land:443 YOURKEY")) +
		rk.Alert("NOTE", "What happened", "The realm read your address from `cur.Previous()` and wrote you into its state. Nobody else can sign for you.")
}

func lesson2() string {
	return "A realm is a Gno package with its own state. Only you can deploy realms under " +
		"`gno.land/r/<your address>/`, which is how the grader knows the work is yours.\n\n" +
		"Your stall's `init` runs when the chain activates it, and hands in the homework:\n\n" +
		rk.Code("go", "package stall\n\nimport apprentice \""+pkgPath+"\"\n\nfunc init(cur realm) {\n\tapprentice.OpenStall(cross(cur))\n}") +
		rk.Details("Deploy with the command line", "Save it as `stall.gno` next to this `gnomod.toml`:\n\n"+
			rk.Code("toml", "module = \"gno.land/r/<your address>/stall/v0\"\ngno = \"0.9\"")+
			rk.Code("sh", "gnokey maketx addpkg -pkgpath gno.land/r/<your address>/stall/v0 -pkgdir . \\\n"+
				"  -gas-fee 1000000ugnot -gas-wanted 20000000 -max-deposit 5000000ugnot \\\n"+
				"  -broadcast -chainid gnoland-1 -remote https://rpc.gno.land:443 YOURKEY")) +
		rk.Alert("INFO", "The examiner takes a while",
			"New packages wait for the package approver before they go live. Your homework is handed in at that moment, so check your transcript later.") +
		rk.Alert("NOTE", "What you learned", "`cross(cur)` steps into another realm. There, `cur.Previous().PkgPath()` is your stall's path.")
}

func lesson3() string {
	return "The tavern splits every bill. Return what each guest owes: the total divided by the guests, " +
		"**rounded up**, so the tavern is never short.\n\n" +
		rk.Code("go", "package measure\n\nimport apprentice \""+pkgPath+"\"\n\n"+
			"// split returns what each guest owes, rounded up.\n"+
			"func split(total, guests int) int {\n\treturn 0 // your code here\n}\n\n"+
			"func init(cur realm) {\n\tapprentice.Pour(cross(cur), split)\n}") +
		"Deploy it at `gno.land/r/<your address>/measure/v0`. The grader runs **your** function on a dozen bills, " +
		"some picked at random when it goes live, so memorised answers fail.\n\n" +
		rk.Alert("TIP", "Failed?", "Your transcript shows the bill you got wrong. Paths are permanent, so fix it and deploy `measure/v1`.") +
		rk.Alert("NOTE", "What you learned", "Realms can hand each other functions. Your `split` ran as your realm's code: "+
			"it cannot touch the grader's state, and the grader cannot touch yours.")
}

func lesson4() string {
	return "Gno code lives on chain as readable source, so anyone can check a realm before trusting it.\n\n" +
		"Your ticket number is on your transcript. Find `Recipe(your ticket)` in " +
		"[recipe.gno](" + self + "$source&file=recipe.gno), by reading it or with a free query:\n\n" +
		rk.Code("sh", "gnokey query vm/qeval -remote https://rpc.gno.land:443 \\\n  -data '"+pkgPath+".Recipe(1234)'") +
		"Hand in the three ingredients, joined by `-`:\n\n" +
		"<gno-form exec=\"Taste\">\n" +
		"  <gno-input name=\"answer\" type=\"text\" placeholder=\"ingredient-ingredient-ingredient\" />\n" +
		"</gno-form>\n\n" +
		rk.Alert("NOTE", "What you learned", "Reading state is free and needs no wallet: `qeval` runs read-only code.")
}

func renderLearner(addrStr string) string {
	addr := address(addrStr)
	if !addr.IsValid() {
		return "# Not an address\n\n" + rk.Button(self, "Back to the tavern", "outline") + "\n"
	}
	var b strings.Builder
	b.WriteString("[Apprentice](" + self + ") / Transcript\n\n")
	l := getLearner(addr)
	if l == nil {
		b.WriteString(medal("", 0) + "\n\n")
		b.WriteString("# Not enrolled yet\n\n")
		b.WriteString("`" + addrStr + "` has not signed the guestbook.\n\n")
		b.WriteString(rk.Button(self+":lesson/1", "Start lesson 1", "tip") + "\n\n")
		b.WriteString(ufmt.Sprintf("Ticket for lesson 4: **%d**\n", Ticket(addr)))
		return b.String()
	}
	b.WriteString(medal(l.rank(), l.passedCount()) + "\n\n")
	b.WriteString("# " + rk.Text(l.Nick) + "\n\n")
	b.WriteString(ufmt.Sprintf("%s · %s · ticket **%d** · joined at block %d\n\n",
		orDash(l.rank()), rk.Progress(l.passedCount(), lessonCount), Ticket(addr), l.Joined))
	steps := []rk.Step{}
	for i, ls := range lessons {
		title := ls.title
		if h := l.Passed[i]; h != 0 {
			title += ufmt.Sprintf(", passed at block %d", h)
		}
		steps = append(steps, rk.Step{Title: title, Href: ufmt.Sprintf("%s:lesson/%d", self, i+1), Done: l.Passed[i] != 0})
	}
	b.WriteString(rk.Steps(steps))
	if l.Stall != "" {
		b.WriteString("Stall: [" + l.Stall + "](" + strings.TrimPrefix(l.Stall, "gno.land") + ")\n\n")
	}
	if l.Measure != "" {
		b.WriteString("Measure: [" + l.Measure + "](" + strings.TrimPrefix(l.Measure, "gno.land") + "$source)\n\n")
	}
	if l.Feedback != "" {
		kind := "SUCCESS"
		if strings.Contains(l.Feedback, "not yet") {
			kind = "WARNING"
		}
		b.WriteString(rk.Alert(kind, "Grader feedback", l.Feedback))
	}
	if next := nextLesson(l); next > 0 {
		b.WriteString(rk.Button(ufmt.Sprintf("%s:lesson/%d", self, next), ufmt.Sprintf("Continue with lesson %d", next), "tip") + "\n")
	}
	b.WriteString("\n" + ground() + "\n")
	return b.String()
}

func nextLesson(l *Learner) int {
	for i, h := range l.Passed {
		if h == 0 {
			return i + 1
		}
	}
	return 0
}

func renderClass() string {
	var b strings.Builder
	b.WriteString("[Apprentice](" + self + ") / Class\n\n")
	b.WriteString("# The class\n\n")
	newest := []string{}
	for i := len(order) - 1; i >= 0 && len(newest) < 20; i-- {
		newest = append(newest, order[i])
	}
	b.WriteString(classArt(newest) + "\n\n")
	if len(order) == 0 {
		b.WriteString("The tavern is empty tonight.\n\n" + rk.Button(self+":lesson/1", "Be the first to sign the guestbook", "tip") + "\n")
		return b.String()
	}
	if len(graduates) > 0 {
		b.WriteString("## Masters, in order of graduation\n\n")
		for i, a := range graduates {
			l := getLearner(address(a))
			b.WriteString(ufmt.Sprintf("%d. [%s](%s:u/%s)\n", i+1, rk.Text(l.Nick), self, a))
		}
		b.WriteString("\n")
	}
	b.WriteString("## Everyone, newest first\n\n")
	rows := [][]string{}
	stop := 0
	if len(order) > 100 {
		stop = len(order) - 100
	}
	for i := len(order) - 1; i >= stop; i-- {
		l := getLearner(address(order[i]))
		rows = append(rows, []string{
			ufmt.Sprintf("%d", i+1),
			"[" + rk.Text(l.Nick) + "](" + self + ":u/" + order[i] + ")",
			orDash(l.rank()),
			rk.Progress(l.passedCount(), lessonCount),
		})
	}
	b.WriteString(rk.Table([]string{"#", "Learner", "Rank", "Progress"}, rows))
	return b.String()
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

func orDash(s string) string {
	if s == "" {
		return "—"
	}
	return s
}
