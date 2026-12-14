package vault

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
	_ "gno.land/r/outsider/stall1/v1"
	_ "gno.land/r/outsider/stall2/v1"
	_ "gno.land/r/outsider/stall3/v1"
	_ "gno.land/r/outsider/stall4/v1"
)

// Under gno test the Threshold gives each builder one exit, so the vault's
// owner hangs the Star Chart's rooms and the vault off the library (on
// chain the vault is dug from the commons: docs/arc.md). The
// four stalls stand for rooms that a builder outside this namespace
// deployed, under gno.land/r/outsider/.
const transcript = `
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig threshold east library west
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library up observatory down
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library north tinker south
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library south vault north
g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s> @dig library east mimic west
outsider> @dig threshold west stall1 east
outsider> @dig stall1 north stall2 south
outsider> @dig stall2 north stall3 south
outsider> @dig stall3 north stall4 south

alice> @join alice
alice> e
alice> s
  == The Keystone Vault ==
  A plaque is set in the floor. Present what you carry.
  Exits: north
alice> help
  This room: present, read.
alice> read
  THE FIRST SEAL OPENS FOR THINGS MADE IN THREE REALMS.
alice> present
  You carry things made in 0 realms, 0 realms of them outside gno.land/r/nym-warren001.
  The first seal wants things made in three realms. The Star Chart's three rooms each make one.

# The Star Chart: a feather, a lens and a chart, from three realms.
alice> n
alice> answer star
alice> read atlas
alice> n
alice> assemble lens
alice> s
alice> present
  "present" is not a command here.
alice> u
alice> dial {bearing} on telescope
  You receive the star chart.
alice> d
alice> s
alice> x seals
  You have opened 0 seals of three. You carry things made in 3 realms, 0 realms of them outside gno.land/r/nym-warren001.
alice> present
  You carry things made in 3 realms, 0 realms of them outside gno.land/r/nym-warren001.
  The first seal grinds open. A copper seal is yours.
  Its stone wakes and begins to glow, for everyone.
alice> present
  The second seal wants things made in two realms outside gno.land/r/nym-warren001
  It stays shut until such rooms exist and you carry what they make.

# More of the Warren's own realms do not open it: the mimic's stall is in
# this namespace.
alice> n
alice> e
alice> buy chart
alice> w
alice> s
alice> present
  You carry things made in 4 realms, 0 realms of them outside
  The second seal wants

# Two outside realms open the second seal; the vault's own seals never count.
alice> n
alice> w
alice> w
alice> take token
alice> n
alice> take token
alice> s
alice> e
alice> e
alice> s
alice> present
  You carry things made in 6 realms, 2 realms of them outside gno.land/r/nym-warren001.
  The second seal grinds open. A silver seal is yours.
  Its stone wakes and begins to glow, for everyone.
alice> present
  The third seal wants things made in four realms outside gno.land/r/nym-warren001.
alice> n
alice> w
alice> w
alice> n
alice> n
alice> take token
alice> n
alice> take token
alice> s
alice> s
alice> s
alice> e
alice> e
alice> s
alice> present
  You carry things made in 8 realms, 4 realms of them outside
  The third seal grinds open. A gold seal is yours, and the vault is open.
  Its stone wakes and begins to glow, for everyone.
alice> present
  All three seals stand open for you.

# bob arrives with nothing; alice lends him what opened her seals, and he
# opens one seal per command. The stones are lit already.
bob> @join bob
bob> e
bob> s
  Earlier here:
  » alice presents what they carry, and a seal grinds open.
  alice solved The Keystone Vault.
bob> present
  You carry things made in 0 realms
alice> give feather to bob
alice> give lens to bob
alice> give star chart to bob
alice> give token 1 to bob
alice> give token 2 to bob
alice> give token 3 to bob
alice> give token 4 to bob
bob> present
  You carry things made in 7 realms, 4 realms of them outside
  The first seal grinds open. A copper seal is yours.
bob> present
  The second seal grinds open. A silver seal is yours.
bob> present
  The third seal grinds open. A gold seal is yours, and the vault is open.
bob> i
  copper seal (seal, from The Keystone Vault), silver seal (seal, from The Keystone Vault), gold seal (seal, from The Keystone Vault).
alice> present
  All three seals stand open for you.
`

func TestTranscript(cur realm, t *testing.T) {
	script := strings.NewReplacer("{bearing}", templates.Code("gno.land/r/nym-warren001/rooms/observatory/v1", kittest.Addr("alice"), 4)).Replace(transcript)
	for _, s := range kittest.Parse(script) {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr(s.Actor)))
		out := ""
		abort := revive(func() {
			switch s.Kind {
			case "join":
				out = world.Join(cross(cur), s.Command)
			case "dig":
				f := append(strings.Fields(s.Command), "") // f[3] is back, or ""
				world.Dig(cross(cur), f[0], f[1], f[2], f[3])
			default:
				out = world.Do(cross(cur), s.Command)
			}
		})
		if diff := s.Check(out, abort); diff != "" {
			t.Fatal(diff)
		}
	}
	r := world.RoomJSON("vault")
	for _, want := range []string{`"state":"s1=glow;s2=glow;s3=glow"`, `"solves":2`, `"firstSolvers":["alice","bob"]`} {
		if !strings.Contains(r, want) {
			t.Errorf("RoomJSON(vault) lacks %s: %s", want, r)
		}
	}
}
