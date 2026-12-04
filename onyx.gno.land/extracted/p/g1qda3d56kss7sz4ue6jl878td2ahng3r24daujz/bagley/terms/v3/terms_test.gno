package terms

import "testing"

func TestCanonicalFields(t *testing.T) {
	if Digest([]string{"ab", "c"}) == Digest([]string{"a", "bc"}) {
		t.Fatal("ambiguous field boundaries")
	}
	if Digest([]string{"onyx-1", "realm-a", "1"}) == Digest([]string{"onyx-1", "realm-b", "1"}) {
		t.Fatal("missing realm separation")
	}
	if len(Digest([]string{"test"})) != 64 {
		t.Fatal("not SHA-256")
	}
}
func TestJSONEscaping(t *testing.T) {
	if Quote("\"\\\n\x00") != "\"\\\"\\\\\\u000a\\u0000\"" {
		t.Fatal(Quote("\"\\\n\x00"))
	}
}
func TestBounds(t *testing.T) {
	for _, id := range []string{"", "xy", "../escape", "Aproject", "a<script>"} {
		if Project(id) {
			t.Fatal("accepted invalid project", id)
		}
	}
	if !Project("solid-project_1") || !Role("maintainer") || Role("admin") {
		t.Fatal("bad project/role validation")
	}
	if !Address("g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz") || Address("g1qda3d56kss7sz4ue6jl878td2ahng3r24dauja") {
		t.Fatal("bech32 checksum not checked")
	}
}
