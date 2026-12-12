// Package lumalantern is Luma Lantern: a daily-episode streak board for
// independent creators on Gno.land.
//
// I publish a short animated episode every day. The hard part is not one
// episode, it is not breaking the chain. This realm makes that chain public
// and checkable: a creator registers a series, publishes at most one
// episode per UTC day (title, public link, and a content hash so the
// episode cannot quietly be swapped later), and the realm tracks the
// current streak and the best streak. Viewers light a lantern on an
// episode they liked, once per address per episode, and cannot light
// their own series. The Render page is the dashboard: series ranked by
// lanterns, then streak.
//
// No money moves through this realm. Lanterns are a signal, not a token.
package lumalantern

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"
)

const (
	maxNameLen  = 60
	maxGenreLen = 40
	maxTitleLen = 90
	maxLinkLen  = 200
	minHashLen  = 8
	maxHashLen  = 128
	secondsDay  = int64(86400)
)

type Series struct {
	ID         int
	Owner      address
	Name       string
	Genre      string
	Episodes   int
	Lanterns   int
	Streak     int
	BestStreak int
	LastDay    int64 // UTC day number (unix/86400) of last episode, 0 = none
	CreatedAt  int64
}

type Episode struct {
	ID        int
	SeriesID  int
	Number    int // 1-based episode number inside its series
	Title     string
	Link      string
	Hash      string
	Day       int64
	Height    int64
	Lanterns  int
	Published int64
}

var (
	pkgPath     string
	seriesList  []*Series
	episodeList []*Episode
	// lanternVotes keys are "<episodeID>:<address>", value always true.
	// A plain map is fine here: we only look keys up, never iterate it,
	// so iteration order can never affect state.
	lanternVotes = map[string]bool{}
)

func init(cur realm) {
	pkgPath = cur.PkgPath()
}

func today() int64 {
	return time.Now().Unix() / secondsDay
}

func caller(cur realm) address {
	addr := cur.Previous().Address()
	if !addr.IsValid() {
		panic("lumalantern: invalid caller")
	}
	return addr
}

func clean(field, value string, maxLen int) string {
	value = strings.TrimSpace(value)
	if value == "" {
		panic("lumalantern: " + field + " is required")
	}
	if len(value) > maxLen {
		panic("lumalantern: " + field + " is too long")
	}
	if strings.Contains(value, "\n") || strings.Contains(value, "|") {
		panic("lumalantern: " + field + " must not contain a newline or |")
	}
	return value
}

// esc neutralises markdown/link syntax in user-supplied text before it
// goes into Render output, so a title cannot break out of its link text
// or inject a fake link.
func esc(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"[", "\\[", "]", "\\]",
		"(", "\\(", ")", "\\)",
		"<", "&lt;", ">", "&gt;",
		"`", "'",
	)
	return r.Replace(s)
}

func findSeries(id int) *Series {
	for _, s := range seriesList {
		if s.ID == id {
			return s
		}
	}
	return nil
}

func findEpisode(id int) *Episode {
	for _, e := range episodeList {
		if e.ID == id {
			return e
		}
	}
	return nil
}

// RegisterSeries creates a series owned by the caller and returns its ID.
func RegisterSeries(cur realm, name, genre string) int {
	return registerSeries(caller(cur), name, genre)
}

func registerSeries(owner address, name, genre string) int {
	name = clean("name", name, maxNameLen)
	genre = clean("genre", genre, maxGenreLen)
	for _, s := range seriesList {
		if strings.EqualFold(s.Name, name) {
			panic("lumalantern: a series with that name already exists")
		}
	}
	s := &Series{
		ID:        len(seriesList) + 1,
		Owner:     owner,
		Name:      name,
		Genre:     genre,
		CreatedAt: time.Now().Unix(),
	}
	seriesList = append(seriesList, s)
	chain.Emit("RegisterSeries", "id", strconv.Itoa(s.ID), "owner", string(owner), "name", name)
	return s.ID
}

// PublishEpisode records today's episode for a series the caller owns.
// One episode per UTC day: publishing again the same day panics, and a
// missed day resets the streak to 1 on the next publish.
func PublishEpisode(cur realm, seriesID int, title, link, contentHash string) int {
	return publishEpisodeAt(caller(cur), seriesID, title, link, contentHash, today())
}

