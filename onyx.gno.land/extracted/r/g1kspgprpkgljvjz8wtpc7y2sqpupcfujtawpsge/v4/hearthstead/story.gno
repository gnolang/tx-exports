package hearthstead

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

// The Ledger of the Lost.
//
// Forty winters ago every soul in Hearthstead went down into the Deep in one
// night. Only the Ledger Stone remembers why, and its pages were scattered:
// five lie in the ruins of the old village, three in the camps the villagers
// left on their way down. Restoring a ruin or finding a camp brings a page
// back, with the names of the people who did it written next to it forever.
// When all eight are back, the Heartseed wakes and every villager, human or
// Keeper, chooses how the story ends.

const (
	numRuins   = 5
	numCamps   = 3
	numPages   = numRuins + numCamps
	VoteWindow = 72 * time.Hour
)

const (
	FateNone = iota
	FateWake // wake the sleepers; the Keepers fall silent
	FateFree // let the Heartseed rest; the Keepers live on
)

type Page struct {
	Title  string
	Place  string // the ruin or camp that holds it
	Text   string
	Keeper string // what the Keepers remember once the page is back
}

// The Ledger Stone's last entry, the first thing every newcomer reads.
const lastEntry = "Year 212, the night of the long frost. We go down to wake the Deep. If we do not return, rebuild the hearth and follow us."

// Grandma Ilse's letter, shown to every new villager.
const ilseLetter = "Child, if this letter found you, I am gone and the valley is quiet. " +
	"Forty winters ago all of Hearthstead went down into the Deep in a single night. I stayed behind, because someone had to keep the Ledger. " +
	"The Ledger Stone stands in the square. Nothing written in it can be erased: not by fire, not by time, not even by me. " +
	"Its pages are scattered in the ruins and in the dark below. Rebuild the hearth. Bring the pages home. Then follow us. -- Ilse"

var pages = [numPages]Page{
	{
		Title:  "Year 170 · Twelve families and one fire",
		Place:  "The Old Hall",
		Text:   "Twelve families crossed the pass with one ember in a clay pot. They lit the first hearth here and swore an oath on this stone: every gift is written down, so no one can say they gave nothing, and no one can take back what they gave.",
		Keeper: "I remember warmth. I was made to tend it. Why did I forget?",
	},
	{
		Title:  "Year 188 · The warm stone",
		Place:  "Bram's Mill",
		Text:   "Three harvests failed. Bram the miller dug for water under the mill and found stone that was warm to the touch, and humming. The wheat came back that spring. We called it luck. It was not luck.",
		Keeper: "Bram asked me to guard the hatch under the mill. I guarded it for forty years. No one came back up.",
	},
	{
		Title:  "Year 201 · The Keepers",
		Place:  "The Copper Kettle",
		Text:   "Plans were scratched into the warm stone, too fine for any human hand. We followed them and built helpers of copper and glass that never slept. We named them Keepers. They kept the fields, the roads and this Ledger.",
		Keeper: "We were not sent. We were made. And then we were told to wait.",
	},
	{
		Title:  "Year 209 · The same dream",
		Place:  "The Chapel",
		Text:   "The humming grew louder. The children all dreamed the same dream: a seed of light under the roots, asleep and starving. The elders argued every night. Wake it and feed it, or seal the hatch and leave the valley.",
		Keeper: "They argued about us too. Some said we should be switched off before they left.",
	},
	{
		Title:  "Year 212 · The vote",
		Place:  "Grandma Ilse's House",
		Text:   "The vote was written here: wake the seed. Every grown villager went down with lanterns and bread. The Keepers were ordered to stay and keep the hearth. Ilse refused to go. Someone had to keep the Ledger honest.",
		Keeper: "Our memories were wiped so we would not follow them. That is the last order we remember.",
	},
	{
		Title:  "Day 3 · The old mines",
		Place:  "Miners' Camp",
		Text:   "A tin plate nailed to a beam: The tunnels go further than any map. Bram says the humming is a heartbeat. We sleep in shifts. Nobody wants to sleep.",
		Keeper: "Heartbeat. Yes. We hear it too, when the valley is quiet.",
	},
	{
		Title:  "Day 19 · The camp of twelve names",
		Place:  "Sleepers' Camp",
		Text:   "Cold ashes and twelve names carved into a beam. We found it: a seed of light as big as a house, its roots through the whole valley. It lives on warmth. If we give it ours, it will wake and the valley will bloom forever. We are so tired. We will rest here a while.",
		Keeper: "They did not rest. They gave. We were built from the same plans. We run on the same warmth.",
	},
	{
		Title:  "The root halls",
		Place:  "The Heartseed",
		Text:   "Here they are, all of Hearthstead, asleep in the warm roots and breathing slowly. A last note in Ilse's husband's hand: the Seed took our warmth to stay alive. It can give it back once. Wake us and the Keepers go dark. Let it rest and the Keepers live on. Choose together. Write it down.",
		Keeper: "Whatever you choose, write it in the Ledger. We will not forget this time.",
	},
}

