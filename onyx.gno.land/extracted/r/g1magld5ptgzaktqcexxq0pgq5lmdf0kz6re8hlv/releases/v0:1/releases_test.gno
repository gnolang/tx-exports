package releases

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	eve   = address("g12cs4cehujpffpjpywmkqj43m6u5ya53nj69sjz")
)

func TestSeeded(t *testing.T) {
	for _, name := range []string{"config", "faucet", "render"} {
		uassert.Equal(t, string(moul), string(Owner(name)), name)
		v, _, ok := Latest(name)
		uassert.True(t, ok, name)
		uassert.Equal(t, "v1", v, name)
	}
	st, ok := Status("config", "gno.land/r/moul/config/v0")
	uassert.True(t, ok)
	uassert.Equal(t, "deprecated", st.String())
	uassert.True(t, IsLatest("render", "gno.land/r/moul/demo/render/v1"))
	uassert.True(t, State("config", "gno.land/r/moul/config/v0").AllowsWrite(), "no sunset: a label only")
	uassert.Equal(t, "", Banner("render", "gno.land/r/moul/demo/render/v1"))
	uassert.True(t, strings.Contains(Banner("render", "gno.land/r/moul/demo/render/v0"), "deprecated"))
}

func TestUnknownIsRunning(t *testing.T) {
	_, ok := Status("nope", "gno.land/r/x/v0")
	uassert.False(t, ok)
	uassert.False(t, IsLatest("nope", "gno.land/r/x/v0"))
	uassert.True(t, State("nope", "gno.land/r/x/v0").AllowsWrite())
	uassert.Equal(t, "", Banner("nope", "gno.land/r/x/v0"))
	uassert.Equal(t, "", string(Owner("nope")))
}

func TestOwnerGating(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	NewProject(cross(cur), "gating", "who may write")
	uassert.Equal(t, string(alice), string(Owner("gating")))

	testing.SetRealm(testing.NewUserRealm(alice))
	AddRelease(cross(cur), "gating", "v0", "gno.land/r/alice/gating/v0", "", "first", "supported")

	// Everyone else is refused, on every setter.
	for _, f := range []func(){
		func() { AddRelease(cross(cur), "gating", "v1", "gno.land/r/alice/gating/v1", "", "", "supported") },
		func() { SetStatus(cross(cur), "gating", "v0", "yanked", "mine now") },
		func() { Deprecate(cross(cur), "gating", "v0", "", 1) },
		func() { Yank(cross(cur), "gating", "v0", "") },
		func() { SetSuccessor(cross(cur), "gating", "v0", "") },
		func() { SetDescription(cross(cur), "gating", "") },
		func() { TransferProject(cross(cur), "gating", eve) },
	} {
		testing.SetRealm(testing.NewUserRealm(eve))
		uassert.AbortsContains(t, cur, "not the project owner", f)
	}
	st, _ := Status("gating", "gno.land/r/alice/gating/v0")
	uassert.Equal(t, "latest", st.String(), "nothing eve tried landed")

	// The name is taken for good.
	testing.SetRealm(testing.NewUserRealm(eve))
	uassert.AbortsContains(t, cur, "project name taken", func() { NewProject(cross(cur), "gating", "") })

	// A squatter's own project cannot judge alice's path: lookups are scoped.
	testing.SetRealm(testing.NewUserRealm(eve))
	NewProject(cross(cur), "squat", "")
	testing.SetRealm(testing.NewUserRealm(eve))
	AddRelease(cross(cur), "squat", "v0", "gno.land/r/alice/gating/v0", "", "", "yanked")
	uassert.False(t, State("squat", "gno.land/r/alice/gating/v0").AllowsWrite())
	uassert.True(t, State("gating", "gno.land/r/alice/gating/v0").AllowsWrite())

	// Transfer moves the right, and only the right.
	testing.SetRealm(testing.NewUserRealm(alice))
	TransferProject(cross(cur), "gating", eve)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not the project owner", func() { Yank(cross(cur), "gating", "v0", "") })
	testing.SetRealm(testing.NewUserRealm(eve))
	Deprecate(cross(cur), "gating", "v0", "handed over", 0)
	st, _ = Status("gating", "gno.land/r/alice/gating/v0")
	uassert.Equal(t, "deprecated", st.String())
}

func TestWritesValidate(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "invalid project name", func() { NewProject(cross(cur), "Bad Name", "") })
	testing.SetRealm(testing.NewUserRealm(alice))
	NewProject(cross(cur), "valid", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "unknown status latest", func() {
		AddRelease(cross(cur), "valid", "v0", "gno.land/r/alice/valid/v0", "", "", "latest")
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "no such project", func() { Yank(cross(cur), "missing", "v0", "") })
}

func TestSunsetByHeight(cur realm, t *testing.T) {
	path := "gno.land/r/alice/sunset/v0"
	testing.SetRealm(testing.NewUserRealm(alice))
	NewProject(cross(cur), "sunset", "")
	testing.SetRealm(testing.NewUserRealm(alice))
	AddRelease(cross(cur), "sunset", "v0", path, "", "", "supported")
	testing.SetRealm(testing.NewUserRealm(alice))
	AddRelease(cross(cur), "sunset", "v1", "gno.land/r/alice/sunset/v1", "", "", "supported")
	testing.SetRealm(testing.NewUserRealm(alice))
	Deprecate(cross(cur), "sunset", "v0", "move to v1", 200)

	testing.SetHeight(199)
	uassert.True(t, State("sunset", path).AllowsWrite())
	uassert.True(t, strings.Contains(Banner("sunset", path), "Read-only from block 200."))

	testing.SetHeight(200) // no transaction in between
	uassert.False(t, State("sunset", path).AllowsWrite())
	uassert.True(t, strings.Contains(Banner("sunset", path), "Read-only since block 200."))
	uassert.PanicsWithMessage(t, cur, "writes are paused: move to v1", func() { AssertWritable("sunset", path) })
}

func TestRender(t *testing.T) {
	out := Render("")
	uassert.True(t, strings.Contains(out, "| [config](/r/moul/releases/v0:config) | [v1](/r/moul/config/v1) | 2 |"), out)

	out = Render("config")
	uassert.True(t, strings.Contains(out, "# config"), out)
	uassert.True(t, strings.Contains(out, "| [v0](/r/moul/releases/v0:config/v0) | ⚠️ deprecated |"), out)

	out = Render("config/v0")
	uassert.True(t, strings.Contains(out, "# config v0"), out)
	uassert.True(t, strings.Contains(out, "[All versions](/r/moul/releases/v0:config)"), out)

	uassert.Equal(t, "*No such project.*\n", Render("nope"))
}