func publishEpisodeAt(owner address, seriesID int, title, link, contentHash string, day int64) int {
	s := findSeries(seriesID)
	if s == nil {
		panic("lumalantern: series not found")
	}
	if s.Owner != owner {
		panic("lumalantern: only the series owner can publish")
	}
	title = clean("title", title, maxTitleLen)
	link = clean("link", link, maxLinkLen)
	if !strings.HasPrefix(link, "https://") {
		panic("lumalantern: link must start with https://")
	}
	contentHash = clean("contentHash", contentHash, maxHashLen)
	if len(contentHash) < minHashLen {
		panic("lumalantern: contentHash is too short")
	}
	if s.LastDay == day {
		panic("lumalantern: already published today, come back tomorrow")
	}
	if s.LastDay == day-1 {
		s.Streak++
	} else {
		s.Streak = 1
	}
	if s.Streak > s.BestStreak {
		s.BestStreak = s.Streak
	}
	s.LastDay = day
	s.Episodes++
	ep := &Episode{
		ID:        len(episodeList) + 1,
		SeriesID:  seriesID,
		Number:    s.Episodes,
		Title:     title,
		Link:      link,
		Hash:      contentHash,
		Day:       day,
		Height:    runtime.ChainHeight(),
		Published: time.Now().Unix(),
	}
	episodeList = append(episodeList, ep)
	chain.Emit("PublishEpisode", "series", strconv.Itoa(seriesID),
		"episode", strconv.Itoa(ep.ID), "number", strconv.Itoa(ep.Number),
		"streak", strconv.Itoa(s.Streak))
	return ep.ID
}

// LightLantern lets a viewer mark an episode they liked. One lantern per
// address per episode, and creators cannot light their own series.
func LightLantern(cur realm, episodeID int) int {
	return lightLantern(caller(cur), episodeID)
}

func lightLantern(voter address, episodeID int) int {
	ep := findEpisode(episodeID)
	if ep == nil {
		panic("lumalantern: episode not found")
	}
	s := findSeries(ep.SeriesID)
	if s != nil && s.Owner == voter {
		panic("lumalantern: you cannot light your own series")
	}
	key := strconv.Itoa(episodeID) + ":" + string(voter)
	if lanternVotes[key] {
		panic("lumalantern: lantern already lit for this episode")
	}
	lanternVotes[key] = true
	ep.Lanterns++
	if s != nil {
		s.Lanterns++
	}
	chain.Emit("LightLantern", "episode", strconv.Itoa(episodeID), "voter", string(voter))
	return ep.Lanterns
}

// SeriesCount returns how many series are registered.
func SeriesCount() int { return len(seriesList) }

// EpisodeCount returns how many episodes have been published in total.
func EpisodeCount() int { return len(episodeList) }

// SeriesStats returns one series as a pipe-separated line, handy for
// gnokey qeval and for other realms or dashboards reading this board.
// Format: id|name|genre|owner|episodes|lanterns|streak|bestStreak|lastDay
func SeriesStats(id int) string {
	s := findSeries(id)
	if s == nil {
		return "not found"
	}
	return strconv.Itoa(s.ID) + "|" + s.Name + "|" + s.Genre + "|" +
		string(s.Owner) + "|" + strconv.Itoa(s.Episodes) + "|" +
		strconv.Itoa(s.Lanterns) + "|" + strconv.Itoa(s.Streak) + "|" +
		strconv.Itoa(s.BestStreak) + "|" + strconv.FormatInt(s.LastDay, 10)
}

// ranked returns series sorted by lanterns desc, then streak desc, then
// episodes desc. Bubble sort on a copy: the board is small and this keeps
// the ordering rule obvious and deterministic.
func ranked() []*Series {
	out := make([]*Series, len(seriesList))
	copy(out, seriesList)
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if less(out[j], out[i]) {
				out[i], out[j] = out[j], out[i]
			}
		}
	}
	return out
}