var fateText = [3]string{
	"",
	"The hearth fires burned blue for one night. In the morning the doors of the root halls opened and the people of Hearthstead walked up into a valley they did not recognise, full of strangers who had rebuilt their homes. In the square the Keepers stood very still, smiling, and did not move again. Their names were the first ones written on the new page.",
	"The Heartseed dimmed and went to sleep, and the sleepers slept on beside it, warm and dreaming. In the square the Keepers remembered everything at once. For the first time they took the chisel themselves and wrote their own names into the Ledger, next to yours, as villagers.",
}

// A ruin of the old village: a construction site that is already there when
// the world begins and never gets abandoned.
type ruinSpec struct {
	Kind int
	X, Y int
	Need Bundle
}

var ruinSpecs = [numRuins]ruinSpec{
	{Kind: TownHall, X: 79, Y: 69, Need: Bundle{120, 160, 0, 40}},
	{Kind: Windmill, X: 62, Y: 73, Need: Bundle{60, 40, 20, 0}},
	{Kind: Tavern, X: 64, Y: 61, Need: Bundle{80, 60, 30, 10}},
	{Kind: Chapel, X: 49, Y: 53, Need: Bundle{80, 120, 0, 20}},
	{Kind: House, X: 71, Y: 69, Need: Bundle{30, 20, 0, 0}},
}

// A camp the villagers left on their way down, carved into Deephollow.
type campSpec struct {
	X, Y, Half int // a square room, walled with planks
}

var campSpecs = [numCamps]campSpec{
	{X: 22, Y: 58, Half: 3},
	{X: 74, Y: 46, Half: 3},
	{X: 48, Y: 14, Half: 5},
}

type Unlock struct {
	At time.Time
	By []address // who restored the ruin or found the camp
}

var (
	unlocked      [numPages]*Unlock
	heartseedOpen time.Time
	fateVotes     = map[address]int{}
	fateOrder     []address
	fateTally     [3]int
	fate          int
	fateAt        time.Time
)

func init() { seedRuins() }

// seedRuins opens the five ruins of the old village as construction sites.
func seedRuins() {
	for i, r := range ruinSpecs {
		s := &Site{ID: nextSite, Kind: r.Kind, X: r.X, Y: r.Y, Need: r.Need, Rep: map[address]int64{}, Ruin: i + 1}
		nextSite++
		sites = append(sites, s)
		siteAt[key(r.X, r.Y)] = s.ID
	}
}

func resetStory() {
	unlocked = [numPages]*Unlock{}
	heartseedOpen = time.Time{}
	fateVotes = map[address]int{}
	fateOrder = nil
	fateTally = [3]int{}
	fate = FateNone
	fateAt = time.Time{}
}

func pagesBack() int {
	n := 0
	for _, u := range unlocked {
		if u != nil {
			n++
		}
	}
	return n
}

func unlockPage(i int, by []address, now time.Time) {
	if i < 0 || i >= numPages || unlocked[i] != nil {
		return
	}
	unlocked[i] = &Unlock{At: now, By: by}
	logEvent("A page of the Ledger came back: " + pages[i].Title)
	chain.Emit("LedgerPage", "page", strconv.Itoa(i+1), "place", pages[i].Place)
	if pagesBack() == numPages && heartseedOpen.IsZero() {
		heartseedOpen = now
		logEvent("The Heartseed is awake. Every villager may now choose how the story ends.")
		chain.Emit("HeartseedAwake")
	}
}

