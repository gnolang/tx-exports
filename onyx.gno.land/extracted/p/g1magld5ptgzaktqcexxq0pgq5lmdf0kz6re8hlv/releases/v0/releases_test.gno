package releases

import (
	"strings"
	"testing"

	"gno.land/p/g1magld5ptgzaktqcexxq0pgq5lmdf0kz6re8hlv/pausable/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// sample is a project with the three shapes a real one has: an old version,
// the current one, and the next one in prerelease.
func sample(t *testing.T) *Project {
	p, err := NewProject("config", "moul's shared settings")
	urequire.NoError(t, err)
	urequire.NoError(t, p.Add("v0", "gno.land/r/moul/config/v0", "", "first cut", Supported, 10))
	urequire.NoError(t, p.Add("v1", "gno.land/r/moul/config/v1", "", "- pause levels\n- relay to v0", Supported, 20))
	urequire.NoError(t, p.Add("v2", "gno.land/r/moul/config/v2", "", "", Prerelease, 30))
	return p
}

func TestParseStatus(t *testing.T) {
	cases := []struct {
		in   string
		want Status
		ok   bool
	}{
		{"draft", Draft, true},
		{" Prerelease ", Prerelease, true},
		{"supported", Supported, true},
		{"DEPRECATED", Deprecated, true},
		{"yanked", Yanked, true},
		{"vulnerable", Vulnerable, true},
		{"latest", Draft, false}, // computed, never stored
		{"", Draft, false},
		{"stable", Draft, false},
	}
	for _, c := range cases {
		got, ok := ParseStatus(c.in)
		uassert.Equal(t, c.ok, ok, c.in)
		uassert.Equal(t, c.want.String(), got.String(), c.in)
		if ok {
			back, ok2 := ParseStatus(got.String())
			uassert.True(t, ok2)
			uassert.Equal(t, int(got), int(back), "round trip")
		}
	}
}

func TestSeverityOrder(t *testing.T) {
	order := []Status{Latest, Supported, Prerelease, Deprecated, Yanked, Vulnerable}
	for i := 1; i < len(order); i++ {
		uassert.True(t, order[i-1].Severity() < order[i].Severity(), order[i].String())
	}
	uassert.Equal(t, Prerelease.Severity(), Draft.Severity())
	uassert.Equal(t, "⚠️ deprecated", Deprecated.Label())
	uassert.Equal(t, "unknown", Status(42).String())
	uassert.Equal(t, Vulnerable.Severity(), Status(42).Severity(), "unknown is the worst")
}

func TestValidation(t *testing.T) {
	_, err := NewProject("Config", "")
	uassert.ErrorIs(t, err, ErrInvalidName)
	_, err = NewProject("9lives", "")
	uassert.ErrorIs(t, err, ErrInvalidName)

	p := sample(t)
	cases := []struct {
		version, path, url, notes string
		status                    Status
		want                      error
	}{
		{"v3", "gno.land/r/moul/config/v3", "", "", Supported, nil},
		{"v3", "gno.land/r/moul/config/v4", "", "", Supported, ErrVersionExists},
		{"v4", "gno.land/r/moul/config/v1", "", "", Supported, ErrPathExists},
		{"v 5", "gno.land/r/moul/config/v5", "", "", Supported, ErrInvalidVersion},
		{"v5", "r/moul/config/v5", "", "", Supported, ErrInvalidPkgPath},
		{"v5", "gno.land/r/moul/../v5", "", "", Supported, ErrInvalidPkgPath},
		{"v5", "gno.land/r/Moul/v5", "", "", Supported, ErrInvalidPkgPath},
		{"v5", "gno.land/r/moul/config/v5", "https://x y", "", Supported, ErrInvalidText},
		{"v5", "gno.land/r/moul/config/v5", "", "bell\a", Supported, ErrInvalidText},
		{"v5", "gno.land/r/moul/config/v5", "", "", Latest, ErrInvalidStatus},
	}
	for _, c := range cases {
		err := p.Add(c.version, c.path, c.url, c.notes, c.status, 40)
		if c.want == nil {
			uassert.NoError(t, err, c.version)
		} else {
			uassert.ErrorIs(t, err, c.want, c.version+" "+c.path)
		}
	}
}

func TestLookupsReturnCopies(t *testing.T) {
	p := sample(t)
	r, ok := p.ByVersion("v1")
	uassert.True(t, ok)
	r.Status = Yanked
	r.Notes = "rewritten"

	again, _ := p.ByVersion("v1")
	uassert.Equal(t, Supported.String(), again.Status.String(), "the stored release did not move")
	uassert.Equal(t, "- pause levels\n- relay to v0", again.Notes)

	byPath, ok := p.ByPath("gno.land/r/moul/config/v1")
	uassert.True(t, ok)
	uassert.Equal(t, "v1", byPath.Version)
	_, ok = p.ByPath("gno.land/r/moul/config/v9")
	uassert.False(t, ok)
	uassert.Equal(t, "/r/moul/config/v1", byPath.Link())

	all := p.Releases()
	uassert.Equal(t, 3, len(all))
	uassert.Equal(t, "v2", all[0].Version, "newest first")
	uassert.Equal(t, "v0", all[2].Version)
}

func TestLatestIsComputed(t *testing.T) {
	p := sample(t)
	l, ok := p.Latest()
	uassert.True(t, ok)
	uassert.Equal(t, "v1", l.Version, "v2 is a prerelease")
	uassert.True(t, p.IsLatest("gno.land/r/moul/config/v1"))
	uassert.False(t, p.IsLatest("gno.land/r/moul/config/v0"))

	v0, _ := p.ByVersion("v0")
	uassert.Equal(t, "supported", p.StatusOf(v0).String())
	v1, _ := p.ByVersion("v1")
	uassert.Equal(t, "latest", p.StatusOf(v1).String())

	// Promoting v2 moves Latest without touching v1's stored status.
	urequire.NoError(t, p.SetStatus("v2", Supported, ""))
	l, _ = p.Latest()
	uassert.Equal(t, "v2", l.Version)
	v1, _ = p.ByVersion("v1")
	uassert.Equal(t, "supported", p.StatusOf(v1).String())

	// Yanking the latest falls back to the previous supported one.
	urequire.NoError(t, p.Yank("v2", "bad migration"))
	l, _ = p.Latest()
	uassert.Equal(t, "v1", l.Version)

	empty, _ := NewProject("empty", "")
	_, ok = empty.Latest()
	uassert.False(t, ok)
}

func TestTransitions(t *testing.T) {
	p := sample(t)
	uassert.ErrorIs(t, p.SetStatus("v9", Deprecated, ""), ErrNotFound)
	uassert.ErrorIs(t, p.SetStatus("v0", Latest, ""), ErrInvalidStatus)
	uassert.ErrorIs(t, p.Deprecate("v0", "", -1), ErrInvalidSunset)

	urequire.NoError(t, p.SetStatus("v0", Vulnerable, "CVE-1"))
	uassert.ErrorIs(t, p.SetStatus("v0", Supported, ""), ErrVulnerableIsFinal)
	uassert.ErrorIs(t, p.Deprecate("v0", "", 0), ErrVulnerableIsFinal)
	urequire.NoError(t, p.Yank("v0", "CVE-1"))
	uassert.ErrorIs(t, p.SetStatus("v0", Vulnerable, ""), ErrFinal)
	uassert.ErrorIs(t, p.Yank("v0", "again"), ErrFinal)

	// SetStatus to Deprecated clears a sunset Deprecate had set.
	urequire.NoError(t, p.Deprecate("v1", "use v2", 500))
	r, _ := p.ByVersion("v1")
	uassert.Equal(t, int64(500), r.Sunset)
	urequire.NoError(t, p.SetStatus("v1", Deprecated, "no sunset after all"))
	r, _ = p.ByVersion("v1")
	uassert.Equal(t, int64(0), r.Sunset)

	uassert.ErrorIs(t, p.SetSuccessor("v1", "v9"), ErrNotFound)
	uassert.ErrorIs(t, p.SetSuccessor("v1", "v1"), ErrNotFound)
	urequire.NoError(t, p.SetSuccessor("v1", "v2"))
}

func TestPolicy(t *testing.T) {
	cases := []struct {
		name   string
		status Status
		sunset int64
		height int64
		want   pausable.Level
	}{
		{"draft", Draft, 0, 100, pausable.Running},
		{"prerelease", Prerelease, 0, 100, pausable.Running},
		{"supported", Supported, 0, 100, pausable.Running},
		{"latest", Latest, 0, 100, pausable.Running},
		{"deprecated, no sunset", Deprecated, 0, 1000000, pausable.Running},
		{"deprecated, before sunset", Deprecated, 200, 199, pausable.Running},
		{"deprecated, at sunset", Deprecated, 200, 200, pausable.ReadOnly},
		{"deprecated, after sunset", Deprecated, 200, 201, pausable.ReadOnly},
		{"yanked", Yanked, 0, 100, pausable.Paused},
		{"vulnerable", Vulnerable, 0, 100, pausable.Paused},
		{"unknown fails closed", Status(42), 0, 100, pausable.Paused},
	}
	for _, c := range cases {
		got := Policy(Release{Status: c.status, Sunset: c.sunset}, c.height)
		uassert.Equal(t, c.want.String(), got.Level.String(), c.name)
	}

	st := Policy(Release{Status: Deprecated, Sunset: 200}, 250)
	uassert.Equal(t, "deprecated since block 200", st.Reason)
	st = Policy(Release{Status: Yanked, Reason: "leaks keys"}, 1)
	uassert.Equal(t, "leaks keys", st.Reason)
}

func TestSunsetByHeight(cur realm, t *testing.T) {
	p := sample(t)
	urequire.NoError(t, p.Deprecate("v0", "moved to v1", 500))
	v0 := "gno.land/r/moul/config/v0"

	uassert.True(t, p.State(v0, 499).AllowsWrite(), "before sunset")
	uassert.NotPanics(t, cur, func() { p.AssertWritable(v0, 499) })
	uassert.False(t, p.State(v0, 500).AllowsWrite(), "at sunset, with no transaction")
	uassert.True(t, p.State(v0, 500).AllowsRead(), "read-only, not paused")
	uassert.PanicsWithMessage(t, cur, "writes are paused: moved to v1", func() { p.AssertWritable(v0, 500) })

	// Unlisted paths are left alone.
	uassert.True(t, p.State("gno.land/r/moul/other/v0", 500).AllowsWrite())
}

func TestBanner(t *testing.T) {
	p := sample(t)
	path := func(v string) string { return "gno.land/r/moul/config/" + v }

	uassert.Equal(t, "", p.Banner(path("v1"), 100, ""), "the latest says nothing")
	uassert.Equal(t, "", p.Banner(path("v9"), 100, ""), "unlisted says nothing")

	uassert.Equal(t,
		"> ✅ **This is v0 of config, still supported.** The latest is [v1](/r/moul/config/v1). [All versions](/r/moul/releases/v0:config).\n\n",
		p.Banner(path("v0"), 100, "/r/moul/releases/v0:config"))
	uassert.Equal(t,
		"> 🧪 **This is v2 of config, a prerelease.** The latest is [v1](/r/moul/config/v1).\n\n",
		p.Banner(path("v2"), 100, ""))

	urequire.NoError(t, p.Deprecate("v0", "use v1", 500))
	uassert.Equal(t,
		"> ⚠️ **This is v0 of config, deprecated.** use v1. Read-only from block 500. The latest is [v1](/r/moul/config/v1).\n\n",
		p.Banner(path("v0"), 100, ""))
	uassert.Equal(t,
		"> ⚠️ **This is v0 of config, deprecated.** use v1. Read-only since block 500. The latest is [v1](/r/moul/config/v1).\n\n",
		p.Banner(path("v0"), 600, ""))

	urequire.NoError(t, p.Yank("v0", "broken"))
	uassert.Equal(t,
		"> 🚫 **This is v0 of config, yanked.** broken. It accepts nothing. The latest is [v1](/r/moul/config/v1).\n\n",
		p.Banner(path("v0"), 600, ""))

	urequire.NoError(t, p.SetSuccessor("v0", "v2"))
	uassert.True(t, strings.Contains(p.Banner(path("v0"), 600, ""), "Its successor is [v2](/r/moul/config/v2)."))
}

func TestBannerEscapesOwnerText(t *testing.T) {
	p := sample(t)
	urequire.NoError(t, p.Deprecate("v0", "see [here](javascript:alert(1)) *now*", 0))
	b := p.Banner("gno.land/r/moul/config/v0", 1, "")
	uassert.False(t, strings.Contains(b, "[here](javascript"), b)
	uassert.False(t, strings.Contains(b, "*now*"), b)
}

func TestRenderStage(t *testing.T) {
	p := sample(t)
	urequire.NoError(t, p.Deprecate("v0", "use v1", 500))
	out := p.RenderStage(100, func(v string) string { return "/r/moul/releases/v0:config/" + v })

	for _, want := range []string{
		"# config\n",
		"moul's shared settings",
		"🌟 **Latest: [v1](/r/moul/config/v1)** `gno.land/r/moul/config/v1`",
		"## Versions",
		"| [v2](/r/moul/releases/v0:config/v2) | 🧪 prerelease |",
		"| [v1](/r/moul/releases/v0:config/v1) | 🌟 latest |",
		"| ⚠️ deprecated | [/r/moul/config/v0](/r/moul/config/v0) | block 10 | until block 500 | use v1 |",
		"## Changelog",
		"### v1 🌟\n\n- pause levels\n- relay to v0\n",
		"### v2 🧪\n\n*No notes.*",
	} {
		uassert.True(t, strings.Contains(out, want), "missing "+want+"\n---\n"+out)
	}
	// Newest first in both sections.
	uassert.True(t, strings.Index(out, "### v2") < strings.Index(out, "### v0"))

	empty, _ := NewProject("empty", "")
	out = empty.RenderStage(1, nil)
	uassert.True(t, strings.Contains(out, "*No supported release yet.*"), out)
	uassert.True(t, strings.Contains(out, "No releases listed."), out)
}

func TestRenderRelease(t *testing.T) {
	p := sample(t)
	urequire.NoError(t, p.Deprecate("v0", "use v1", 500))
	out := p.RenderRelease("v0", 600)
	for _, want := range []string{
		"# config v0\n",
		"- status: ⚠️ deprecated\n",
		"- writes: readonly\n",
		"- reason: use v1\n",
		"- read-only from block 500\n",
		"- next: [v1](/r/moul/config/v1)\n",
		"## Notes\n\n- first cut\n",
	} {
		uassert.True(t, strings.Contains(out, want), "missing "+want+"\n---\n"+out)
	}
	uassert.Equal(t, "*No such version.*\n", p.RenderRelease("v9", 1))
}
