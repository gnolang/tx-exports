package tavernguidev3

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", homeHandler)
	router.HandleFunc("top", topHandler)
	router.HandleFunc("e/{id}", entryHandler)
	router.HandleFunc("c/{category}", categoryHandler)
}

// Render serves the guide pages:
//
//	""            home: leaderboard, newest entries, how to join
//	"top"         full leaderboard
//	"e/{id}"      one entry with its ratings and reviews
//	"c/{cat}"     entries in a category, ranked
func Render(path string) string {
	return router.Render(path)
}

func homeHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Tavern Guide\n\n")
	b.WriteString("An on-chain directory of Gno.land realms. Builders register their realm, ")
	b.WriteString("visitors rate it 1-5 stars and leave a review, and this page ranks what ")
	b.WriteString("the community actually likes. Everything here is computed by the realm itself.\n\n")

	b.WriteString(ufmt.Sprintf("**%d realms registered.** [Register yours]($help&func=RegisterRealm) · [Full leaderboard](:top)\n\n", EntryCount()))

	b.WriteString("## Browse by category\n\n")
	for _, c := range Categories() {
		b.WriteString(ufmt.Sprintf("- [%s](:c/%s)\n", c, c))
	}

	b.WriteString("\n## Top rated\n\n")
	writeEntryTable(&b, Leaderboard("", 10))

	b.WriteString("\n## Newest arrivals\n\n")
	writeEntryTable(&b, RecentEntries(5))

	b.WriteString("\n## How ranking works\n\n")
	b.WriteString("One rating per address per realm; owners cannot rate their own realm. ")
	b.WriteString("The leaderboard score smooths the average toward 3.0 stars with the weight ")
	b.WriteString("of 3 ratings, so a single 5-star vote cannot beat a realm with many good ratings.\n")
	res.Write(b.String())
}

func topHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Tavern Guide — full leaderboard\n\n")
	b.WriteString("[Home](:)\n\n")
	writeEntryTable(&b, Leaderboard("", 0))
	res.Write(b.String())
}

func categoryHandler(res *mux.ResponseWriter, req *mux.Request) {
	category := req.GetVar("category")
	var b strings.Builder
	if !isCategory(category) {
		b.WriteString("# Unknown category\n\n[Home](:)\n")
		res.Write(b.String())
		return
	}
	b.WriteString(ufmt.Sprintf("# Tavern Guide — %s\n\n", category))
	b.WriteString("[Home](:) · [Full leaderboard](:top)\n\n")
	writeEntryTable(&b, Leaderboard(category, 0))
	res.Write(b.String())
}

func entryHandler(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.Atoi(req.GetVar("id"))
	var b strings.Builder
	entry := GetEntry(id)
	if err != nil || entry == nil {
		b.WriteString("# Entry not found\n\n[Home](:)\n")
		res.Write(b.String())
		return
	}

	b.WriteString(ufmt.Sprintf("# %s\n\n", clean(entry.Name)))
	b.WriteString(ufmt.Sprintf("- Realm: `%s`\n", clean(entry.RealmPath)))
	b.WriteString(ufmt.Sprintf("- Category: [%s](:c/%s)\n", entry.Category, entry.Category))
	b.WriteString(ufmt.Sprintf("- Owner: `%s`\n", entry.Owner.String()))
	b.WriteString(ufmt.Sprintf("- Rating: %s from %d rating(s), %d with reviews\n",
		starsText(AverageX100(entry.ID)), entry.RatingCount, entry.ReviewCount))
	b.WriteString(ufmt.Sprintf("- Leaderboard score: %s\n", scoreText(smoothed(entry))))
	if entry.Description != "" {
		b.WriteString(ufmt.Sprintf("\n%s\n", clean(entry.Description)))
	}
	b.WriteString(ufmt.Sprintf("\n[Rate this realm]($help&func=Rate&entryID=%d) · [Home](:)\n", entry.ID))

	b.WriteString("\n## Reviews\n\n")
	views := RatingsOf(entry.ID)
	if len(views) == 0 {
		b.WriteString("No ratings yet. Be the first to try it and report back.\n")
	}
	for _, v := range views {
		b.WriteString(ufmt.Sprintf("- %s by `%s`", starsText(v.Stars*100), v.Rater))
		if v.Review != "" {
			b.WriteString(ufmt.Sprintf(": %s", clean(v.Review)))
		}
		b.WriteString("\n")
	}
	res.Write(b.String())
}

func writeEntryTable(b *strings.Builder, ids []int) {
	if len(ids) == 0 {
		b.WriteString("Nothing here yet.\n")
		return
	}
	b.WriteString("| # | Realm | Category | Score | Ratings |\n")
	b.WriteString("|---|-------|----------|-------|---------|\n")
	for i, id := range ids {
		e := GetEntry(id)
		if e == nil {
			continue
		}
		b.WriteString(ufmt.Sprintf("| %d | [%s](:e/%d) | %s | %s | %d |\n",
			i+1, clean(e.Name), e.ID, e.Category, scoreText(smoothed(e)), e.RatingCount))
	}
}

// starsText renders an average (x100) as e.g. "4.50/5".
func starsText(avgX100 int) string {
	if avgX100 == 0 {
		return "unrated"
	}
	return scoreText(avgX100) + "/5"
}

func scoreText(x100 int) string {
	whole := x100 / 100
	frac := x100 % 100
	fs := strconv.Itoa(frac)
	if frac < 10 {
		fs = "0" + fs
	}
	return strconv.Itoa(whole) + "." + fs
}

// clean strips characters that would break the markdown layout or
// smuggle links into rendered pages.
func clean(s string) string {
	r := strings.NewReplacer(
		"\n", " ", "\r", " ", "|", "/", "[", "(", "]", ")", "<", "(", ">", ")",
	)
	return r.Replace(s)
}
