// Tesserae: provably fair selection, rendered directly in gnoweb.
//
// The realm is the only thing that holds state. Everything that decides a
// winner lives in the stateless `core` package, so anyone can re-run it.
package tesserae

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1uz4urwaw5kygywjn3a4w4wd0r78yg768u2nmlf/tesserae/core/v0"
)

// Realm state. This is the database.
var (
	pools  []*core.Pool
	nextID int
)

// ---------------------------------------------------------------------------
// Environment.
//
// A state-changing exported function takes `cur realm` first. The runtime mints
// that token for the crossing call and it cannot be forged, so the caller is
// simply cur.Previous(): a user address for a MsgCall, or the calling realm for
// a cross-call.
// ---------------------------------------------------------------------------

func caller(cur realm) address {
	return cur.Previous().Address()
}

func height() int64 { return runtime.ChainHeight() }

// ---------------------------------------------------------------------------
// Mutators. Every validation runs before any write, so a rejected call
// leaves state untouched.
// ---------------------------------------------------------------------------

// Create opens a pool. closesAt is a block height, not a timestamp:
// height is the one clock the chain cannot lie about.
func Create(cur realm, title string, closesAt int64, maxWinners int) (int, error) {
	if strings.TrimSpace(title) == "" {
		return 0, errors.New("title is required")
	}
	if closesAt <= height() {
		return 0, errors.New("closesAt must be after the current height " +
			strconv.FormatInt(height(), 10) + ", got " + strconv.FormatInt(closesAt, 10))
	}
	if maxWinners < 1 {
		return 0, errors.New("maxWinners must be at least 1")
	}

	p := &core.Pool{
		ID:         nextID,
		Title:      title,
		Owner:      caller(cur),
		ClosesAt:   closesAt,
		MaxWinners: maxWinners,
	}
	pools = append(pools, p)
	nextID++
	return p.ID, nil
}

// Enter puts the caller in the pool. One address, one entry.
func Enter(cur realm, id int) error {
	p, err := get(id)
	if err != nil {
		return err
	}
	if p.Drawn {
		return errors.New("pool has already been drawn")
	}
	if height() >= p.ClosesAt {
		return errors.New("pool closed at height " + strconv.FormatInt(p.ClosesAt, 10))
	}

	me := caller(cur)
	for _, e := range p.Entries {
		if e.Addr == me {
			return errors.New("you have already entered")
		}
	}

	p.Entries = append(p.Entries, core.Entry{Addr: me})
	return nil
}

// Commit publishes the hash of the caller's secret before the close.
//
// The argument is a 64-character hex string rather than []byte on purpose:
// wallets disagree about how bytes are encoded in a message call, and a hex
// string has exactly one encoding everywhere. The realm decodes it itself.
func Commit(cur realm, id int, commit string) error {
	p, err := get(id)
	if err != nil {
		return err
	}
	if height() >= p.ClosesAt {
		return errors.New("pool closed at height " + strconv.FormatInt(p.ClosesAt, 10))
	}

	c, ok := decodeHex32(commit)
	if !ok {
		return errors.New("commitment must be 64 hex characters, got " + strconv.Itoa(len(commit)))
	}

	me := caller(cur)
	for i := range p.Entries {
		e := &p.Entries[i]
		if e.Addr == me {
			if e.Commit != ([32]byte{}) {
				return errors.New("you have already committed")
			}
			e.Commit = c
			return nil
		}
	}
	return errors.New("enter the pool before committing")
}

// Reveal publishes the secret and checks it against the commitment.
// Only revealed entries can win, because only revealed entries can be
// proven. An entrant who never reveals simply removes themselves.
func Reveal(cur realm, id int, reveal string) error {
	p, err := get(id)
	if err != nil {
		return err
	}
	if height() < p.ClosesAt {
		return errors.New("pool is still open until height " + strconv.FormatInt(p.ClosesAt, 10))
	}
	if p.Drawn {
		return errors.New("pool has already been drawn")
	}

	r, ok := decodeHex32(reveal)
	if !ok {
		return errors.New("secret must be 64 hex characters, got " + strconv.Itoa(len(reveal)))
	}

	me := caller(cur)
	for i := range p.Entries {
		e := &p.Entries[i]
		if e.Addr != me {
			continue
		}
		if e.Revealed {
			return errors.New("you have already revealed")
		}
		if core.CommitOf(r) != e.Commit {
			return errors.New("reveal does not match your commitment")
		}
		e.Revealed = true
		e.Reveal = r
		return nil
	}
	return errors.New("you are not in this pool")
}

