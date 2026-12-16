package power

import (
	"strings"
	"testing"
)

func TestPercent(t *testing.T) {
	if Percent(4800) != "48.00%" || Percent(5505) != "55.05%" || Percent(10000) != "100.00%" {
		t.Fatalf("got %s %s %s", Percent(4800), Percent(5505), Percent(10000))
	}
}

func TestPathText(t *testing.T) {
	r := Analyze([]Holder{{"bob", 30}, {"ann", 20}, {"cy", 50}}, map[string]string{"ann": "bob"}, half, 2)
	var bob Controller
	for _, c := range r.Controllers {
		if c.ID == "bob" {
			bob = c
		}
	}
	if PathText(bob) != "bob: 50 votes (bob 30 + ann 20)" {
		t.Fatalf("got %q", PathText(bob))
	}
}

func TestMarkdownAndJSON(t *testing.T) {
	r := Analyze([]Holder{{"bob", 30}, {"ann", 25}, {"cy", 45}}, map[string]string{"ann": "bob"}, half, 2)
	md := Markdown(r, half)
	if !strings.Contains(md, "**RED**") || !strings.Contains(md, "Pass Number: **1** (bob)") {
		t.Fatalf("markdown:\n%s", md)
	}
	js := JSON(r, half)
	if !strings.Contains(js, "\"verdict\":\"red\"") || !strings.Contains(js, "\"passGroup\":[\"bob\"]") {
		t.Fatalf("json: %s", js)
	}
}

func TestGreyReport(t *testing.T) {
	r := Analyze([]Holder{{"a", 1}, {"b", 1}}, map[string]string{"a": "b", "b": "a"}, half, 2)
	if !strings.Contains(Markdown(r, half), "**GREY**") || !strings.Contains(JSON(r, half), "\"reason\"") {
		t.Fatalf("grey report wrong")
	}
}
