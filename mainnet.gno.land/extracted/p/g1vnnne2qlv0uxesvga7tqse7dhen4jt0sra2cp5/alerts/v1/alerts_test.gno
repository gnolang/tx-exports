package alerts

import (
	"strings"
	"testing"
)

func TestWatchURL(t *testing.T) {
	got := WatchURL("gno.land/r/you/app", "Claimed", "to", "")
	want := "https://bellcote.vercel.app/sign/?action=watch&pkg=gno.land/r/you/app&event=Claimed&attr=to"
	if got != want {
		t.Fatalf("got %s", got)
	}
	got = WatchURL("gno.land/r/you/app", "Stamped", "stop", "tic tac&toe")
	if !strings.HasSuffix(got, "&attr=stop&value=tic%20tac%26toe") {
		t.Fatalf("value not escaped: %s", got)
	}
	if WatchURL("gno.land/r/you/app", "Claimed", "", "ignored") != "https://bellcote.vercel.app/sign/?action=watch&pkg=gno.land/r/you/app&event=Claimed" {
		t.Fatal("value without attr should be dropped")
	}
	for _, bad := range [][2]string{{"https://evil.com", "X"}, {"gno.land/r/a?b", "X"}, {"gno.land/r/a", "bad event"}, {"gno.land/r/a", ""}} {
		if WatchURL(bad[0], bad[1], "", "") != "" {
			t.Fatalf("accepted %v", bad)
		}
	}
	if WatchURL("gno.land/r/a", "X", "no-dash", "") != "" {
		t.Fatal("accepted a bad attr")
	}
}

func TestButton(t *testing.T) {
	b := Button("🔔 Get alerts", "gno.land/r/you/app", "Claimed", "to", "")
	if !strings.Contains(b, "bellcote.vercel.app/sign/?action=watch") || !strings.Contains(b, "Get alerts") {
		t.Fatalf("button: %s", b)
	}
	if strings.Contains(Button("Get alerts", "nope", "X", "", ""), "http") {
		t.Fatal("bad watch drew a link")
	}
	if !strings.HasPrefix(Link("alerts", "gno.land/r/a", "X", "", ""), "[alerts](https://") {
		t.Fatalf("link: %s", Link("alerts", "gno.land/r/a", "X", "", ""))
	}
}
