package gnotipjar

import "strings"
import "testing"

func TestTipAndTotal(cur realm, t *testing.T) {
    total = 0
    donors = nil

    Tip(cur, 100)
    if Total() != 100 {
        t.Fatalf("expected total 100, got %d", Total())
    }
    if len(Donors()) != 1 {
        t.Fatalf("expected 1 donor, got %d", len(Donors()))
    }

    Tip(cur, 50)
    if Total() != 150 {
        t.Fatalf("expected total 150, got %d", Total())
    }
    if len(Donors()) != 2 {
        t.Fatalf("expected 2 donors, got %d", len(Donors()))
    }
}

func TestTipRejectsNonPositive(cur realm, t *testing.T) {
    total = 0
    donors = nil
    defer func() {
        if r := recover(); r == nil {
            t.Fatal("expected panic on amount <= 0")
        }
    }()
    Tip(cur, 0)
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
