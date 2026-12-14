package radar

import (
	"chain"
	"chain/runtime"
	rtunsafe "chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	pradar "gno.land/p/g1dklunmu9ut9e7zydgfu07w5xythg767p6g2p7j/radar/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	MaxWatches                = 200
	MaxPerCaller              = 20
	MaxPathLen                = 128
	MaxURLLen                 = 200
	MaxUpdatesPerPathPerMonth = 20
	PageSize                  = 25
	MaxRenderSnaps            = 10
	MaxDaysQuery              = 100
)

// StoredSnapshot pairs a canonical Snapshot with its on-chain SHA-256 hash.
type StoredSnapshot struct {
	Snap pradar.Snapshot
	Hash string
}

// Update is a self-reported release or public project update logged by a realm owner.
type Update struct {
	Kind   string
	URL    string
	Height int64
	Month  string
}

// MonthCounts tracks self-reported releases and updates for a single YYYY-MM month.
type MonthCounts struct {
	Releases int
	Updates  int
}

// WatchEntry holds the on-chain tracking state for one watched realm path.
type WatchEntry struct {
	ID            int
	Path          string
	AddedBy       address
	AddedAtHeight int64
	Snaps         *avl.Tree // zero-padded day -> *StoredSnapshot
	LastDay       int64     // -1 when no snapshot has been posted yet
	LastHash      string    // starts as pradar.GenesisHash
	Updates       *avl.Tree // "YYYY-MM|0001" -> *Update
	Counts        *avl.Tree // "YYYY-MM" -> *MonthCounts
}

var (
	admin         address
	keeper        address
	nextID        int
	watchesByPath *avl.Tree // path -> *WatchEntry
	watchesByID   *avl.Tree // zero-padded id -> *WatchEntry
	perCaller     *avl.Tree // address string -> int
)

func init(cur realm) {
	admin = cur.Previous().Address()
	keeper = admin
	nextID = 1
	watchesByPath = avl.NewTree()
	watchesByID = avl.NewTree()
	perCaller = avl.NewTree()
}

func requireDirectUserCall(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("unauthorized: realm handle must be current")
	}
	if !rlm.Previous().IsUserCall() {
		panic("unauthorized: must be a direct user call")
	}
	if len(rtunsafe.OriginSend()) > 0 {
		panic("rejected: Retention Radar does not accept coins; retry with empty send")
	}
	return rlm.Previous().Address()
}

// Watch registers a realm path for daily retention tracking and returns its watch ID.
func Watch(cur realm, path string) int {
	caller := requireDirectUserCall(0, cur)

	if err := pradar.ValidatePath(path); err != nil {
		panic(err.Error())
	}
	if watchesByPath.Has(path) {
		panic("watch rejected: path is already watched: " + path)
	}
	if watchesByPath.Size() >= MaxWatches {
		panic("watch rejected: maximum watch limit reached (" + strconv.Itoa(MaxWatches) + ")")
	}

	callerKey := caller.String()
	callerCount := 0
	if v := perCaller.Get(callerKey); v != nil {
		callerCount = v.(int)
	}
	if caller != admin && caller != keeper && callerCount >= MaxPerCaller {
		panic("watch rejected: caller limit reached (" + strconv.Itoa(MaxPerCaller) + " realms per address)")
	}

	id := nextID
	nextID++

	w := &WatchEntry{
		ID:            id,
		Path:          path,
		AddedBy:       caller,
		AddedAtHeight: runtime.ChainHeight(),
		Snaps:         avl.NewTree(),
		LastDay:       -1,
		LastHash:      pradar.GenesisHash,
		Updates:       avl.NewTree(),
		Counts:        avl.NewTree(),
	}

	watchesByPath.Set(path, w)
	watchesByID.Set(padInt(id, 6), w)
	perCaller.Set(callerKey, callerCount+1)

	chain.Emit(
		"Watched",
		"id", strconv.Itoa(id),
		"path", path,
		"caller", callerKey,
	)

	return id
}

