package launcher

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// The fields a definition has (docs/tools.md), in the order they are written.
var toolFields = []string{
	"TOOL_NAME", "TOOL_BIN", "TOOL_EXEC", "TOOL_LOGIN", "TOOL_LOGIN_URL",
	"TOOL_LOGIN_PORTS", "TOOL_STATE", "TOOL_CONFIG", "TOOL_SIGNED_IN", "TOOL_INSTALL",
}

func parse(t *testing.T, src string) map[string]string {
	t.Helper()
	values, err := parseDefinition("tool.sh", []byte(src))
	if err != nil {
		t.Fatalf("tool.sh: %v", err)
	}
	return values
}

func TestParseDefinition(t *testing.T) {
	got := parse(t, `# A tool: what the launcher starts, and where the account is.
TOOL_NAME="Codex CLI"          # in double quotes: nothing a shell would expand
TOOL_BIN=codex                 # a bare word
TOOL_LOGIN='codex login --device-auth'   # in single quotes: anything but a quote of its own
TOOL_SIGNED_IN='test -s /home/dev/.codex/auth.json || grep -q "^KEY=." /home/dev/.env 2>/dev/null'

TOOL_LOGIN_PORTS="35789 35790 35791"
TOOL_INSTALL="apt-get install -y toy
  && rm -rf /var/lib/apt/lists/*"
TOOL_EXEC="a#b"
`)
	want := map[string]string{
		"TOOL_NAME":        "Codex CLI",
		"TOOL_BIN":         "codex",
		"TOOL_LOGIN":       "codex login --device-auth",
		"TOOL_SIGNED_IN":   `test -s /home/dev/.codex/auth.json || grep -q "^KEY=." /home/dev/.env 2>/dev/null`,
		"TOOL_LOGIN_PORTS": "35789 35790 35791",
		"TOOL_INSTALL":     "apt-get install -y toy\n  && rm -rf /var/lib/apt/lists/*",
		"TOOL_EXEC":        "a#b",
	}
	for field, value := range want {
		if got[field] != value {
			t.Errorf("%s is %q, want %q", field, got[field], value)
		}
	}
	if len(got) != len(want) {
		t.Errorf("the fields read: %d, want %d: %q", len(got), len(want), got)
	}
	// The last assignment wins, as it does where the file is sourced.
	if got := parse(t, "TOOL_NAME=One\nTOOL_NAME=Two\n")["TOOL_NAME"]; got != "Two" {
		t.Errorf("two assignments: %q, want the last", got)
	}
	// Either line ending: a checkout on Windows has the other one.
	if got := parse(t, "TOOL_NAME=\"Toy\"\r\nTOOL_BIN=toy\r\n"); got["TOOL_NAME"] != "Toy" || got["TOOL_BIN"] != "toy" {
		t.Errorf("a file with Windows' line endings: %q", got)
	}
	// A word with a `#` in it is one word, as it is where the file is sourced.
	if got := parse(t, "TOOL_NAME=Toy#not-a-comment\n")["TOOL_NAME"]; got != "Toy#not-a-comment" {
		t.Errorf("a word with a hash: %q", got)
	}
}

// What is not a definition is refused, and the line is named.
func TestParseDefinitionRefuses(t *testing.T) {
	for src, want := range map[string]string{
		"TOOL_NAME=Toy\nTOOL_BIN toy\n":             "line 2: a definition is assignments to TOOL_* variables",
		"NAME=Toy\n":                                "line 1: a definition is assignments to TOOL_* variables",
		"export TOOL_NAME=Toy\n":                    "line 1: a definition is assignments to TOOL_* variables",
		"TOOL_NAME=$(command -v toy)\n":             "line 1: a value is a word, or a string in quotes",
		"TOOL_NAME=\n":                              "line 1: a value is a word, or a string in quotes",
		"TOOL_NAME=\"a $x b\"\n":                    "line 1: a value in double quotes holds \"$\"",
		"TOOL_NAME=\"a \\$x b\"\n":                  "line 1: a value in double quotes holds \"\\\\\"",
		"TOOL_NAME=\"a `x` b\"\n":                   "line 1: a value in double quotes holds \"`\"",
		"TOOL_NAME='Toy\n":                          "line 1: a value in single quotes is not closed",
		"TOOL_NAME=\"Toy\n":                         "line 1: a value in double quotes is not closed",
		"TOOL_NAME=\"Toy\"more\n":                   "line 1: something follows the value of TOOL_NAME",
		"TOOL_NAME=Toy TOOL_BIN=toy\n":              "line 1: something follows the value of TOOL_NAME",
		"TOOL_NAME=\"Toy\"# no blank before this\n": "line 1: something follows the value of TOOL_NAME",
		"TOOL_INSTALL=\"apt-get install toy\n  && clean\"\nTOOL_BIN=\"unterminated\n": "line 3: a value in double quotes is not closed",
	} {
		if _, err := parseDefinition("tool.sh", []byte(src)); err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("%q: %v, want it to say %q", src, err, want)
		}
	}
}

// Every definition of the checkout: the built-ins, and the example of a tool a
// user brings.
func definitions(t *testing.T) []string {
	t.Helper()
	builtins, _ := filepath.Glob(filepath.Join("..", "..", "tools", "*", "tool.sh"))
	examples, _ := filepath.Glob(filepath.Join("..", "..", "examples", "tools", "*.sh"))
	if len(builtins)+len(examples) == 0 {
		t.Fatal("no definition found beside the module")
	}
	return append(builtins, examples...)
}

func TestDefinitionsParse(t *testing.T) {
	for _, file := range definitions(t) {
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := parseDefinition(file, src); err != nil {
			t.Error(err)
		}
	}
}

// What bash reads from every definition of the checkout is what the parser
// reads. The shell launcher sources the file and this one parses it, and a
// value the two disagree on would be one launcher acting on another's idea of
// a tool. Bash is the reference here and nothing more: where the shell
// launcher does not run, there is no second reader to hold against.
func TestDefinitionsReadAlike(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the shell launcher does not run on Windows")
	}
	bash, err := exec.LookPath("bash")
	if err != nil {
		t.Skip("no bash to hold the parser against")
	}
	const script = `. "$1"
for n in "${@:2}"; do eval "printf '%s\0' \"\${$n-}\""; done`
	// A TOOL_* variable of this process's own would answer for a field the file leaves out.
	var env []string
	for _, kv := range os.Environ() {
		if !strings.HasPrefix(kv, "TOOL_") {
			env = append(env, kv)
		}
	}
	for _, file := range definitions(t) {
		src, err := os.ReadFile(file)
		if err != nil {
			t.Fatal(err)
		}
		got, err := parseDefinition(file, src)
		if err != nil {
			t.Error(err)
			continue
		}
		cmd := exec.Command(bash, "--noprofile", "--norc", "-c", script, "avs", file)
		cmd.Args, cmd.Env = append(cmd.Args, toolFields...), env
		out, err := cmd.Output()
		if err != nil {
			t.Errorf("%s: bash could not read it: %v", file, err)
			continue
		}
		want := strings.Split(strings.TrimSuffix(string(out), "\x00"), "\x00")
		for i, field := range toolFields {
			if got[field] != want[i] {
				t.Errorf("%s: %s is %q where the file is sourced, and %q as it is parsed", filepath.Base(filepath.Dir(file)), field, want[i], got[field])
			}
		}
	}
}