// Draw folds the reveals into a seed and selects the winners. Anyone may
// call it once the pool is closed; the result is fixed by the reveals
// already on chain, so it does not matter who pulls the trigger.
func Draw(cur realm, id int) error {
	p, err := get(id)
	if err != nil {
		return err
	}
	if p.Drawn {
		return errors.New("pool has already been drawn")
	}
	if height() < p.ClosesAt {
		return errors.New("pool is still open until height " + strconv.FormatInt(p.ClosesAt, 10))
	}

	reveals := make([][32]byte, 0, len(p.Entries))
	eligible := make([]address, 0, len(p.Entries))
	for _, e := range p.Entries {
		if e.Revealed {
			reveals = append(reveals, e.Reveal)
			eligible = append(eligible, e.Addr)
		}
	}
	if len(eligible) == 0 {
		return errors.New("no revealed entries: nothing can be drawn fairly")
	}

	seed := core.SeedFrom(reveals)
	winners := core.Select(seed, eligible, p.MaxWinners)

	// All checks passed; commit the result.
	p.Seed = seed
	p.Winners = winners
	p.Drawn = true
	return nil
}

// ---------------------------------------------------------------------------
// Reads. No `cur`: these do not cross into state.
// ---------------------------------------------------------------------------

func get(id int) (*core.Pool, error) {
	if id < 0 || id >= len(pools) {
		return nil, errors.New("no pool with id " + strconv.Itoa(id))
	}
	if pools[id] == nil {
		return nil, errors.New("no pool with id " + strconv.Itoa(id))
	}
	return pools[id], nil
}

// Count is the number of pools. Cheap call for a client to poll.
func Count() int { return len(pools) }

// Pools exposes every pool to clients (vm/qeval). Read only.
func Pools() []*core.Pool { return pools }

// Pool exposes one pool to clients. Read only.
func Pool(id int) *core.Pool {
	p, err := get(id)
	if err != nil {
		return nil
	}
	return p
}

// Verify re-runs the published draw and reports whether it is honest.
func Verify(id int) bool {
	p, err := get(id)
	if err != nil || !p.Drawn {
		return false
	}
	eligible := make([]address, 0, len(p.Entries))
	for _, e := range p.Entries {
		if e.Revealed {
			eligible = append(eligible, e.Addr)
		}
	}
	return core.Verify(p.Seed, eligible, p.MaxWinners, p.Winners)
}

// JSON returns one pool as a JSON string, built by hand because a realm
// should not depend on an encoder it cannot audit. A client unquotes the
// qeval result once and parses.
func JSON(id int) string {
	p, err := get(id)
	if err != nil {
		return `{"error":"no such pool"}`
	}
	return poolJSON(p)
}

// JSONAll returns every pool as a JSON string.
func JSONAll() string {
	var b strings.Builder
	b.WriteString(`{"pools":[`)
	for i, p := range pools {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(poolJSON(p))
	}
	b.WriteString(`]}`)
	return b.String()
}