// LogUpdate records a self-reported "release" or "update" URL for a personal-namespace realm.
func LogUpdate(cur realm, path, kind, url string) {
	caller := requireDirectUserCall(0, cur)

	w := getWatchByPath(path)
	if w == nil {
		panic("update rejected: path is not watched: " + path)
	}
	if kind != "release" && kind != "update" {
		panic("update rejected: kind must be \"release\" or \"update\"")
	}

	ownerNS, isPersonal := personalNamespaceOwner(path)
	if !isPersonal {
		panic("only personal namespaces are supported in v1")
	}
	if caller.String() != ownerNS {
		panic("unauthorized: only the realm owner (" + ownerNS + ") can log updates for this path")
	}

	if msg := validateURL(url); msg != "" {
		panic(msg)
	}

	month := currentUTCMonth()
	mc := getMonthCounts(w, month)
	totalThisMonth := mc.Releases + mc.Updates
	if totalThisMonth >= MaxUpdatesPerPathPerMonth {
		panic("update rejected: monthly limit reached (" + strconv.Itoa(MaxUpdatesPerPathPerMonth) + " updates per realm per month)")
	}

	seq := totalThisMonth + 1
	upd := &Update{
		Kind:   kind,
		URL:    url,
		Height: runtime.ChainHeight(),
		Month:  month,
	}
	w.Updates.Set(month+"|"+padInt(seq, 4), upd)

	if kind == "release" {
		mc.Releases++
	} else {
		mc.Updates++
	}
	w.Counts.Set(month, mc)

	chain.Emit(
		"UpdateLogged",
		"path", path,
		"kind", kind,
		"url", url,
		"month", month,
		"caller", caller.String(),
	)
}

// PostSnapshot appends a new daily snapshot to the realm's on-chain hash chain (keeper only).
func PostSnapshot(cur realm, path string, day int64, users, directTxs, mau int) string {
	caller := requireDirectUserCall(0, cur)
	if caller != keeper {
		panic("unauthorized: only the keeper can post snapshots")
	}

	w := getWatchByPath(path)
	if w == nil {
		panic("snapshot rejected: path is not watched: " + path)
	}
	if day < 0 {
		panic("snapshot rejected: day (" + strconv.FormatInt(day, 10) + ") cannot be negative")
	}

	today := currentUTCDay()
	if day > today {
		panic("snapshot rejected: day (" + strconv.FormatInt(day, 10) + ") cannot be in the future (today is " + strconv.FormatInt(today, 10) + ")")
	}

	var prev *pradar.Snapshot
	if w.LastDay >= 0 {
		if v := w.Snaps.Get(padDay(w.LastDay)); v != nil {
			s := v.(*StoredSnapshot).Snap
			prev = &s
		}
	}

	next := pradar.Snapshot{
		Path:      path,
		Day:       day,
		Users:     users,
		DirectTxs: directTxs,
		MAU:       mau,
		PrevHash:  w.LastHash,
	}

	if err := pradar.CheckInvariants(prev, next); err != nil {
		panic(err.Error())
	}

	hash := pradar.Hash(next)
	w.Snaps.Set(padDay(day), &StoredSnapshot{
		Snap: next,
		Hash: hash,
	})
	w.LastDay = day
	w.LastHash = hash

	chain.Emit(
		"SnapshotPosted",
		"path", path,
		"day", strconv.FormatInt(day, 10),
		"users", strconv.Itoa(users),
		"txs", strconv.Itoa(directTxs),
		"mau", strconv.Itoa(mau),
		"hash", hash,
	)

	return hash
}

// SetKeeper updates the keeper address authorized to post daily snapshots (admin only).
func SetKeeper(cur realm, addr address) {
	caller := requireDirectUserCall(0, cur)
	if caller != admin {
		panic("unauthorized: only admin can change keeper")
	}
	if addr == "" {
		panic("invalid keeper address: address cannot be empty")
	}
	keeper = addr
	chain.Emit("KeeperUpdated", "keeper", addr.String())
}

// Latest returns a JSON object for the watched realm's latest snapshot and current-month reported counts.
// Returns "{}" if the path is not watched.
func Latest(path string) string {
	w := getWatchByPath(path)
	if w == nil {
		return "{}"
	}

	day := w.LastDay
	users := 0
	txs := 0
	mau := 0
	hash := ""

	if w.LastDay >= 0 {
		if v := w.Snaps.Get(padDay(w.LastDay)); v != nil {
			ss := v.(*StoredSnapshot)
			users = ss.Snap.Users
			txs = ss.Snap.DirectTxs
			mau = ss.Snap.MAU
			hash = ss.Hash
		}
	}

	mc := getMonthCounts(w, currentUTCMonth())

	return `{"id":` + strconv.Itoa(w.ID) +
		`,"path":"` + jsonEscape(w.Path) +
		`","day":` + strconv.FormatInt(day, 10) +
		`,"users":` + strconv.Itoa(users) +
		`,"txs":` + strconv.Itoa(txs) +
		`,"mau":` + strconv.Itoa(mau) +
		`,"hash":"` + jsonEscape(hash) +
		`","releases":` + strconv.Itoa(mc.Releases) +
		`,"updates":` + strconv.Itoa(mc.Updates) + `}`
}

