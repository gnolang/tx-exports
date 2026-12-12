package fingerprint

import "testing"

const parentPath = "gno.land/r/alice/dice"
const childPath = "gno.land/r/bob/dice2"

var parent = []File{
	{Name: "dice.gno", Body: "package dice\n\nimport \"" + parentPath + "/util\"\n\nconst Edge = 2\n"},
	{Name: "gnomod.toml", Body: "module = \"" + parentPath + "\"\n"},
	{Name: "dice_test.gno", Body: "package dice\n"},
}

func TestRenameIsACopy(t *testing.T) {
	child := []File{
		// CRLF endings, trailing spaces, a new package name and its own path.
		{Name: "dice.gno", Body: "package dice2\r\n\r\nimport \"" + childPath + "/util\"  \r\n\r\nconst Edge = 2\r\n\r\n"},
		{Name: "gnomod.toml", Body: "module = \"" + childPath + "\"\n"},
	}
	a := Fingerprint(parent, parentPath)
	b := Fingerprint(child, childPath)
	if a != b {
		t.Fatalf("a renamed copy must share a fingerprint: %s != %s", a, b)
	}
}

func TestChangedLineIsAFork(t *testing.T) {
	child := []File{
		{Name: "dice.gno", Body: "package dice2\n\nimport \"" + childPath + "/util\"\n\nconst Edge = 9\n"},
	}
	if Fingerprint(parent, parentPath) == Fingerprint(child, childPath) {
		t.Fatal("a changed constant must change the fingerprint")
	}
}

func TestTestsDoNotCount(t *testing.T) {
	withoutTests := []File{parent[0]}
	if Fingerprint(parent, parentPath) != Fingerprint(withoutTests, parentPath) {
		t.Fatal("test files and gnomod.toml must not count")
	}
}

func TestFileRenameCounts(t *testing.T) {
	moved := []File{{Name: "game.gno", Body: parent[0].Body}}
	if Fingerprint(parent, parentPath) == Fingerprint(moved, parentPath) {
		t.Fatal("renaming a file is a change")
	}
}

func TestGolden(t *testing.T) {
	// Same vector as cli/internal/fingerprint golden test: the Go build of
	// this file must produce the identical string.
	got := Fingerprint(parent, parentPath)
	if got != golden {
		t.Fatalf("golden mismatch: %s", got)
	}
	if !Valid(got) {
		t.Fatal("golden must be valid")
	}
}

func TestValid(t *testing.T) {
	bad := []string{"", "sf1:", "sf1:XYZ", "sha256:" + golden[4:], golden + "0"}
	for _, s := range bad {
		if Valid(s) {
			t.Fatalf("%q must be invalid", s)
		}
	}
	if Short(golden) != golden[4:16] {
		t.Fatal("short form")
	}
}
