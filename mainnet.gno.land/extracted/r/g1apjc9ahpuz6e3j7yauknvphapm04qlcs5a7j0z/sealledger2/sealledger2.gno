// Package sealledger2 is "The First Seal" ledger (v2: daily caps, 48 h challenge window, public voids, team wallets kept out of the race) of Echo Sealer: The First Seal,
// a 2D monster-sealing RPG for the browser (Godot 4). Play: https://echosealer.itch.io/echo-sealer
//
// When a player seals an Echo in the game, they can sign Seal(species, level, place) in Adena.
// The first address ever to record a species becomes its permanent First Sealer (the next
// FirstN-1 are kept as runners-up). It is a world-wide race over the 99 species of the dex.
// Boss clears can be recorded with RecordClear(boss); the first clear of each boss is kept too.
// Render(path) shows the race: "" (home), "species/<id>", "player/<addr>".
//
// Honest note: levels, places and clears are reported by the game client; the chain cannot see
// the battle. Guards: only known species ids, one seal per address per block, MaxSeals per address,
// and only an address's first seal of a species counts toward the race and rankings.
//
// 한국어 메모: 첫 봉인자 경쟁. 값은 게임이 보낸 것이라 믿을 수 없는 부분이 있어, 종마다 주소 하나는 한 번만 순위에 셈.
package sealledger2

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	FirstN    = 3      // 종마다 남기는 앞선 봉인자 수 (1번 = First Sealer)
	MaxLevel  = 999    // 받는 레벨 상한
	MaxTag    = 32     // place·boss id 최대 길이
	MaxSeals  = 10_000 // 한 주소가 기록할 수 있는 봉인 수 (가스·저장 상한)
	MaxBosses = 64     // 한 주소가 기록할 수 있는 보스 수
	LatestN   = 20     // 최근 봉인 목록 길이
	TopN      = 10     // 수집가 순위표 길이
	BossCap   = 64     // 첫 격파 표에 오르는 보스 수 상한

	PlayURL = "https://echosealer.itch.io/echo-sealer"
	RepoURL = "https://github.com/Basco7321/echo-sealer-gno"
)

var (
	ErrSpecies = errors.New("unknown species")
	ErrLevel   = errors.New("invalid level")
	ErrTag     = errors.New("invalid place or boss id")
	ErrRate    = errors.New("one record per block, try again")
	ErrFull    = errors.New("record limit reached")
)

type record struct {
	addr   string
	sp     string
	level  int
	place  string
	height int64
	at     int64
	serial int
}

var (
	index   = map[string]int{}      // 종 id → 도감 순서
	firsts  = map[string][]record{} // 종 id → 앞선 봉인자 (FirstN 까지)
	counts  = map[string]int{}      // 종 id → 기록된 봉인 수
	mine    = map[string][]string{} // 주소 → 처음 기록한 종 (순서대로)
	firstAt = map[string]record{}   // 주소|종 → 그 주소의 첫 기록
	nseals  = map[string]int{}      // 주소 → 기록한 봉인 수
	lastH   = map[string]int64{}    // 주소 → 마지막으로 기록한 블록
	bosses  = map[string][]string{} // 주소 → 격파 기록한 보스
	clears  = map[string]record{}   // 보스 → 첫 격파 (sp 칸에 보스 id)
	bossIDs = []string{}            // 첫 격파 순서
	top     = []string{}            // 종 수 순 상위 TopN 주소
	latest  = []record{}            // 최근 LatestN 봉인
	serial  = 0                     // 전체 봉인 번호
	nclears = 0                     // 전체 격파 기록 수
)

func init() {
	for i, s := range species {
		index[s[0]] = i
	}
}

func nameOf(sp string) string {
	if i, ok := index[sp]; ok {
		return species[i][1]
	}
	return sp
}

// tag: place·boss id 는 소문자·숫자·_ 만 (마크다운·구분자 문제 없음)
func tag(s string, empty bool) error {
	if (s == "" && !empty) || len(s) > MaxTag {
		return ErrTag
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') {
			return ErrTag
		}
	}
	return nil
}

func rate(addr string, height int64) error {
	if h, ok := lastH[addr]; ok && h >= height {
		return ErrRate
	}
	lastH[addr] = height
	return nil
}

