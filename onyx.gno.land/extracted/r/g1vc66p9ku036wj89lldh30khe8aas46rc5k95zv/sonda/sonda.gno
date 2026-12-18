package sonda

func Render(path string) string {
	return "# probe\n\n" +
		"<gno-columns>\n<gno-frame>\n## A\ncol one\n</gno-frame>\n" +
		"<gno-columns-sep>\n<gno-frame>\n## B\ncol two\n</gno-frame>\n</gno-columns>\n\n" +
		"<gno-button href=\"/r/demo\" label=\"a button\" />\n\n" +
		"<gno-icon name=\"rocket\" /> icon\n\n" +
		"> [!SUCCESS] alert\n> body\n"
}
