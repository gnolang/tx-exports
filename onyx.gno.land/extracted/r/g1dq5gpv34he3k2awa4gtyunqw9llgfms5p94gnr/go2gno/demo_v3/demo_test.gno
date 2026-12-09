package demo_v3

import (
    "testing"
    "strings"
)

func TestRender(t *testing.T) {
    output := Render("")

    expected := []string{
        "# Go2Gno",
        "Original collection: [10, 20, 30, 40, 50]",
        "Reversed collection: [50, 40, 30, 20, 10]",
        "Min(42, 17): 17",
        "Max(42, 17): 42",
        "Clamp(150, 0, 100): 100",
        "Contains 30: true",
        "https://go2gno.sbs",
    }

    for _, value := range expected {
        if !strings.Contains(output, value) {
            t.Error("Missing expected output: " + value)
        }
    }
}
