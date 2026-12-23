// Realm deeds records who controls an application, so that control can be
// sold, delegated and handed over without the application's code changing.
//
// A deployed realm's path, namespace and code can never change hands. What can
// change hands is the authority the code itself recognises. An application
// takes part by calling [Register] once from its init and asking [CanOperate]
// before every privileged action. From then on this ledger, not the
// application, says who its owner is.
//
// # A sale
//
// The owner calls [Consign], naming an agent (a marketplace) and a height. Until
// that height the deed is LOCKED: CanOperate is false for everyone, and the
// owner cannot nominate, delegate or consign again. The agent may [Convey] the
// deed to a buyer or [Release] it. At that height the consignment lapses by
// itself, so an agent that disappears can delay an owner but never trap them.
// The agent is never the owner. Consigning withdraws any pending nomination, so an
// offer made before the sale cannot be accepted when the lock ends.
//
// Every change of owner raises the deed's [Epoch] and clears the operator, the
// nominee and the consignment. Applications bind delegated powers to the epoch
// so that no power the previous owner granted survives the sale.
//
// # What an application owes
//
// An application may [Report] how much of its balance it owes to its users. The
// figure is the application's own claim, kept here so that a marketplace can
// compare a price with what is free, without calling the application's code.
//
// # What this realm does not prove
//
// It proves who the recorded owner is. It cannot prove that an application
// obeys its deed: code can call Register and then ignore CanOperate. That is a
// question for a source review. The review must also confirm that gnomod.toml
// does not say `private = true`: the first deployer of a private realm can
// replace its code at any time, whoever holds the deed, and no contract can
// detect that.
//
// There is no admin, no fee, no custody of coins and no way to change or remove
// a record except by its owner, nominee or agent, and by the application itself,
// which can change only what it reports owing, at any time.
package deeds

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// MaxConsignBlocks bounds a consignment. No agent can hold a deed longer than
// this without the owner consigning it again.
const MaxConsignBlocks = int64(2_000_000)

// RenderLimit bounds the rendered list.
const RenderLimit = 50

type deed struct {
	path       string
	owner      address
	operator   address // may operate the application; "" when none
	nominee    address // may accept ownership; "" when none
	epoch      int64   // 1 at registration, +1 at every change of owner
	agent      address // consignment holder; "" when never consigned
	until      int64   // the consignment is live while height < until
	seq        int64   // number of consignments ever made
	registered int64
	owed       int64 // ugnot the application says it owes
}

var (
	deeds = avl.NewTree() // application path -> *deed
	paths = avl.NewTree() // registration number -> application path
)

// Register creates the calling realm's deed, owned by owner. The application's
// path is read from the call and cannot be claimed by anyone else. One deed per
// realm, once, forever.
func Register(cur realm, owner address) {
	app := cur.Previous()
	if !app.IsCode() || app.IsEphemeral() || app.Subpath() != "" {
		panic("only a deployed realm may register, from its own code")
	}
	path := app.PkgPath()
	if deeds.Has(path) {
		panic("already registered: " + path)
	}
	assertHolder(cur, path, owner)
	deeds.Set(path, &deed{path: path, owner: owner, epoch: 1, registered: runtime.ChainHeight()})
	paths.Set(pad(int64(paths.Size())), path)
	chain.Emit("DeedRegistered", "path", path, "owner", owner.String())
}

// Report records how much ugnot the calling application owes to others. Only the
// application itself can report, at any time, also while consigned.
func Report(cur realm, owed int64) {
	app := cur.Previous()
	if !app.IsCode() || app.IsEphemeral() || app.Subpath() != "" {
		panic("only a deployed realm may report, from its own code")
	}
	if owed < 0 {
		panic("the amount owed must not be negative")
	}
	mustDeed(app.PkgPath()).owed = owed
}

// Nominate names the address that may [Accept] ownership. An empty address
// withdraws the nomination. Owner only, not while consigned.
func Nominate(cur realm, path string, to address) {
	d := mustOwn(cur, path)
	if to != "" {
		assertHolder(cur, path, to)
		assertNewOwner(d, to)
	}
	d.nominee = to
	chain.Emit("DeedNominated", "path", path, "to", to.String())
}

