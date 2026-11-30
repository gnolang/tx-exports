package tipjar

import (
    "strings"
    "testing"
)

func TestTipAndTotal(t *testing.T) {
    total = 0
    donors = nil

    Tip(100, "g1alice")
    if Total() != 100 {
        t.Fatalf("expected total 100, got %d", Total())
    }
    if len(Donors()) != 1 {
        t.Fatalf("expected 1 donor, got %d", len(Donors()))
    }

    Tip(50, "g1bob")
    if Total() != 150 {
        t.Fatalf("expected total 150, got %d", Total())
    }
    if len(Donors()) != 2 {
        t.Fatalf("expected 2 donors, got %d", len(Donors()))
    }
}

func TestTipRejectsNonPositive(t *testing.T) {
    total = 0
    donors = nil
    defer func() {
        if r := recover(); r == nil {
            t.Fatal("expected panic on amount <= 0")
        }
    }()
    Tip(0, "g1alice")
}

func TestRender(t *testing.T) {
    total = 0
    donors = nil
    out := Render("")
    if out == "" {
        t.Fatal("render returned empty")
    }
    if !strings.Contains(out, "GnoTipJar") {
        t.Fatal("render missing title")
    }
}
