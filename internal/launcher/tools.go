package launcher

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
)

// A tool is a small file of literal assignments (docs/tools.md): its name,
// its command, how it signs in, where it keeps its account. The built-ins are
// tools/<id>/tool.sh; any other CLI is tools.d/<id>.sh.

type Definition struct {
	ID                          string
	Name, Bin, Exec, Install    string
	Login, LoginURL, LoginPorts string
	State, Config, SignedIn     string
	HomeVolume                  string // its own: the tool's token is not another's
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

// The tool a command is about — the one it names, else the default — and the
// arguments that remain after it. The tool's own home volume is the one
// compose mounts from here on.
func (s *Settings) ToolOf(args []string) (*Definition, []string, error) {
	tool := s.DefaultTool()
	if len(args) > 0 && slices.Contains(s.ToolIDs(), args[0]) {
		tool, args = args[0], args[1:]
	}
	d, err := s.LoadTool(tool)
	if err != nil {
		return nil, nil, err
	}
	s.HomeVolume = d.HomeVolume
	return d, args, nil
}

// LoadTool reads a definition: the file's literal assignments (parseDefinition),
// the values the shell launcher gets when it sources it. A field the file does
// not set is empty.
func (s *Settings) LoadTool(id string) (*Definition, error) {
	file := filepath.Join(s.Root, "tools", id, "tool.sh")
	if !fileExists(file) {
		if file = filepath.Join(s.Root, "tools.d", id+".sh"); !fileExists(file) {
			return nil, fmt.Errorf("unknown tool: %s (known: %s)", id, strings.Join(s.ToolIDs(), " "))
		}
	}
	src, err := os.ReadFile(file)
	if err != nil {
		return nil, fmt.Errorf("the definition of %s could not be read: %w", id, err)
	}
	values, err := parseDefinition(file, src)
	if err != nil {
		return nil, fmt.Errorf("the definition of %s could not be read: %w", id, err)
	}
	return &Definition{
		ID: id, Name: values["TOOL_NAME"], Bin: values["TOOL_BIN"], Exec: values["TOOL_EXEC"],
		Login: values["TOOL_LOGIN"], LoginURL: values["TOOL_LOGIN_URL"], LoginPorts: values["TOOL_LOGIN_PORTS"],
		State: values["TOOL_STATE"], Config: values["TOOL_CONFIG"], SignedIn: values["TOOL_SIGNED_IN"],
		Install: values["TOOL_INSTALL"], HomeVolume: project + "-home-" + id,
	}, nil
}

// The name of the variable that carries a tool's tag in compose.yaml: the id
// in capitals, its hyphens as underscores.
func tagVar(id string) string {
	return "AVS_" + strings.ToUpper(strings.ReplaceAll(id, "-", "_")) + "_TAG"
}
