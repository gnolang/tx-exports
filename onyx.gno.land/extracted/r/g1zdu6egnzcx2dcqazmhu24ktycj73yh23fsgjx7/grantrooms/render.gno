package grantrooms

import (
	"strconv"
	"strings"
	"unicode"
)

const grantRoomsURL = "/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantrooms"
const grantVendorURL = "/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantvendor"
const rowsPerView = 10

// Render exposes read-only grant program and room views to gnoweb.
func Render(path string) string {
	if path == "" {
		return renderPrograms(lastProgramID)
	}
	if len(path) > 64 {
		return grantViewMissing()
	}
	parts := strings.Split(path, "/")
	if len(parts) < 2 || len(parts) > 3 {
		return grantViewMissing()
	}
	id, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || id < 1 {
		return grantViewMissing()
	}
	switch parts[0] {
	case "programs":
		if len(parts) == 2 && id <= lastProgramID {
			return renderPrograms(id)
		}
	case "program":
		program, exists := programs[id]
		if !exists {
			return grantViewMissing()
		}
		start := int64(1)
		if len(parts) == 3 {
			start, err = strconv.ParseInt(parts[2], 10, 64)
			if err != nil || start < 1 || start > program.RoomCount {
				return grantViewMissing()
			}
		}
		return renderProgram(program, start)
	case "room":
		if room, exists := rooms[id]; len(parts) == 2 && exists {
			return renderRoom(room)
		}
	}
	return grantViewMissing()
}

func grantViewMissing() string {
	return "# Grant view unavailable\n\n[Browse grant programs](" + grantRoomsURL + ")\n"
}

func grantPath(view string, id int64) string {
	return grantRoomsURL + ":" + view + "/" + strconv.FormatInt(id, 10)
}

func renderPrograms(last int64) string {
	var page strings.Builder
	page.WriteString("# Grant Rooms\n\n[Browse vendor invoices](" + grantVendorURL + ")\n\n")
	if last == 0 {
		page.WriteString("No grant programs have been created.\n")
		return page.String()
	}
	for id := last; id > 0 && last-id < rowsPerView; id-- {
		program := programs[id]
		page.WriteString("- [" + publicGrantText(program.Name) + "](" + grantPath("program", id) + ")\n")
	}
	if last > rowsPerView {
		page.WriteString("\n[Older programs](" + grantPath("programs", last-rowsPerView) + ")\n")
	}
	return page.String()
}

func renderProgram(program Program, start int64) string {
	var page strings.Builder
	page.WriteString("[Grant Rooms](" + grantRoomsURL + ")\n\n# " + publicGrantText(program.Name) + "\n\n")
	page.WriteString("**Template:** " + program.Template + "\n\n")
	page.WriteString("**Program owner:** `" + string(program.Owner) + "`\n\n")
	if program.RoomCount == 0 {
		page.WriteString("No rooms have been created for this program.\n")
		return page.String()
	}
	page.WriteString("All amounts are in ugnot. 1 GNOT = 1,000,000 ugnot.\n\n")
	page.WriteString("| Room | Treasury | Allocated | Funded | Spent | Available |\n")
	page.WriteString("| --- | --- | ---: | ---: | ---: | ---: |\n")
	count := program.RoomCount - start + 1
	if count > rowsPerView {
		count = rowsPerView
	}
	for offset := int64(0); offset < count; offset++ {
		id := ProgramRoomID(program.ID, start+offset)
		room := ReadRoom(id)
		balance := ReadRoomBalance(id)
		page.WriteString("| [" + publicGrantText(room.Name) + "](" + grantPath("room", id) + ") | `" + string(room.Treasury) + "` | ")
		page.WriteString(strconv.FormatInt(balance.Allocated, 10) + " | " + strconv.FormatInt(balance.Funded, 10) + " | ")
		page.WriteString(strconv.FormatInt(balance.Spent, 10) + " | " + strconv.FormatInt(balance.Available, 10) + " |\n")
	}
	path := grantPath("program", program.ID)
	if start > 1 {
		previous := start - rowsPerView
		if previous < 1 {
			previous = 1
		}
		page.WriteString("\n[Previous rooms](" + path + "/" + strconv.FormatInt(previous, 10) + ")\n")
	}
	if count < program.RoomCount-start+1 {
		page.WriteString("\n[More rooms](" + path + "/" + strconv.FormatInt(start+count, 10) + ")\n")
	}
	return page.String()
}

func renderRoom(room Room) string {
	balance := ReadRoomBalance(room.ID)
	return "[Program](" + grantPath("program", room.ProgramID) + ")\n\n# " + publicGrantText(room.Name) + "\n\n" +
		"- **Team:** " + publicGrantText(room.Team) + "\n" +
		"- **Treasury:** `" + string(room.Treasury) + "`\n" +
		"- **Manager:** `" + string(room.Manager) + "`\n" +
		balanceLine("Allocated", balance.Allocated) + balanceLine("Funded", balance.Funded) +
		balanceLine("Spent", balance.Spent) + balanceLine("Available", balance.Available) +
		balanceLine("Native balance", balance.Native) + balanceLine("Untracked", balance.Untracked) +
		balanceLine("Shortfall", balance.Shortfall) + "\n[Browse vendor invoices](" + grantVendorURL + ")\n"
}

func balanceLine(label string, amount int64) string {
	return "- **" + label + ":** " + strconv.FormatInt(amount, 10) + " ugnot\n"
}

// Decode punctuation as text only, after the Markdown parser recognizes structure.
func publicGrantText(label string) string {
	var text strings.Builder
	for _, char := range strings.Join(strings.Fields(label), " ") {
		if unicode.IsControl(char) {
			continue
		}
		if char <= '~' && (unicode.IsPunct(char) || unicode.IsSymbol(char)) {
			text.WriteString("&#" + strconv.Itoa(int(char)) + ";")
		} else {
			text.WriteRune(char)
		}
	}
	return text.String()
}