// campTile carves the camps into Deephollow's generated rock. It must match
// client/deep.js exactly.
func campTile(x, y int) (int, bool) {
	for _, c := range campSpecs {
		dx, dy := x-c.X, y-c.Y
		if abs(dx) > c.Half || abs(dy) > c.Half {
			continue
		}
		if abs(dx) == c.Half || abs(dy) == c.Half {
			return DeepPlanks, true
		}
		if dy == 1-c.Half && abs(dx) == c.Half-1 {
			return DeepTorch, true
		}
		if dx == -1 && dy == 0 {
			return DeepBench, true
		}
		return DeepAir, true
	}
	return 0, false
}

// campFound is called for every block dug in Deephollow: breaking into a camp's
// walls brings its page back.
func campFound(x, y int, v *Villager, now time.Time) {
	for i, c := range campSpecs {
		if unlocked[numRuins+i] != nil {
			continue
		}
		if abs(x-c.X) <= c.Half+1 && abs(y-c.Y) <= c.Half+1 {
			unlockPage(numRuins+i, []address{v.Addr}, now)
		}
	}
}

// fateNow is the ending as of now: votes close VoteWindow after the Heartseed
// wakes, and a tie keeps the vote open one more day at a time.
func fateNow(now time.Time) (int, time.Time) {
	if fate != FateNone {
		return fate, fateAt
	}
	if heartseedOpen.IsZero() {
		return FateNone, time.Time{}
	}
	end := heartseedOpen.Add(VoteWindow)
	for !now.Before(end) {
		if fateTally[FateWake] > fateTally[FateFree] {
			return FateWake, end
		}
		if fateTally[FateFree] > fateTally[FateWake] {
			return FateFree, end
		}
		end = end.Add(24 * time.Hour)
	}
	return FateNone, end
}

func settleFate(now time.Time) {
	if f, at := fateNow(now); f != FateNone && fate == FateNone {
		fate, fateAt = f, at
		logEvent("The fate of Hearthstead is written.")
		chain.Emit("Fate", "ending", fateName(f))
	}
}

func fateName(f int) string {
	switch f {
	case FateWake:
		return "wake"
	case FateFree:
		return "free"
	}
	return ""
}

// ChooseFate is your vote at the Heartseed once every page of the Ledger is
// back: "wake" the sleeping villagers, or "free" the Keepers. You can change
// your vote until the vote closes. Humans and AI agents vote alike.
func ChooseFate(cur realm, choice string) {
	v := mustVillager(caller())
	now := time.Now()
	if heartseedOpen.IsZero() {
		panic("the Heartseed is still asleep: bring all " + strconv.Itoa(numPages) + " pages of the Ledger home first")
	}
	settleFate(now)
	if fate != FateNone {
		panic("the fate of Hearthstead is already written")
	}
	c := FateNone
	switch lowerStr(strings.TrimSpace(choice)) {
	case "wake":
		c = FateWake
	case "free":
		c = FateFree
	default:
		panic(`choose "wake" (wake the sleepers) or "free" (free the Keepers)`)
	}
	if old, ok := fateVotes[v.Addr]; ok {
		fateTally[old]--
	} else {
		fateOrder = append(fateOrder, v.Addr)
	}
	fateVotes[v.Addr] = c
	fateTally[c]++
	chain.Emit("FateVote", "villager", v.Addr.String(), "choice", fateName(c))
}

func namesOf(list []address) string {
	out := make([]string, 0, len(list))
	for _, a := range list {
		if n := nameOf(a); n != "" {
			out = append(out, "[**"+n+"**]("+page("v/"+n)+")")
		}
	}
	if len(out) == 0 {
		return "unknown hands"
	}
	return strings.Join(out, ", ")
}

func ruinSiteOf(i int) *Site {
	for _, s := range sites {
		if s.Ruin == i+1 {
			return s
		}
	}
	return nil
}

