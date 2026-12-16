package wordlist

import "testing"

func TestHasKnownWords(t *testing.T) {
	// first, last, and a spread of words in between
	for _, w := range []string{"aardvark", "able", "tavern", "zone", "zoom"} {
		if !Has(w) {
			t.Errorf("Has(%q) = false, want true", w)
		}
	}
}

func TestHasUnknownWords(t *testing.T) {
	for _, w := range []string{"", "xqzt", "aaaa", "zzzzzzz", "abl", "ablee", "aardvarkk", "0", "Able", "able\nzone"} {
		if Has(w) {
			t.Errorf("Has(%q) = true, want false", w)
		}
	}
}

func TestHasRejectsWordsWithS(t *testing.T) {
	for _, w := range []string{"cats", "sing", "bass"} {
		if Has(w) {
			t.Errorf("Has(%q) = true, want false (the list has no letter s)", w)
		}
	}
}

func TestEachVisitsEveryWordInOrder(t *testing.T) {
	n, prev := 0, ""
	Each(func(w string) bool {
		n++
		if w <= prev {
			t.Fatalf("%q not after %q", w, prev)
		}
		if !Has(w) {
			t.Fatalf("Has(%q) = false for a listed word", w)
		}
		if Has(w + "~") {
			t.Fatalf("Has(%q) = true for an unlisted word", w+"~")
		}
		prev = w
		return false
	})
	if n != Len() {
		t.Fatalf("Each visited %d words, Len() = %d", n, Len())
	}
}

func TestEachStopsWhenTold(t *testing.T) {
	n := 0
	Each(func(string) bool { n++; return n == 3 })
	if n != 3 {
		t.Fatalf("Each made %d calls, want 3", n)
	}
}