// seal: 기록하고 (번호, 이 종의 First Sealer 가 됐나) 를 돌려줌
func seal(addr, sp string, level int, place string, height, at int64) (int, bool, error) {
	if _, ok := index[sp]; !ok {
		return 0, false, ErrSpecies
	}
	if level < 1 || level > MaxLevel {
		return 0, false, ErrLevel
	}
	if err := tag(place, true); err != nil {
		return 0, false, err
	}
	if nseals[addr] >= MaxSeals {
		return 0, false, ErrFull
	}
	if err := daily(addr, at, "s", MaxSealsDay); err != nil {
		return 0, false, err
	}
	if err := rate(addr, height); err != nil {
		return 0, false, err
	}
	serial++
	r := record{addr, sp, level, place, height, at, serial}
	nseals[addr]++
	counts[sp]++
	latest = append(latest, r)
	if len(latest) > LatestN {
		latest = latest[1:]
	}
	k := addr + "|" + sp
	if _, seen := firstAt[k]; seen {
		return serial, false, nil // 같은 종을 또 봉인: 기록만 남고 경쟁에는 안 셈
	}
	if err := daily(addr, at, "n", MaxNewDay); err != nil {
		return serial, false, nil // 하루 새 종 상한을 넘음: 기록만 남고 경쟁에는 안 셈
	}
	firstAt[k] = r
	mine[addr] = append(mine[addr], sp)
	if team[addr] {
		return serial, false, nil // 팀 지갑: 기록은 남지만 첫 봉인사 경쟁·순위에는 안 들어감
	}
	rank(addr)
	first := len(firsts[sp]) == 0
	if len(firsts[sp]) < FirstN {
		firsts[sp] = append(firsts[sp], r)
	}
	return serial, first, nil
}

func recordClear(addr, boss string, height, at int64) (bool, error) {
	if err := tag(boss, false); err != nil {
		return false, err
	}
	for _, b := range bosses[addr] {
		if b == boss {
			return false, nil // 이미 기록함: 그대로
		}
	}
	if len(bosses[addr]) >= MaxBosses {
		return false, ErrFull
	}
	if err := daily(addr, at, "b", MaxClearsDay); err != nil {
		return false, err
	}
	if err := rate(addr, height); err != nil {
		return false, err
	}
	bosses[addr] = append(bosses[addr], boss)
	nclears++
	if _, ok := clears[boss]; ok || len(bossIDs) >= BossCap || team[addr] {
		return false, nil
	}
	clears[boss] = record{addr: addr, sp: boss, height: height, at: at}
	bossIDs = append(bossIDs, boss)
	return true, nil
}

