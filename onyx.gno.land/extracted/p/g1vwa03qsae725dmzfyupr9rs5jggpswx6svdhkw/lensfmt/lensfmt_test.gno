package lensfmt

import "testing"

func TestEscapeJSON(t *testing.T) {
	got := EscapeJSON("語\"\\\n\r\t\x01")
	if want := "語\\\"\\\\\\u000a\\u000d\\u0009\\u0001"; got != want {
		t.Fatalf("want %q, got %q", want, got)
	}
}

func TestCleanText(t *testing.T) {
	if got := CleanText(" \t玲\n🧪界\x00 more ", 4); got != "玲 🧪界" {
		t.Fatalf("unexpected text %q", got)
	}
	if got := CleanText(" 猫　犬 ", 2); got != "猫" {
		t.Fatalf("truncation left a dangling space: %q", got)
	}
	if got := CleanText("\n\t\u3000", 140); got != "" {
		t.Fatalf("expected empty string, got %q", got)
	}
}

func TestEscapeMarkdown(t *testing.T) {
	got := EscapeMarkdown("A|[B](https://a) <i> &")
	if want := "A\\|\\[B\\]\\(https\\://a\\) &lt;i&gt; &amp;"; got != want {
		t.Fatalf("want %q, got %q", want, got)
	}
}

func TestFormatStateBadge(t *testing.T) {
	if FormatStateBadge(36, 50) != "[36/50]" || FormatStateBadge(5, 0) != "[0/0]" {
		t.Fatal("unexpected capacity label")
	}
}