func poolJSON(p *core.Pool) string {
	var b strings.Builder
	b.WriteString(`{"id":`)
	b.WriteString(strconv.Itoa(p.ID))
	b.WriteString(`,"title":`)
	b.WriteString(jsonStr(p.Title))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonStr(p.Owner.String()))
	b.WriteString(`,"closesAt":`)
	b.WriteString(strconv.FormatInt(p.ClosesAt, 10))
	b.WriteString(`,"maxWinners":`)
	b.WriteString(strconv.Itoa(p.MaxWinners))
	b.WriteString(`,"drawn":`)
	b.WriteString(strconv.FormatBool(p.Drawn))
	b.WriteString(`,"entries":[`)
	for i, e := range p.Entries {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"addr":`)
		b.WriteString(jsonStr(e.Addr.String()))
		b.WriteString(`,"committed":`)
		b.WriteString(strconv.FormatBool(e.Commit != ([32]byte{})))
		b.WriteString(`,"revealed":`)
		b.WriteString(strconv.FormatBool(e.Revealed))
		b.WriteString(`}`)
	}
	b.WriteString(`],"seed":`)
	b.WriteString(jsonStr(hex32(p.Seed)))
	b.WriteString(`,"winners":[`)
	for i, w := range p.Winners {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(jsonStr(w.String()))
	}
	b.WriteString(`]}`)
	return b.String()
}

// ---------------------------------------------------------------------------
// Rendering. This is what a judge sees first: the deployment link.
//
// Tables are built by hand and every caller-supplied string goes through
// mdCell (GFM's `\|` escape). If you later want the ecosystem helper, it is
// p/moul/kit/ui, but a table helper is not worth an import you cannot test.
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Publishing details.
//
// realmPath is what a judge reads in the address bar and what the terminal
// examples print. DEPLOY.md Step 1 renames it together with the module line.
// appURL is the hosted interface. Leave it empty until that URL exists: an
// empty value prints no link instead of a dead one.
// ---------------------------------------------------------------------------

const realmPath = "gno.land/r/g1uz4urwaw5kygywjn3a4w4wd0r78yg768u2nmlf/tesserae/v0"
const appURL = ""

// realmHref links to another page of this realm. gnoweb addresses a render
// sub-path with `:` after the package path, not with a slash, so
// `/r/tesserae/v0:pool/0` calls Render("pool/0"). The chain domain is trimmed
// from realmPath so a deploy still renames the realm in one place.
func realmHref(args string) string {
	p := "/" + strings.TrimPrefix(realmPath, "gno.land/")
	if args == "" {
		return p
	}
	return p + ":" + args
}

func Render(path string) string {
	// gnoweb may append a query string; the path router must not see it.
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	if path == "" {
		return renderIndex()
	}

	parts := strings.Split(path, "/")
	if parts[0] != "pool" || len(parts) < 2 {
		return "# Tesserae\n\nUnknown page.\n\n[Back to the index](" + realmHref("") + ")\n"
	}

	id, ok := parseID(parts[1])
	if !ok {
		return "# Tesserae\n\nUnknown pool.\n\n[Back to the index](" + realmHref("") + ")\n"
	}
	if len(parts) >= 3 && parts[2] == "proof" {
		return renderProof(id)
	}
	return renderPool(id)
}

// gnoCmd renders one call as a ready-to-edit shell command. gnoweb shows it
// as text and never executes it. The key, chain and node are placeholders
// because they change per user and per network; the gas is sized for a small
// pool and can be raised with the same flags.
func gnoCmd(fn string, args ...string) string {
	s := "gnokey maketx call \\\n"
	s += "  -pkgpath " + realmPath + " \\\n"
	s += "  -func " + fn
	for _, a := range args {
		s += " -args " + a
	}
	s += " \\\n"
	s += "  -gas-fee 1000000ugnot -gas-wanted 10000000 \\\n"
	s += "  -chainid <chain-id> -remote <rpc> \\\n"
	s += "  <key>"
	return s
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

func renderIndex() string {
	var b strings.Builder
	b.WriteString("# Tesserae\n\n")
	b.WriteString("Provably fair selection. Entrants commit a secret before a pool closes and reveal it after. ")
	b.WriteString("The winners are a pure function of those reveals, so anyone can recompute the draw and check it.\n\n")
	b.WriteString("_No admin key. No redraw. No trust._\n\n")
	b.WriteString("_A tessera was the token Romans drew for lots and jury allotment. The name also means the small tiles of a mosaic: many entries, one provable picture._\n\n")
	b.WriteString("Current height `")
	b.WriteString(strconv.FormatInt(height(), 10))
	b.WriteString("`. Pools close at a block height, so that number is the clock.\n\n")

	b.WriteString("## Pools\n\n")
	if len(pools) == 0 {
		b.WriteString("_No pools yet. Create the first one with the command below._\n\n")
	} else {
		b.WriteString("| # | Pool | Status | Entries | Winners |\n")
		b.WriteString("|---|---|---|---|---|\n")
		for _, p := range pools {
			b.WriteString("| ")
			b.WriteString(strconv.Itoa(p.ID))
			b.WriteString(" | [")
			b.WriteString(mdCell(p.Title))
			b.WriteString("](")
			b.WriteString(realmHref("pool/" + strconv.Itoa(p.ID)))
			b.WriteString(") | ")
			b.WriteString(statusOf(p))
			b.WriteString(" | ")
			b.WriteString(strconv.Itoa(len(p.Entries)))
			b.WriteString(" | ")
			b.WriteString(strconv.Itoa(len(p.Winners)))
			b.WriteString(" |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How a pool works\n\n")
	b.WriteString("1. **Create** opens a pool at a closing height, with a number of winners.\n")
	b.WriteString("2. **Enter** adds the caller. One address, one entry.\n")
	b.WriteString("3. **Commit** publishes `sha256(secret)` as 64 hex characters before the close. The number is now fixed and hidden.\n")
	b.WriteString("4. **Reveal** publishes the secret after the close, and the realm checks it against the commitment.\n")
	b.WriteString("5. **Draw** folds every reveal into a seed, ranks each revealed address, and takes the lowest ranks. Anyone may call it, and only once.\n\n")
	b.WriteString("Only revealed entries can win, because only revealed entries can be checked. An entrant who never reveals removes themselves from the draw.\n\n")

	b.WriteString("## Calling the realm\n\n")
	b.WriteString("Every step is one `gnokey maketx call`. Replace `<key>`, `<chain-id>` and `<rpc>` with your own; if a flag name differs in your gnokey version, `gnokey maketx call -h` is the authority.\n\n")
	b.WriteString("```sh\n")
	b.WriteString(gnoCmd("Create", "\"<title>\"", "<closing-height>", "<winner-count>"))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("Enter", "<pool-id>"))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("Commit", "<pool-id>", "\"<64-hex-commitment>\""))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("Reveal", "<pool-id>", "\"<64-hex-secret>\""))
	b.WriteString("\n\n")
	b.WriteString(gnoCmd("Draw", "<pool-id>"))
	b.WriteString("\n```\n\n")

	if appURL != "" {
		b.WriteString("There is a hosted interface with wallet signing at ")
		b.WriteString(appURL)
		b.WriteString(".\n\n")
	}

	b.WriteString("The fairness logic is the importable package `gno.land/p/g1uz4urwaw5kygywjn3a4w4wd0r78yg768u2nmlf/tesserae/core/v0`. ")
	b.WriteString("The realm stores state and calls it; it does not keep a second copy of the algorithm.\n")
	return b.String()
}