// rank: 종 수가 늘어난 주소를 상위 TopN 표에 올림 (같으면 먼저 온 쪽이 위)
func rank(addr string) {
	i := len(top)
	for k, a := range top {
		if a == addr {
			i = k
		}
	}
	if i == len(top) {
		top = append(top, addr)
	}
	for i > 0 && len(mine[top[i-1]]) < len(mine[top[i]]) {
		top[i-1], top[i] = top[i], top[i-1]
		i--
	}
	if len(top) > TopN {
		top = top[:TopN]
	}
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func caller(cur realm) string { return cur.Previous().Address().String() }

// ---- 서명이 필요한 호출 (signed calls) ----

// Seal records that the signer sealed an Echo of species (dex id, e.g. "ash_wolf") at level in place.
// Returns the serial number. The first address to record a species is its First Sealer. 봉인 기록.
func Seal(cur realm, species string, level int, place string) int {
	runtime.AssertOriginCall()
	n, _, err := seal(caller(cur), species, level, place, runtime.ChainHeight(), time.Now().Unix())
	must(err)
	return n
}

// RecordClear records that the signer beat boss (game id, e.g. "narin"). Recording twice is a no-op. 보스 격파 기록.
func RecordClear(cur realm, boss string) {
	runtime.AssertOriginCall()
	_, err := recordClear(caller(cur), boss, runtime.ChainHeight(), time.Now().Unix())
	must(err)
}

// ---- 읽기 전용 (read-only, vm/qeval) ----

// FirstSealer returns "addr height unix" of the species' First Sealer, or "" if nobody yet.
func FirstSealer(species string) string {
	f := firsts[species]
	if len(f) == 0 {
		return ""
	}
	return f[0].addr + " " + strconv.FormatInt(f[0].height, 10) + " " + strconv.FormatInt(f[0].at, 10)
}

// SealedBy returns the species ids addr has recorded, comma separated (first-record order).
func SealedBy(addr string) string { return strings.Join(mine[addr], ",") }

// Stats returns "seals speciesDiscovered totalSpecies sealers clears".
func Stats() string {
	return strconv.Itoa(serial) + " " + strconv.Itoa(len(firsts)) + " " + strconv.Itoa(len(species)) + " " + strconv.Itoa(len(mine)) + " " + strconv.Itoa(nclears)
}

// ---- gnoweb 화면 (Render) ----

// Render shows the race. Paths: "" home · "species/<id>" · "player/<addr>".
func Render(path string) string {
	base := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	var body string
	switch {
	case path == "":
		body = renderHome(base)
	case strings.HasPrefix(path, "species/"):
		body = renderSpecies(base, strings.TrimPrefix(path, "species/"))
	case strings.HasPrefix(path, "player/"):
		body = renderPlayer(base, strings.TrimPrefix(path, "player/"))
	default:
		body = "## Page not found\n\n[Back to the ledger](" + base + ")\n"
	}
	return "# The First Seal — Echo Sealer seal ledger\n\n" + body +
		"\n---\n\n[Play the game](" + PlayURL + ") · [GitHub](" + RepoURL + ") · [Source](" + base + "$source) · Times are chain time, UTC.\n"
}

func renderHome(base string) string {
	s := "*Every Echo sealed in the game can be written here by the player's own wallet. " +
		"The first address to record a species becomes its **First Sealer**, forever.*\n\n" +
		"*에코를 처음 봉인해 기록한 주소가 그 종의 「첫 번째 봉인사」로 영원히 남습니다.*\n\n" +
		"**[▶ Play Echo Sealer](" + PlayURL + ")**\n\n" +
		"## Live stats\n\n| | |\n|---|---|\n" +
		"| Seals recorded | " + strconv.Itoa(serial) + " |\n" +
		"| Species discovered world-wide | " + strconv.Itoa(len(firsts)) + " / " + strconv.Itoa(len(species)) + " |\n" +
		"| Sealers | " + strconv.Itoa(len(mine)) + " |\n" +
		"| Boss clears recorded | " + strconv.Itoa(nclears) + " |\n\n" +
		"## First Sealers\n\n"
	rows := ""
	for _, sp := range species { // 도감 순서, 최대 99줄
		if f := firsts[sp[0]]; len(f) > 0 {
			rows += "| [" + sp[1] + "](" + base + ":species/" + sp[0] + ") | " + who(base, f[0].addr) + pend(f[0].at) + " | " + strconv.FormatInt(f[0].height, 10) + " | " + when(f[0].at) + " |\n"
		}
	}
	if rows == "" {
		s += "No species sealed yet. Be the first.\n\n"
	} else {
		s += "| Species | First Sealer | Block | Time |\n|---|---|---|---|\n" + rows + "\n"
	}
	s += "## Top collectors\n\n"
	if len(top) == 0 {
		s += "Nobody yet.\n\n"
	} else {
		s += "| Rank | Sealer | Species | Seals |\n|---|---|---|---|\n"
		for i, a := range top {
			s += "| " + strconv.Itoa(i+1) + " | " + who(base, a) + " | " + strconv.Itoa(len(mine[a])) + " / " + strconv.Itoa(len(species)) + " | " + strconv.Itoa(nseals[a]) + " |\n"
		}
		s += "\n"
	}
	s += "## Latest seals\n\n"
	if len(latest) == 0 {
		s += "None yet.\n\n"
	} else {
		s += "| # | Species | Lv | Place | Sealer | Block |\n|---|---|---|---|---|---|\n"
		for i := len(latest) - 1; i >= 0; i-- {
			r := latest[i]
			s += "| " + strconv.Itoa(r.serial) + " | [" + nameOf(r.sp) + "](" + base + ":species/" + r.sp + ") | " + strconv.Itoa(r.level) + " | " + r.place + " | " + who(base, r.addr) + " | " + strconv.FormatInt(r.height, 10) + " |\n"
		}
		s += "\n"
	}
	if len(bossIDs) > 0 {
		s += "## First boss clears\n\n| Boss | First clear | Block |\n|---|---|---|\n"
		for _, b := range bossIDs {
			c := clears[b]
			s += "| " + b + " | " + who(base, c.addr) + " | " + strconv.FormatInt(c.height, 10) + " |\n"
		}
		s += "\n"
	}
	return s + "## Try it on chain\n\n" +
		"- [Seal](" + base + "$help&func=Seal&species=dolkong&level=1&place=village): record a seal (the game fills this in for you)\n" +
		"- [RecordClear](" + base + "$help&func=RecordClear&boss=narin): record a boss clear\n" +
		"- [FirstSealer](" + base + "$help&func=FirstSealer&species=dolkong) · [Stats](" + base + "$help&func=Stats)\n\n" +
		"## Fair play\n\n" +
		"Levels, places and clears are reported by the game client, so treat them as claims. " +
		"Only known species ids are accepted, an address can write once per block, at most " + strconv.Itoa(MaxSealsDay) + " seals, " + strconv.Itoa(MaxNewDay) + " new species and " + strconv.Itoa(MaxClearsDay) + " boss clears a day, " +
		"and only an address's first seal of a species counts toward First Sealer and the rankings. " +
		"A First Sealer or first clear is **pending** for 48 hours: anyone can [Challenge](" + base + "$help&func=Challenge) it, and the admin can Void it in that window with a public reason. " +
		"Team wallets are marked (team) and do not take part in the race.\n" + renderDisputes()
}

func renderSpecies(base, sp string) string {
	i, ok := index[sp]
	if !ok {
		return "## Unknown species\n\n[Back to the ledger](" + base + ")\n"
	}
	s := "## #" + strconv.Itoa(i+1) + " " + species[i][1] + " (`" + sp + "`)\n\n" +
		"Seals recorded: " + strconv.Itoa(counts[sp]) + "\n\n"
	if len(firsts[sp]) == 0 {
		s += "Not sealed yet. The first to record it becomes its First Sealer.\n\n"
	} else {
		s += "| Order | Sealer | Lv | Place | Block | Time |\n|---|---|---|---|---|---|\n"
		for k, r := range firsts[sp] {
			o := strconv.Itoa(k + 1)
			if k == 0 {
				o = "**First Sealer**"
			}
			s += "| " + o + " | " + who(base, r.addr) + " | " + strconv.Itoa(r.level) + " | " + r.place + " | " + strconv.FormatInt(r.height, 10) + " | " + when(r.at) + " |\n"
		}
		s += "\n"
	}
	return s + "[Back to the ledger](" + base + ")\n"
}

func renderPlayer(base, addr string) string {
	if len(addr) > 64 {
		addr = addr[:64]
	}
	got := mine[addr]
	s := "## Sealer " + "`" + strings.ReplaceAll(addr, "`", "") + "`\n\n" +
		"Species: " + strconv.Itoa(len(got)) + " / " + strconv.Itoa(len(species)) + " · Seals: " + strconv.Itoa(nseals[addr]) + " · Bosses: " + strconv.Itoa(len(bosses[addr])) + "\n\n"
	if len(got) > 0 {
		s += "| Species | First sealed | Block | First Sealer? |\n|---|---|---|---|\n"
		for _, sp := range got {
			r := firstAt[addr+"|"+sp]
			mark := ""
			if f := firsts[sp]; len(f) > 0 && f[0].addr == addr {
				mark = "★"
			}
			s += "| [" + nameOf(sp) + "](" + base + ":species/" + sp + ") | Lv " + strconv.Itoa(r.level) + " | " + strconv.FormatInt(r.height, 10) + " | " + mark + " |\n"
		}
		s += "\n"
	}
	if len(bosses[addr]) > 0 {
		s += "Bosses cleared: " + strings.Join(bosses[addr], ", ") + "\n\n"
	}
	return s + "[Back to the ledger](" + base + ")\n"
}

func when(t int64) string { return time.Unix(t, 0).UTC().Format("2006-01-02 15:04") }

// who: 짧은 주소 + 그 주소 화면 링크
func who(base, a string) string {
	s := a
	if len(a) >= 14 {
		s = a[:8] + "…" + a[len(a)-4:]
	}
	t := ""
	if team[a] {
		t = " (team)"
	}
	return "[`" + s + "`](" + base + ":player/" + a + ")" + t
}
