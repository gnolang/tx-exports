package demo_v3

import (
    "strconv"
    "gno.land/p/g1dq5gpv34he3k2awa4gtyunqw9llgfms5p94gnr/go2gno/compat"
)

func formatInts(values []int) string {
    result := "["
    for i, v := range values {
        if i > 0 {
            result += ", "
        }
        result += strconv.Itoa(v)
    }
    return result + "]"
}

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
    result += "- Original collection: " + formatInts(values) + "\n"
    result += "- Reversed collection: " + formatInts(reversed) + "\n"
    result += "- Min(42, 17): " + strconv.Itoa(compat.MinInt(42, 17)) + "\n"
    result += "- Max(42, 17): " + strconv.Itoa(compat.MaxInt(42, 17)) + "\n"
    result += "- Clamp(150, 0, 100): " + strconv.Itoa(compat.ClampInt(150, 0, 100)) + "\n"
    result += "- Contains 30: " + strconv.FormatBool(compat.ContainsInt(values, 30)) + "\n"

    result += "\n## Migration platform\n\n"
    result += "- Deterministic source transformation\n"
    result += "- Generic type specialization\n"
    result += "- Standard library compatibility\n"
    result += "- GitHub and ZIP project import\n"
    result += "- Cloud GnoVM validation\n"

    return result
}