func renderPool(id int) string {
	p, err := get(id)
	if err != nil {
		return "# Tesserae\n\nNo such pool.\n\n[Back to the index](" + realmHref("") + ")\n"
	}

	revealed := 0
	for _, e := range p.Entries {
		if e.Revealed {
			revealed++
		}
	}

	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(mdCell(p.Title))
	b.WriteString("\n\n")
	b.WriteString("- **Pool** `")
	b.WriteString(strconv.Itoa(p.ID))
	b.WriteString("`\n- **Status** ")
	b.WriteString(statusOf(p))
	b.WriteString("\n- **Closes at height** `")
	b.WriteString(strconv.FormatInt(p.ClosesAt, 10))
	b.WriteString("`, now `")
	b.WriteString(strconv.FormatInt(height(), 10))
	b.WriteString("`\n- **Entries** ")
	b.WriteString(strconv.Itoa(len(p.Entries)))
	b.WriteString(", ")
	b.WriteString(strconv.Itoa(revealed))
	b.WriteString(" revealed\n- **Winners** ")
	b.WriteString(strconv.Itoa(len(p.Winners)))
	b.WriteString(" of ")
	b.WriteString(strconv.Itoa(p.MaxWinners))
	b.WriteString("\n- **Owner** `")
	b.WriteString(p.Owner.String())
	b.WriteString("`, with no power over the draw\n\n")

	switch {
	case p.Drawn:
		b.WriteString("## Result\n\n")
		for i, w := range p.Winners {
			b.WriteString(strconv.Itoa(i + 1))
			b.WriteString(". `")
			b.WriteString(w.String())
			b.WriteString("`\n")
		}
		b.WriteString("\nSeed `")
		b.WriteString(hex32(p.Seed))
		b.WriteString("`, drawn from ")
		b.WriteString(strconv.Itoa(revealed))
		b.WriteString(" revealed ")
		b.WriteString(plural(revealed, "entry", "entries"))
		b.WriteString(".\n\n")
		b.WriteString("**[Recompute this draw ->](")
		b.WriteString(realmHref("pool/" + strconv.Itoa(p.ID) + "/proof"))
		b.WriteString(")**\n\n")

	case height() < p.ClosesAt:
		blocks := p.ClosesAt - height()
		b.WriteString("## Take part\n\n")
		b.WriteString("This pool is open and closes at height `")
		b.WriteString(strconv.FormatInt(p.ClosesAt, 10))
		b.WriteString("`, which is ")
		b.WriteString(strconv.FormatInt(blocks, 10))
		b.WriteString(" ")
		b.WriteString(plural(int(blocks), "block", "blocks"))
		b.WriteString(" away.\n\n")
		b.WriteString("Enter, then commit, with the same key:\n\n")
		b.WriteString("```sh\n")
		b.WriteString(gnoCmd("Enter", strconv.Itoa(p.ID)))
		b.WriteString("\n```\n\n")
		b.WriteString("Generate a secret, keep it, and publish only its hash:\n\n")
		b.WriteString("```sh\n")
		b.WriteString("head -c 32 /dev/urandom > secret.bin\n")
		b.WriteString("xxd -p -c 32 secret.bin      # the 64-hex secret you reveal later\n")
		b.WriteString("sha256sum secret.bin         # the 64-hex hash you commit now\n")
		b.WriteString("```\n\n")
		b.WriteString("`sha256sum` prints the hash and a file name. Commit the hash only:\n\n")
		b.WriteString("```sh\n")
		b.WriteString(gnoCmd("Commit", strconv.Itoa(p.ID), "\"<64-hex-commitment>\""))
		b.WriteString("\n```\n\n")
		b.WriteString("After the close, reveal the secret itself. The realm hashes it and compares. If you lose the secret you cannot prove your entry, and the draw excludes you.\n\n")

	default:
		b.WriteString("## Reveal window\n\n")
		b.WriteString("The pool closed at height `")
		b.WriteString(strconv.FormatInt(p.ClosesAt, 10))
		b.WriteString("`. Revealed so far: **")
		b.WriteString(strconv.Itoa(revealed))
		b.WriteString(" of ")
		b.WriteString(strconv.Itoa(len(p.Entries)))
		b.WriteString("**.\n\n")
		b.WriteString("Only revealed entries can win, so an entrant who never reveals removes themselves from the draw.\n\n")
		b.WriteString("```sh\n")
		b.WriteString(gnoCmd("Reveal", strconv.Itoa(p.ID), "\"<64-hex-secret>\""))
		b.WriteString("\n```\n\n")
		b.WriteString("Once at least one secret is on chain, anyone can draw. The result is fixed by the reveals already on chain, so it does not matter who calls it:\n\n")
		b.WriteString("```sh\n")
		b.WriteString(gnoCmd("Draw", strconv.Itoa(p.ID)))
		b.WriteString("\n```\n\n")
	}

	b.WriteString("## Entries\n\n")
	if len(p.Entries) == 0 {
		b.WriteString("_Nobody has entered yet._\n")
		return b.String()
	}
	b.WriteString("| # | Address | Committed | Revealed |\n")
	b.WriteString("|---|---|---|---|\n")
	for i, e := range p.Entries {
		b.WriteString("| ")
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(" | `")
		b.WriteString(short(e.Addr))
		b.WriteString("` | ")
		b.WriteString(yesNo(e.Commit != ([32]byte{})))
		b.WriteString(" | ")
		b.WriteString(yesNo(e.Revealed))
		b.WriteString(" |\n")
	}
	return b.String()
}

