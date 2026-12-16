package home_test

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	home "gno.land/r/nym-warren001/home"
	world "gno.land/r/nym-warren001/world/v1"
)

// The page on the test world, from outside: the only way in is Render.
// The tests run in order and share the world. TestRender reads it as the
// world's init left it; TestHostileTitle adds a room with a hostile title
// beside the Threshold, and a player; TestSpawnMoves, as the admin, makes
// that room the spawn. On this world the map always fits, so the page's one
// picture is the map; home_test.gno tests the spawn's picture that stands
// in for a map too large.

const owner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

const dataSVG = "data:image/svg+xml;charset=utf-8,"

// field returns the string value of the first "key":"..." in a JSON text.
func field(js, key string) string {
	at := `"` + key + `":"`
	i := strings.Index(js, at)
	if i < 0 {
		return ""
	}
	rest := js[i+len(at):]
	return rest[:strings.Index(rest, `"`)]
}

// unpct decodes a percent-encoded string (the browser's side of a data:
// URI).
func unpct(s string) string {
	out := []byte{}
	for i := 0; i < len(s); i++ {
		if s[i] == '%' && i+2 < len(s) {
			n, err := strconv.ParseUint(s[i+1:i+3], 16, 8)
			if err == nil {
				out = append(out, byte(n))
				i += 2
				continue
			}
		}
		out = append(out, s[i])
	}
	return string(out)
}

// pictures splits a page into its markdown images' data: URIs and the rest
// of its text.
func pictures(page string) (uris []string, text string) {
	const open = "](" + dataSVG
	for {
		i := strings.Index(page, open)
		if i < 0 {
			return uris, text + page
		}
		j := strings.IndexByte(page[i:], ')')
		uris = append(uris, page[i+2:i+j])
		text += page[:i+2]
		page = page[i+j:]
	}
}

// spawn is the path and slug of the world's spawn.
func spawn() (path, slug string) {
	path = field(world.WorldJSON(), "spawn")
	return path, field(world.RoomJSON(path), "slug")
}

// checkMap: the page shows one picture, the map, as the bytes the world's
// own page shows it with.
func checkMap(t *testing.T, page string) {
	t.Helper()
	uris, _ := pictures(page)
	if len(uris) != 1 {
		t.Fatalf("%d pictures, want 1", len(uris))
	}
	if got := unpct(uris[0][len(dataSVG):]); got != world.MapSVG() {
		t.Errorf("the picture is not MapSVG")
	}
	if !strings.Contains(world.Render(""), "]("+uris[0]+")") {
		t.Errorf("the map is not encoded as on the world's page")
	}
}

func TestRender(t *testing.T) {
	out := home.Render("")
	if !strings.HasPrefix(out, "# Warren\n\n") || len(out) > 32000 {
		t.Fatalf("a page of %d bytes", len(out))
	}
	_, slug := spawn()
	if !strings.Contains(out, "(/r/nym-warren001/world/v1:ghost/"+slug+")") {
		t.Errorf("no ghost link to %q", slug)
	}
	checkMap(t, out)
	// The path is ignored, and never written back.
	if home.Render("x](javascript:alert(1))") != out || home.Render("ghost/threshold") != out {
		t.Errorf("Render depends on its path")
	}
}

// A builder's title reaches the page only inside the world's map, escaped
// and encoded as on the world's own page, and a player's name not at all.
func TestHostileTitle(cur realm, t *testing.T) {
	const title = "Café 100% <b>#1</b> [x](javascript:1) @a|b"
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/htest/odd/v1"))
	world.RegisterRoom(cross(cur), kit.Spec{Owner: owner, Title: title}, nil, nil)
	testing.SetRealm(testing.NewUserRealm(owner))
	world.Dig(cross(cur), "threshold", "east", "odd", "west")
	world.Join(cross(cur), "odd_one")

	// The map holds the title, with a byte the encoder must write as %25
	// and one beyond ASCII.
	if m := world.MapSVG(); !strings.Contains(m, "Café") || !strings.Contains(m, "100%") {
		t.Fatalf("the map does not show the title")
	}
	out := home.Render("")
	checkMap(t, out)
	_, text := pictures(out)
	for _, bad := range []string{"Caf", "<b>", "javascript", "odd_one", "100%", "@a"} {
		if strings.Contains(text, bad) {
			t.Errorf("the page's text holds %q", bad)
		}
	}
	if len(out) > 32000 {
		t.Errorf("a page of %d bytes", len(out))
	}
}

// The ghost link, the example read and the map follow the spawn. Under gno test the admin is the empty address, which a test
// function is until its first SetRealm.
func TestSpawnMoves(cur realm, t *testing.T) {
	if w := world.WorldJSON(); field(w, "admin") != "" || field(w, "policy") != "" {
		t.Skip("the admin is not the empty address, or a policy realm is set")
	}
	world.SetSpawn(cross(cur), "odd")
	if path, slug := spawn(); slug != "odd" {
		t.Fatalf("the spawn is %q (%s)", slug, path)
	}
	out := home.Render("")
	for _, want := range []string{
		"(/r/nym-warren001/world/v1:ghost/odd)",
		"`gno.land/r/nym-warren001/world/v1.RoomJSON(\"odd\")`",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("the page lacks %q", want)
		}
	}
	checkMap(t, out)
}