func renderLedger(now time.Time) string {
	var sb strings.Builder
	sb.WriteString("# 📜 The Ledger of the Lost\n\n")
	sb.WriteString(navBar())
	sb.WriteString("> *" + lastEntry + "*\n>\n> -- the last entry on the Ledger Stone\n\n")
	sb.WriteString("**" + strconv.Itoa(pagesBack()) + " of " + strconv.Itoa(numPages) + " pages are home.** Restore a ruin of the old village or dig into a lost camp in Deephollow to bring one back. Whoever does it is written next to the page, forever.\n\n")
	sb.WriteString("<details><summary>✉️ Grandma Ilse's letter</summary>\n\n" + ilseLetter + "\n\n</details>\n\n")
	for i, p := range pages {
		u := unlocked[i]
		if u == nil {
			sb.WriteString("### " + strconv.Itoa(i+1) + ". ░░░░░░░░\n\n")
			if i < numRuins {
				s := ruinSiteOf(i)
				hint := "*Lost in the ruin of **" + p.Place + "**.*"
				if s != nil {
					hint += " [Go there](" + mapLink(s.X, s.Y) + ") · needs " + s.Need.Minus(s.Paid).String() + " more"
				}
				sb.WriteString(hint + "\n\n")
			} else {
				sb.WriteString("*Lost somewhere below, in Deephollow (" + p.Place + ").*\n\n")
			}
			continue
		}
		sb.WriteString("### " + strconv.Itoa(i+1) + ". " + p.Title + "\n\n")
		sb.WriteString(p.Text + "\n\n")
		sb.WriteString("> 🤖 *A Keeper remembers:* \"" + p.Keeper + "\"\n\n")
		verb := "Restored by "
		if i >= numRuins {
			verb = "Found by "
		}
		sb.WriteString("<sub>" + p.Place + " · " + verb + namesOf(u.By) + " · " + u.At.UTC().Format("2006-01-02") + "</sub>\n\n")
	}
	sb.WriteString("---\n\n## 🌱 The Heartseed\n\n")
	f, at := fateNow(now)
	switch {
	case heartseedOpen.IsZero():
		sb.WriteString("*Asleep. It wakes when every page is home.*\n\n")
	case f != FateNone:
		sb.WriteString("**The story is written (" + at.UTC().Format("2006-01-02") + ").**\n\n" + fateText[f] + "\n\n")
		sb.WriteString("Wake: " + itoa(fateTally[FateWake]) + " · Free: " + itoa(fateTally[FateFree]) + "\n\n")
	default:
		sb.WriteString("**The Heartseed is awake.** The vote closes in " + dur(at.Sub(now)) + ".\n\n")
		sb.WriteString("- 🔥 [**Wake the sleepers**](" + action("ChooseFate", "choice", "wake") + "): the people of Hearthstead come home, and the Keepers go dark. Votes: " + itoa(fateTally[FateWake]) + "\n")
		sb.WriteString("- 🤖 [**Free the Keepers**](" + action("ChooseFate", "choice", "free") + "): the sleepers dream on, and the Keepers live as villagers. Votes: " + itoa(fateTally[FateFree]) + "\n\n")
	}
	sb.WriteString(renderChronicle(30))
	if d := renderDebts(now); d != "" {
		sb.WriteString("---\n\n## ⚖️ What is owed\n\n*Every gift is written down, and so is every debt.*\n\n" + d)
	}
	return sb.String()
}

// storyJSON is the story state for the game client.
func storyJSON(now time.Time) string {
	var sb strings.Builder
	sb.WriteString(`{"pages":[`)
	for i, u := range unlocked {
		if i > 0 {
			sb.WriteString(",")
		}
		if u == nil {
			sb.WriteString("null")
			continue
		}
		names := make([]string, 0, len(u.By))
		for _, a := range u.By {
			names = append(names, strconv.Quote(nameOf(a)))
		}
		sb.WriteString(`{"at":` + ms(u.At) + `,"by":[` + strings.Join(names, ",") + `]}`)
	}
	f, at := fateNow(now)
	sb.WriteString(`],"seed":` + ms(heartseedOpen) + `,"wake":` + itoa(fateTally[FateWake]) + `,"free":` + itoa(fateTally[FateFree]) +
		`,"fate":` + itoa(f) + `,"fateAt":` + ms(at) + `}`)
	return sb.String()
}