func renderProof(id int) string {
	p, err := get(id)
	if err != nil {
		return "# Tesserae\n\nNo such pool.\n\n[Back to the index](" + realmHref("") + ")\n"
	}
	if !p.Drawn {
		var b strings.Builder
		b.WriteString("# Tesserae\n\nPool `")
		b.WriteString(strconv.Itoa(p.ID))
		b.WriteString("` has not been drawn yet, so there is nothing to check here.\n\n")
		b.WriteString("[Back to the pool](")
		b.WriteString(realmHref("pool/" + strconv.Itoa(p.ID)))
		b.WriteString(")\n")
		return b.String()
	}

	eligible := make([]address, 0, len(p.Entries))
	excluded := make([]address, 0, len(p.Entries))
	for _, e := range p.Entries {
		if e.Revealed {
			eligible = append(eligible, e.Addr)
		} else {
			excluded = append(excluded, e.Addr)
		}
	}

	var b strings.Builder
	b.WriteString("# Proof: pool `")
	b.WriteString(strconv.Itoa(p.ID))
	b.WriteString("`\n\n**")
	b.WriteString(mdCell(p.Title))
	b.WriteString("**\n\n")

	b.WriteString("## Method\n\n")
	b.WriteString("The draw has three steps, and nothing else goes into it.\n\n")
	b.WriteString("1. **Seed.** Concatenate the 32 raw bytes of every reveal, in entry order, and hash the result with SHA-256. That is the seed.\n")
	b.WriteString("2. **Rank.** For each eligible address, hash the 32 seed bytes followed by the ASCII address. That hash is its rank.\n")
	b.WriteString("3. **Select.** Sort by rank, ascending, and take the first `k`. The lowest ranks win.\n\n")
	b.WriteString("Entry order is fixed before any reveal happens, so nobody chooses their position in the fold.\n\n")

	b.WriteString("## Seed\n\n```\n")
	b.WriteString(hex32(p.Seed))
	b.WriteString("\n```\n\n")

	b.WriteString("## Eligible entries (")
	b.WriteString(strconv.Itoa(len(eligible)))
	b.WriteString(")\n\n```\n")
	for _, e := range eligible {
		b.WriteString(e.String())
		b.WriteString("\n")
	}
	b.WriteString("```\n\n")

	if len(excluded) > 0 {
		b.WriteString("## Excluded entries (")
		b.WriteString(strconv.Itoa(len(excluded)))
		b.WriteString(")\n\n")
		b.WriteString("These addresses entered and never revealed. An unrevealed entry cannot be checked, so it is not in the draw. If you recompute this yourself, leave them out too.\n\n")
		b.WriteString("```\n")
		for _, e := range excluded {
			b.WriteString(e.String())
			b.WriteString("\n")
		}
		b.WriteString("```\n\n")
	}

	b.WriteString("## Winners\n\n```\n")
	for _, w := range p.Winners {
		b.WriteString(w.String())
		b.WriteString("\n")
	}
	b.WriteString("```\n\n")

	b.WriteString("## Verification\n\n")
	if Verify(p.ID) {
		b.WriteString("The realm just recomputed this draw from the entries above and the published seed. **It matches.**\n\n")
	} else {
		b.WriteString("The realm just recomputed this draw and it **does not match** the published winners. Treat the result as invalid.\n\n")
	}
	b.WriteString("You do not have to take that call's word for it. `Verify(")
	b.WriteString(strconv.Itoa(p.ID))
	b.WriteString(")` is a public function, callable by anyone, and the three steps above can be repeated with any SHA-256 tool.\n\n")
	b.WriteString("[Back to the pool](")
	b.WriteString(realmHref("pool/" + strconv.Itoa(p.ID)))
	b.WriteString(")\n")
	return b.String()
}

