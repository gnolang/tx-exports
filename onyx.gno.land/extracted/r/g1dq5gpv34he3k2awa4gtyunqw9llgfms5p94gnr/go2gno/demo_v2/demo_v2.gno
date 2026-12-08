package demo_v2

import (
    "fmt"
    "gno.land/p/g1dq5gpv34he3k2awa4gtyunqw9llgfms5p94gnr/go2gno/compat"
)

func Render(path string) string {
    values := []int{10, 20, 30, 40, 50}
    reversed := compat.CloneInts(values)
    compat.ReverseInts(reversed)

    result := "# Go2Gno\n\n"
    result += "### Bringing the Go ecosystem to Gno.land\n\n"
    result += "Open-source Go to Gno migration platform.\n\n"

    result += "- [Live application](https://go2gno.sbs)\n"
    result += "- [GitHub](https://github.com/Nauvvi1/Go2Gno)\n\n"

    result += "## Live on-chain demonstration\n\n"
    result += fmt.Sprintf("- Original collection: %v\n", values)
    result += fmt.Sprintf("- Reversed collection: %v\n", reversed)
    result += fmt.Sprintf("- Min(42, 17): %d\n", compat.MinInt(42, 17))
    result += fmt.Sprintf("- Max(42, 17): %d\n", compat.MaxInt(42, 17))
    result += fmt.Sprintf("- Clamp(150, 0, 100): %d\n", compat.ClampInt(150, 0, 100))
    result += fmt.Sprintf("- Contains 30: %t\n", compat.ContainsInt(values, 30))

    result += "\n## Migration platform\n\n"
    result += "- Deterministic source transformation\n"
    result += "- Generic type specialization\n"
    result += "- Standard library compatibility\n"
    result += "- GitHub and ZIP project import\n"
    result += "- Cloud GnoVM validation\n"

    return result
}
