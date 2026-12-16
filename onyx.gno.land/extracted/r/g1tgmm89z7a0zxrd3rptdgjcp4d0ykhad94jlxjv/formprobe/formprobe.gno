package formprobe

var last int

func RecordRun(cur realm, id int) string { last = id; return "ok" }

func Render(path string) string {
	return "# Form probe\n\n<gno-form exec=\"RecordRun\">\n  <gno-input name=\"id\" type=\"text\" value=\"3\" readonly=\"true\" />\n</gno-form>\n"
}