// Accept completes a nomination. Nominee only, not while consigned.
func Accept(cur realm, path string) {
	d := mustDeed(path)
	who := cur.Previous().Address()
	if d.nominee == "" || who != d.nominee {
		panic("caller is not the nominee")
	}
	assertUnlocked(d)
	d.convey(who)
}

// SetOperator names the address that may run the application for the owner, for
// as long as this owner holds the deed. An empty address removes it. Owner
// only, not while consigned.
func SetOperator(cur realm, path string, operator address) {
	d := mustOwn(cur, path)
	if operator != "" {
		assertCanonical(operator)
	}
	d.operator = operator
	chain.Emit("DeedOperatorSet", "path", path, "operator", operator.String())
}

// Consign locks the deed and lets agent convey or release it while the height
// is below until. It withdraws a pending nomination. It returns the consignment's
// sequence number, which an agent stores to recognise THIS consignment later.
// Owner only.
func Consign(cur realm, path string, agent address, until int64) int64 {
	d := mustOwn(cur, path)
	assertCanonical(agent)
	if agent == d.owner {
		panic("the agent must not be the owner")
	}
	now := runtime.ChainHeight()
	if until <= now || until-now > MaxConsignBlocks {
		panic("until must be 1.." + itoa(MaxConsignBlocks) + " blocks ahead; height is " + itoa(now))
	}
	d.agent, d.until, d.nominee = agent, until, ""
	d.seq++
	chain.Emit("DeedConsigned", "path", path, "agent", agent.String(), "until", itoa(until), "seq", itoa(d.seq))
	return d.seq
}

// Release ends a live consignment early. Agent only.
func Release(cur realm, path string) {
	d := mustAgent(cur, path)
	d.agent, d.until = "", 0
	chain.Emit("DeedReleased", "path", path, "seq", itoa(d.seq))
}

// Convey makes to the owner. Agent only, while the consignment is live. The
// agent is responsible for having the recipient's consent.
func Convey(cur realm, path string, to address) {
	d := mustAgent(cur, path)
	assertHolder(cur, path, to)
	assertNewOwner(d, to)
	d.convey(to)
}

func (d *deed) convey(to address) {
	from := d.owner
	d.owner = to
	d.operator, d.nominee, d.agent = "", "", ""
	d.until = 0
	d.epoch++
	chain.Emit("DeedConveyed", "path", d.path, "from", from.String(), "to", to.String(), "epoch", itoa(d.epoch))
}

// live is the only definition of "consigned": the owner's and the agent's
// powers are both decided by it, so at any height exactly one of them holds.
func (d *deed) live() bool { return d.agent != "" && runtime.ChainHeight() < d.until }

// --- views ---

// CanOperate reports whether who may use the application's privileged
// functions now: the owner or the operator, and nobody while consigned.
func CanOperate(path string, who address) bool {
	d := mustDeed(path)
	return who != "" && (who == d.owner || who == d.operator) && !d.live()
}

// Consignment returns the current consignment; live is false when there is none.
func Consignment(path string) (agent address, until, seq int64, live bool) {
	d := mustDeed(path)
	return d.agent, d.until, d.seq, d.live()
}

func Has(path string) bool         { return deeds.Has(path) }
func Owner(path string) address    { return mustDeed(path).owner }
func Operator(path string) address { return mustDeed(path).operator }
func Nominee(path string) address  { return mustDeed(path).nominee }
func Epoch(path string) int64      { return mustDeed(path).epoch }

// Owed is what the application last reported it owes; 0 if it never did.
func Owed(path string) int64 { return mustDeed(path).owed }

func Count() int { return paths.Size() }

// PathAt returns the i-th registered path, in registration order.
func PathAt(i int) string {
	v := paths.Get(pad(int64(i)))
	if i < 0 || v == nil {
		panic("no such deed")
	}
	return v.(string)
}