func less(a, b *Series) bool {
	if a.Lanterns != b.Lanterns {
		return a.Lanterns > b.Lanterns
	}
	if a.Streak != b.Streak {
		return a.Streak > b.Streak
	}
	if a.Episodes != b.Episodes {
		return a.Episodes > b.Episodes
	}
	return a.ID < b.ID
}

// Render is the public dashboard on gnoweb.
// "" = leaderboard, "s/<id>" = one series with its episodes, "help" = usage.
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(path, "s/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "s/"))
		if err != nil {
			return "# Luma Lantern\n\nUnknown series.\n"
		}
		return renderSeries(id)
	}
	return renderBoard()
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# Luma Lantern\n\n")
	b.WriteString("A daily-episode streak board for independent creators. ")
	b.WriteString("One episode per UTC day, streak tracked on-chain, ")
	b.WriteString("viewers light a lantern on episodes they liked. ")
	b.WriteString("No token, no money in the realm, just proof you showed up.\n\n")
	b.WriteString("Series: " + strconv.Itoa(len(seriesList)) +
		" | Episodes: " + strconv.Itoa(len(episodeList)) + "\n\n")
	if len(seriesList) == 0 {
		b.WriteString("No series yet. Be the first: call `RegisterSeries` ")
		b.WriteString("from the Actions tab, then publish episode 1 today.\n")
		return b.String()
	}
	b.WriteString("| # | Series | Genre | Episodes | Streak | Best | Lanterns |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	for i, s := range ranked() {
		b.WriteString("| " + strconv.Itoa(i+1) + " | [" + esc(s.Name) + "](?path=s/" +
			strconv.Itoa(s.ID) + ") | " + esc(s.Genre) + " | " +
			strconv.Itoa(s.Episodes) + " | " + strconv.Itoa(s.Streak) +
			" | " + strconv.Itoa(s.BestStreak) + " | " +
			strconv.Itoa(s.Lanterns) + " |\n")
	}
	b.WriteString("\nRealm: `" + pkgPath + "`\n")
	return b.String()
}

func renderSeries(id int) string {
	s := findSeries(id)
	if s == nil {
		return "# Luma Lantern\n\nSeries not found.\n"
	}
	var b strings.Builder
	b.WriteString("# " + esc(s.Name) + "\n\n")
	b.WriteString("Genre: " + esc(s.Genre) + " | Owner: `" + string(s.Owner) + "`\n\n")
	b.WriteString("Episodes: " + strconv.Itoa(s.Episodes) +
		" | Current streak: " + strconv.Itoa(s.Streak) + " day(s)" +
		" | Best streak: " + strconv.Itoa(s.BestStreak) +
		" | Lanterns: " + strconv.Itoa(s.Lanterns) + "\n\n")
	// Newest episode first.
	for i := len(episodeList) - 1; i >= 0; i-- {
		ep := episodeList[i]
		if ep.SeriesID != id {
			continue
		}
		b.WriteString("- Ep." + strconv.Itoa(ep.Number) + " [" + esc(ep.Title) +
			"](" + ep.Link + ") - lanterns: " + strconv.Itoa(ep.Lanterns) +
			", hash `" + esc(ep.Hash) + "`, block " +
			strconv.FormatInt(ep.Height, 10) + "\n")
	}
	b.WriteString("\n[Back to the board](?path=)\n")
	return b.String()
}

func renderHelp() string {
	path := pkgPath
	if path == "" {
		path = "gno.land/r/<your-g1-address>/lumalantern"
	}
	return "# Luma Lantern - how to use\n\n" +
		"1. `RegisterSeries(name, genre)` creates your series.\n" +
		"2. `PublishEpisode(seriesID, title, link, contentHash)` once per UTC day. " +
		"The hash pins the episode file you published, so it cannot be swapped quietly.\n" +
		"3. Viewers call `LightLantern(episodeID)`, once per address, never on their own series.\n\n" +
		"Example with gnokey:\n\n" +
		"```\n" +
		"gnokey maketx call -pkgpath \"" + path + "\" -func RegisterSeries " +
		"-args 'My Series' -args 'fantasy shorts' " +
		"-gas-fee 10000ugnot -gas-wanted 10000000 " +
		"-chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n" +
		"```\n"
}