// SnapshotJSON returns the JSON representation of one stored snapshot, including prevHash and hash.
// Returns "{}" if the path is not watched or the day does not exist.
func SnapshotJSON(path string, day int64) string {
	w := getWatchByPath(path)
	if w == nil || day < 0 {
		return "{}"
	}
	v := w.Snaps.Get(padDay(day))
	if v == nil {
		return "{}"
	}
	ss := v.(*StoredSnapshot)
	return `{"path":"` + jsonEscape(ss.Snap.Path) +
		`","day":` + strconv.FormatInt(ss.Snap.Day, 10) +
		`,"users":` + strconv.Itoa(ss.Snap.Users) +
		`,"txs":` + strconv.Itoa(ss.Snap.DirectTxs) +
		`,"mau":` + strconv.Itoa(ss.Snap.MAU) +
		`,"prevHash":"` + jsonEscape(ss.Snap.PrevHash) +
		`","hash":"` + jsonEscape(ss.Hash) + `"}`
}

// SnapshotDaysJSON returns a JSON array of stored snapshot days (ascending) for a watched path.
func SnapshotDaysJSON(path string, offset, limit int) string {
	w := getWatchByPath(path)
	if w == nil {
		return "[]"
	}
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > MaxDaysQuery {
		limit = MaxDaysQuery
	}

	var b strings.Builder
	b.WriteByte('[')
	first := true
	w.Snaps.IterateByOffset(offset, limit, func(_ string, value any) bool {
		ss := value.(*StoredSnapshot)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(strconv.FormatInt(ss.Snap.Day, 10))
		return false
	})
	b.WriteByte(']')
	return b.String()
}

// ListJSON returns up to 25 watched realms for the given 1-based page as a JSON array.
func ListJSON(page int) string {
	if page < 1 {
		page = 1
	}
	offset := (page - 1) * PageSize

	var b strings.Builder
	b.WriteByte('[')
	first := true
	watchesByID.IterateByOffset(offset, PageSize, func(_ string, value any) bool {
		w := value.(*WatchEntry)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":`)
		b.WriteString(strconv.Itoa(w.ID))
		b.WriteString(`,"path":"`)
		b.WriteString(jsonEscape(w.Path))
		b.WriteString(`"}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

// Count returns the total number of watched realms.
func Count() int {
	return watchesByPath.Size()
}

// ---- internal helpers ----

func getWatchByPath(path string) *WatchEntry {
	v := watchesByPath.Get(path)
	if v == nil {
		return nil
	}
	return v.(*WatchEntry)
}

func getWatchByID(id int) *WatchEntry {
	if id <= 0 {
		return nil
	}
	v := watchesByID.Get(padInt(id, 6))
	if v == nil {
		return nil
	}
	return v.(*WatchEntry)
}

func getMonthCounts(w *WatchEntry, month string) *MonthCounts {
	v := w.Counts.Get(month)
	if v == nil {
		return &MonthCounts{}
	}
	return v.(*MonthCounts)
}

func currentUTCDay() int64 {
	return time.Now().UTC().Unix() / 86400
}

func currentUTCMonth() string {
	return time.Now().UTC().Format("2006-01")
}

func personalNamespaceOwner(path string) (string, bool) {
	const prefix = "gno.land/r/"
	if !strings.HasPrefix(path, prefix) {
		return "", false
	}
	rest := path[len(prefix):]
	slash := strings.IndexByte(rest, '/')
	if slash <= 0 {
		return "", false
	}
	ns := rest[:slash]
	if len(ns) != 40 || !strings.HasPrefix(ns, "g1") {
		return "", false
	}
	for i := 2; i < len(ns); i++ {
		c := ns[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
			return "", false
		}
	}
	return ns, true
}

func validateURL(url string) string {
	if len(url) == 0 {
		return "update rejected: URL is empty; provide an https:// link"
	}
	if len(url) > MaxURLLen {
		return "update rejected: URL exceeds maximum length of " + strconv.Itoa(MaxURLLen) + " characters"
	}
	if !strings.HasPrefix(url, "https://") || len(url) <= len("https://") {
		return "update rejected: URL must start with https://"
	}
	for i := 0; i < len(url); i++ {
		if url[i] <= 32 || url[i] == '"' || url[i] == '\\' {
			return "update rejected: URL contains invalid characters"
		}
	}
	return ""
}

func padInt(n, width int) string {
	s := strconv.Itoa(n)
	if len(s) >= width {
		return s
	}
	return strings.Repeat("0", width-len(s)) + s
}

func padDay(day int64) string {
	s := strconv.FormatInt(day, 10)
	const width = 10
	if len(s) >= width {
		return s
	}
	return strings.Repeat("0", width-len(s)) + s
}

func jsonEscape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}