// JSON returns one deed as a JSON object, for clients.
func JSON(path string) string {
	d := mustDeed(path)
	return `{"path":` + strconv.Quote(d.path) +
		`,"owner":"` + d.owner.String() + `","operator":"` + d.operator.String() +
		`","nominee":"` + d.nominee.String() + `","epoch":` + itoa(d.epoch) +
		`,"agent":"` + d.agent.String() + `","until":` + itoa(d.until) +
		`,"seq":` + itoa(d.seq) + `,"live":` + strconv.FormatBool(d.live()) +
		`,"registered":` + itoa(d.registered) + `,"owed":` + itoa(d.owed) + `,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// --- internals ---

func mustDeed(path string) *deed {
	v := deeds.Get(path)
	if v == nil {
		panic("no deed for " + path)
	}
	return v.(*deed)
}

func mustOwn(cur realm, path string) *deed {
	d := mustDeed(path)
	if cur.Previous().Address() != d.owner {
		panic("caller is not the owner")
	}
	assertUnlocked(d)
	return d
}

func mustAgent(cur realm, path string) *deed {
	d := mustDeed(path)
	if !d.live() {
		panic("the deed is not consigned")
	}
	if cur.Previous().Address() != d.agent {
		panic("caller is not the agent")
	}
	return d
}

func assertUnlocked(d *deed) {
	if d.live() {
		panic("the deed is consigned until height " + itoa(d.until))
	}
}

// assertHolder refuses addresses that could never act as an owner: a spelling
// no signer has, the application itself, and this realm.
func assertHolder(cur realm, path string, a address) {
	assertCanonical(a)
	if a == chain.PackageAddress(path) || a == cur.Address() {
		panic("neither the application nor this realm can own a deed")
	}
}

// assertNewOwner keeps the epoch honest: it counts changes of owner, so a deed
// cannot pass from an owner to themselves.
func assertNewOwner(d *deed, to address) {
	if to == d.owner {
		panic("this address owns the deed already")
	}
}

// assertCanonical refuses the all-uppercase spelling, which IsValid accepts but
// which no caller's address ever equals.
func assertCanonical(a address) {
	if !a.IsValid() || string(a) != strings.ToLower(string(a)) {
		panic("address must be valid and written in lowercase")
	}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// pad makes numbers sort in order as tree keys. Lists are kept in trees because
// a slice is loaded and saved whole, which would make every registration dearer
// than the last.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}

// Render lists recent deeds, or shows one when path is an application path.
func Render(path string) string {
	if path == "" {
		out := "# deeds\n\nWho controls which application. An application registers itself once; its deed can then be sold, delegated and handed over.\n\n"
		out += "Registered: " + strconv.Itoa(Count()) + "\n\n| application | owner | epoch | state |\n|---|---|---|---|\n"
		shown := 0
		for i := Count() - 1; i >= 0 && shown < RenderLimit; i-- {
			d := mustDeed(PathAt(i))
			out += "| " + d.path + " | " + d.owner.String() + " | " + itoa(d.epoch) + " | " + d.state() + " |\n"
			shown++
		}
		return out
	}
	if !deeds.Has(path) {
		return "no deed for this path\n"
	}
	d := mustDeed(path)
	out := "# deed of " + d.path + "\n\n- owner: " + d.owner.String() + "\n- epoch: " + itoa(d.epoch) + "\n- state: " + d.state() + "\n"
	if d.operator != "" {
		out += "- operator: " + d.operator.String() + "\n"
	}
	if d.nominee != "" {
		out += "- nominee: " + d.nominee.String() + "\n"
	}
	if d.owed > 0 {
		out += "- owes, by its own report: " + itoa(d.owed) + "ugnot\n"
	}
	return out + "\nThis records who the owner is. It does not prove that the application's code obeys the deed.\n"
}

func (d *deed) state() string {
	if d.live() {
		return "consigned to " + d.agent.String() + " until height " + itoa(d.until)
	}
	return "held"
}