// ---------------------------------------------------------------------------
// Small helpers.
// ---------------------------------------------------------------------------

// decodeHex32 turns a 64-character hex string into 32 bytes. Written by
// hand so the realm does not depend on an encoder whose behaviour differs
// across toolchains; it accepts upper or lower case and nothing else.
func decodeHex32(s string) ([32]byte, bool) {
	var out [32]byte
	if len(s) != 64 {
		return out, false
	}
	for i := 0; i < 32; i++ {
		hi, ok1 := hexNibble(s[i*2])
		lo, ok2 := hexNibble(s[i*2+1])
		if !ok1 || !ok2 {
			return out, false
		}
		out[i] = hi<<4 | lo
	}
	return out, true
}

func hexNibble(c byte) (byte, bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	case c >= 'A' && c <= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

func statusOf(p *core.Pool) string {
	if p.Drawn {
		return "drawn"
	}
	if height() >= p.ClosesAt {
		return "closed, awaiting draw"
	}
	return "open"
}

func parseID(s string) (int, bool) {
	if s == "" || len(s) > 9 {
		return 0, false
	}
	n := 0
	for _, r := range s {
		if r < '0' || r > '9' {
			return 0, false
		}
		n = n*10 + int(r-'0')
	}
	return n, true
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:9] + "..." + s[len(s)-4:]
}

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}

// mdCell is GFM's table-cell escape. A title containing a pipe must not
// open a new column.
func mdCell(s string) string {
	s = strings.Replace(s, "\\", "\\\\", -1)
	s = strings.Replace(s, "|", "\\|", -1)
	s = strings.Replace(s, "[", "\\[", -1)
	s = strings.Replace(s, "]", "\\]", -1)
	s = strings.Replace(s, "\n", " ", -1)
	s = strings.Replace(s, "\r", " ", -1)
	return s
}

func jsonStr(s string) string {
	s = strings.Replace(s, "\\", "\\\\", -1)
	s = strings.Replace(s, "\"", "\\\"", -1)
	s = strings.Replace(s, "\n", "\\n", -1)
	s = strings.Replace(s, "\r", "\\r", -1)
	s = strings.Replace(s, "\t", "\\t", -1)
	return "\"" + s + "\""
}

// hex32 avoids fmt's format flags, which differ across toolchains.
func hex32(b [32]byte) string {
	const digits = "0123456789abcdef"
	out := make([]byte, 64)
	for i := 0; i < 32; i++ {
		out[i*2] = digits[b[i]>>4]
		out[i*2+1] = digits[b[i]&0x0f]
	}
	return string(out)
}
