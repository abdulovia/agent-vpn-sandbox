package launcher

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// A tool is a small file that sets a few variables (docs/tools.md): its name,
// its command, how it signs in, where it keeps its account. The built-ins are
// tools/<id>/tool.sh; any other CLI is tools.d/<id>.sh.

type Definition struct {
	ID                          string
	Name, Bin, Exec, Install    string
	Login, LoginURL, LoginPorts string
	State, Config, SignedIn     string
	HomeVolume                  string // its own: the tool's token is not another's
}

// Read in this order; a value may hold more than a line.
var toolFields = []string{
	"TOOL_NAME", "TOOL_BIN", "TOOL_EXEC", "TOOL_LOGIN", "TOOL_LOGIN_URL",
	"TOOL_LOGIN_PORTS", "TOOL_STATE", "TOOL_CONFIG", "TOOL_SIGNED_IN", "TOOL_INSTALL",
}

// Every tool, by name: the built-ins, and the user's.
func (s *Settings) ToolIDs() []string {
	var ids []string
	entries, _ := os.ReadDir(filepath.Join(s.Root, "tools"))
	for _, e := range entries {
		if e.IsDir() && fileExists(filepath.Join(s.Root, "tools", e.Name(), "tool.sh")) {
			ids = append(ids, e.Name())
		}
	}
	user, _ := filepath.Glob(filepath.Join(s.Root, "tools.d", "*.sh"))
	for _, path := range user {
		ids = append(ids, strings.TrimSuffix(filepath.Base(path), ".sh"))
	}
	sort.Strings(ids)
	return ids
}

// The tool a bare launch starts: AVS_TOOL, else Claude Code. Named, not "the
// first built-in by name": Amp sorts before Claude Code, and a bare `avs`
// keeps starting what it started.
func (s *Settings) DefaultTool() string {
	if s.Tool != "" {
		return s.Tool
	}
	return "claude"
}

// LoadTool reads a definition. The file is shell — variables, and tests as
// shell tests — and it is read by a shell, as the shell launcher reads it: one
// definition, two launchers. A field the file does not set is empty.
func (s *Settings) LoadTool(id string) (*Definition, error) {
	file := filepath.Join(s.Root, "tools", id, "tool.sh")
	if !fileExists(file) {
		if file = filepath.Join(s.Root, "tools.d", id+".sh"); !fileExists(file) {
			return nil, fmt.Errorf("unknown tool: %s (known: %s)", id, strings.Join(s.ToolIDs(), " "))
		}
	}
	// Each field's value as it is, then a line of its own that ends it: a value
	// may hold newlines, and any fixed end could be a line of a value.
	marker := fmt.Sprintf("avs-field-end-%d-%d", os.Getpid(), time.Now().UnixNano())
	const script = `. "$1"
for n in $AVS_TOOL_FIELDS; do printf '%s=' "$n"; eval "printf '%s' \"\${$n-}\""; printf '\n%s\n' "$2"; done`
	cmd := exec.Command("bash", "-c", script, "avs", file, marker)
	cmd.Env = append(os.Environ(), "AVS_TOOL_FIELDS="+strings.Join(toolFields, " "))
	out, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("the definition of %s could not be read: %w", id, err)
	}
	values := parseFields(string(out), marker)
	return &Definition{
		ID: id, Name: values["TOOL_NAME"], Bin: values["TOOL_BIN"], Exec: values["TOOL_EXEC"],
		Login: values["TOOL_LOGIN"], LoginURL: values["TOOL_LOGIN_URL"], LoginPorts: values["TOOL_LOGIN_PORTS"],
		State: values["TOOL_STATE"], Config: values["TOOL_CONFIG"], SignedIn: values["TOOL_SIGNED_IN"],
		Install: values["TOOL_INSTALL"], HomeVolume: project + "-home-" + id,
	}, nil
}

// What the reader printed: "NAME=value", a line holding only the marker, and
// so on for every field.
func parseFields(out, marker string) map[string]string {
	values := make(map[string]string)
	for _, segment := range strings.Split(out, "\n"+marker+"\n") {
		if name, value, ok := strings.Cut(segment, "="); ok && segment != "" {
			values[name] = value
		}
	}
	return values
}

// The name of the variable that carries a tool's tag in compose.yaml: the id
// in capitals, its hyphens as underscores.
func tagVar(id string) string {
	return "AVS_" + strings.ToUpper(strings.ReplaceAll(id, "-", "_")) + "_TAG"
}
