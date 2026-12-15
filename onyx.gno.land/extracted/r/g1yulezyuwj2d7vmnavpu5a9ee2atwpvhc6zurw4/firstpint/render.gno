package firstpint

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Render draws the tavern on gnoweb.
//
//	""                 the tavern: quests, stats, latest signatures, graduates
//	"player/<g1addr>"  one player's progress, with commands filled in for them
//	"brew"             the graduation realm template (quest 3)
//	"book"             the whole tavern book
//	"graduates"        the whole Hall of Graduates
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	case path == "brew":
		return renderBrew("")
	case path == "book":
		return renderBook(0)
	case path == "graduates":
		return renderGraduates(0)
	}
	return "# Not found\n\nThe barkeep doesn't know that page. [Back to the tavern](" + link("") + ")\n"
}

func renderHome() string {
	signers, tipCount, grads, jar := Stats()
	var b strings.Builder
	b.WriteString("# 🍺 First Pint\n\n")
	b.WriteString("**Your first gno.land realm, in three quests, proven on-chain.**\n\n")
	b.WriteString("New to Gno? Pull up a stool. Each quest is one copy-paste command, and this page checks your work. ")
	b.WriteString("Finish all three and your name goes up in the Hall of Graduates for good.\n\n")

	b.WriteString("| 📖 Signed the book | 🪙 Tipped | 🎓 Graduated | 🫙 Tip jar |\n")
	b.WriteString("|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(signers) + " | " + strconv.Itoa(tipCount) + " | " + strconv.Itoa(grads) + " | " + gnot(jar) + " |\n\n")

	b.WriteString("**Check your progress:** open `" + link("player/") + "<your g1 address>` to see your quests with every command filled in for you.\n\n")

	b.WriteString("## Before you start\n\n")
	b.WriteString(setupSteps())

	b.WriteString("## Quest 1: Sign the tavern book 📖\n\n")
	b.WriteString("Your first transaction. Pick a name and write a short toast.\n\n")
	b.WriteString(fence(cmdSign()))

	b.WriteString("## Quest 2: Tip the barkeep 🪙\n\n")
	b.WriteString("Your first coin transfer. Any amount counts; this sends 0.001 GNOT.\n\n")
	b.WriteString(fence(cmdTip()))

	b.WriteString("## Quest 3: Brew your own pint 🎓\n\n")
	b.WriteString("Your first deployed realm. Copy the two-file template from [the brewing page](" + link("brew") + "), ")
	b.WriteString("put your own address in it, and deploy it. Its `init()` checks in with this tavern the moment it goes live.\n\n")
	b.WriteString(fence(cmdBrew("<your g1 address>")))

	b.WriteString("## 📖 Latest in the tavern book\n\n")
	b.WriteString(bookList(5))
	if signers > 5 {
		b.WriteString("[See the whole book](" + link("book") + ")\n\n")
	}

	b.WriteString("## 🎓 Hall of Graduates\n\n")
	b.WriteString(gradList(10))
	if grads > 10 {
		b.WriteString("[See every graduate](" + link("graduates") + ")\n\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("*For builders:* other realms can call `IsGraduate(addr)` or `Progress(addr)` to know who has shipped a realm. ")
	b.WriteString("Network: `" + runtime.ChainID() + "`.\n")
	return b.String()
}

func renderPlayer(raw string) string {
	addr := address(strings.TrimSpace(raw))
	if !addr.IsValid() {
		return "# Who goes there?\n\nThat isn't a g1 address. Your progress page is `" + link("player/") + "<your g1 address>`.\n\n[Back to the tavern](" + link("") + ")\n"
	}
	p, ok := Progress(addr)
	var b strings.Builder
	b.WriteString("# 🍺 First Pint: your quests\n\n")
	b.WriteString("Address: `" + addr.String() + "`\n\n")
	if !ok {
		b.WriteString("You haven't signed the tavern book yet. Every command below is ready for you.\n\n")
		b.WriteString("## ⬜ Quest 1: Sign the tavern book\n\n")
		b.WriteString(fence(cmdSign()))
		b.WriteString("## ⬜ Quest 2: Tip the barkeep\n\n")
		b.WriteString(fence(cmdTip()))
		b.WriteString("## ⬜ Quest 3: Brew your own pint\n\n")
		b.WriteString(renderBrewSteps(addr.String()))
		b.WriteString("\n[Back to the tavern](" + link("") + ")\n")
		return b.String()
	}

	name := safe(p.Name)
	b.WriteString("Welcome, **" + name + "**. " + strconv.Itoa(p.QuestsDone()) + " of 3 quests done. " + progressBar(p.QuestsDone()) + "\n\n")
	if p.Realm != "" {
		b.WriteString("> 🎓 **Graduate #" + strconv.Itoa(p.GradOrder) + "**. You deployed [" + safe(p.Realm) + "](" + pathLink(p.Realm) + ") at block " + itoa64(p.GradAt) + ". Cheers!\n\n")
	}

	b.WriteString("## ✅ Quest 1: Sign the tavern book\n\n")
	b.WriteString("Signed at block " + itoa64(p.SignedAt) + ".")
	if p.Toast != "" {
		b.WriteString(" Your toast: *" + safe(p.Toast) + "*")
	}
	b.WriteString("\n\n")

	if p.Tipped > 0 {
		b.WriteString("## ✅ Quest 2: Tip the barkeep\n\n")
		b.WriteString("You tipped " + gnot(p.Tipped) + ", first at block " + itoa64(p.TippedAt) + ".\n\n")
	} else {
		b.WriteString("## 👉 Quest 2: Tip the barkeep\n\n")
		b.WriteString("Next up. Any amount counts:\n\n")
		b.WriteString(fence(cmdTip()))
	}

	if p.Realm != "" {
		b.WriteString("## ✅ Quest 3: Brew your own pint\n\n")
		b.WriteString("Your realm [" + safe(p.Realm) + "](" + pathLink(p.Realm) + ") checked in")
		if p.Cheer != "" {
			b.WriteString(" with: *" + safe(p.Cheer) + "*")
		}
		b.WriteString(".\n\n")
	} else {
		mark := "⬜"
		if p.Tipped > 0 {
			mark = "👉"
		}
		b.WriteString("## " + mark + " Quest 3: Brew your own pint\n\n")
		b.WriteString(renderBrewSteps(addr.String()))
	}
	b.WriteString("\n[Back to the tavern](" + link("") + ")\n")
	return b.String()
}

func renderBrew(addr string) string {
	var b strings.Builder
	b.WriteString("# 🎓 Quest 3: Brew your own pint\n\n")
	b.WriteString("Two small files make a realm. Its `init()` runs once, when the realm is deployed, ")
	b.WriteString("and calls the tavern to say you made it. The tavern only accepts realms deployed in your own ")
	b.WriteString("address namespace, which only your key can deploy to: that's the on-chain proof.\n\n")
	b.WriteString("Do quests 1 and 2 first, or the deploy is refused with a message telling you which one is missing.\n\n")
	b.WriteString(renderBrewSteps(addr))
	b.WriteString("\n[Back to the tavern](" + link("") + ")\n")
	return b.String()
}

func renderBrewSteps(addr string) string {
	if addr == "" {
		addr = "<your g1 address>"
	}
	var b strings.Builder
	b.WriteString("**1.** Make a folder called `mypint` with these two files.\n\n")
	b.WriteString("`mypint/gnomod.toml`\n\n")
	b.WriteString(fenceLang("toml", "module = \""+graduationPath(addr)+"\"\ngno = \"0.9\""))
	b.WriteString("`mypint/mypint.gno`\n\n")
	b.WriteString(fenceLang("go", templateCode()))
	b.WriteString("**2.** From the folder that holds `mypint`, deploy it:\n\n")
	b.WriteString(fence(cmdBrew(addr)))
	b.WriteString("**3.** Open your progress page: `" + link("player/"+addr) + "`\n\n")
	return b.String()
}

func renderBook(_ int) string {
	var b strings.Builder
	b.WriteString("# 📖 The tavern book\n\n")
	b.WriteString(bookList(100))
	b.WriteString("[Back to the tavern](" + link("") + ")\n")
	return b.String()
}

func renderGraduates(_ int) string {
	var b strings.Builder
	b.WriteString("# 🎓 Hall of Graduates\n\n")
	b.WriteString(gradList(100))
	b.WriteString("[Back to the tavern](" + link("") + ")\n")
	return b.String()
}

// bookList shows the newest signatures first.
func bookList(max int) string {
	if book.Size() == 0 {
		return "*The book is empty. Be the first to sign it.*\n\n"
	}
	var b strings.Builder
	n := 0
	book.ReverseIterate("", "", func(key string, v any) bool {
		p := getPlayer(address(v.(string)))
		if p == nil {
			return false
		}
		line := "- **" + safe(p.Name) + "** " + progressBar(p.QuestsDone())
		if p.Toast != "" {
			line += ": " + safe(p.Toast)
		}
		b.WriteString(line + " ([progress](" + link("player/"+p.Addr.String()) + "))\n")
		n++
		return n >= max
	})
	b.WriteString("\n")
	return b.String()
}

// gradList shows graduates in the order they graduated.
func gradList(max int) string {
	if graduates.Size() == 0 {
		return "*No graduates yet. The first stool is still free.*\n\n"
	}
	var b strings.Builder
	b.WriteString("| # | Name | Their first realm | Block |\n|---|---|---|---|\n")
	n := 0
	graduates.Iterate("", "", func(key string, v any) bool {
		p := getPlayer(address(v.(string)))
		if p == nil {
			return false
		}
		b.WriteString("| " + strconv.Itoa(p.GradOrder) + " | " + safe(p.Name) + " | [" + safe(shortPath(p.Realm)) + "](" + pathLink(p.Realm) + ") | " + itoa64(p.GradAt) + " |\n")
		n++
		return n >= max
	})
	b.WriteString("\n")
	return b.String()
}

func setupSteps() string {
	var b strings.Builder
	b.WriteString("**Step 1.** Install the Gno tools (Linux, macOS or WSL on Windows):\n\n")
	b.WriteString(fence("curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh\nexport PATH=\"$PATH:$HOME/.gno/bin\""))
	b.WriteString("**Step 2.** Make a key and note the `g1...` address it prints:\n\n")
	b.WriteString(fence("gnokey add mykey"))
	if runtime.ChainID() == "gnoland-1" {
		b.WriteString("**Step 3.** Put about 1 GNOT on that address. Mainnet has no faucet, and the three quests together lock about 0.8 GNOT in storage deposits and fees. You can practise for free on the testnet first.\n\n")
	} else {
		b.WriteString("**Step 3.** Get free test GNOT for that address from the faucet at faucet.gno.land.\n\n")
	}
	return b.String()
}

func cmdSign() string {
	return "gnokey maketx call \\\n" +
		"  -pkgpath \"" + selfPath + "\" -func \"SignBook\" \\\n" +
		"  -args \"YourName\" -args \"Hello tavern, first pint!\" \\\n" +
		txFlags("10000000") + " mykey"
}

func cmdTip() string {
	return "gnokey maketx call \\\n" +
		"  -pkgpath \"" + selfPath + "\" -func \"Tip\" -send \"1000ugnot\" \\\n" +
		txFlags("10000000") + " mykey"
}

func cmdBrew(addr string) string {
	return "gnokey maketx addpkg \\\n" +
		"  -pkgpath \"" + graduationPath(addr) + "\" -pkgdir ./mypint \\\n" +
		txFlags("20000000") + " mykey"
}

func txFlags(gas string) string {
	fee := gas[:len(gas)-3] + "ugnot" // 1 ugnot per 1000 gas
	return "  -gas-fee " + fee + " -gas-wanted " + gas + " -broadcast \\\n" +
		"  -chainid \"" + runtime.ChainID() + "\" -remote \"" + rpcFor(runtime.ChainID()) + "\""
}

func templateCode() string {
	return "package mypint\n\n" +
		"import \"" + selfPath + "\"\n\n" +
		"var cheer = \"Brewed my first realm!\"\n\n" +
		"func init(cur realm) {\n" +
		"\t// Runs once, at deploy time: check in with the tavern.\n" +
		"\t" + pkgName() + ".Graduate(cross(cur), cheer)\n" +
		"}\n\n" +
		"func Render(_ string) string {\n" +
		"\treturn \"# My first pint\\n\\n\" + cheer\n" +
		"}"
}

func graduationPath(addr string) string {
	return "gno.land/r/" + addr + "/mypint"
}

func rpcFor(chainID string) string {
	switch chainID {
	case "onyx-1":
		return "https://rpc.onyx.testnets.gno.land:443"
	case "gnoland-1":
		return "https://rpc.gno.land:443"
	}
	return "tcp://127.0.0.1:26657"
}

func pkgName() string {
	i := strings.LastIndex(selfPath, "/")
	return selfPath[i+1:]
}

// link builds a gnoweb link to one of this realm's pages.
func link(sub string) string {
	base := pathLink(selfPath)
	if sub == "" {
		return base
	}
	return base + ":" + sub
}

func pathLink(pkgpath string) string {
	return strings.TrimPrefix(pkgpath, "gno.land")
}

func shortPath(pkgpath string) string {
	parts := strings.Split(pkgpath, "/")
	if len(parts) >= 4 && len(parts[2]) > 12 {
		parts[2] = parts[2][:6] + "…" + parts[2][len(parts[2])-4:]
	}
	return strings.Join(parts, "/")
}

func progressBar(done int) string {
	return strings.Repeat("🍺", done) + strings.Repeat("▫️", 3-done)
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	fs = strings.TrimRight(fs, "0")
	if fs == "" {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func itoa64(n int64) string {
	return strconv.FormatInt(n, 10)
}

func fence(s string) string {
	return fenceLang("sh", s)
}

func fenceLang(lang, s string) string {
	return "```" + lang + "\n" + s + "\n```\n\n"
}
