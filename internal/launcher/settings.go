package launcher

import (
	"bufio"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// Settings is what the shell launcher gathers as it starts (agent-vpn-sandbox,
// lib/core.sh, lib/secrets.sh): the checkout, avs.env next to the launcher, and
// the AVS_* variables — the environment wins over the file. The two launchers
// read the same things, so that one checkout, one profile and one set of
// images serve both.
type Settings struct {
	Root        string // the checkout: compose.yaml, lib/, tools/
	Service     string // the exit profile's Keychain item: its service
	Account     string // and its account
	ProfileJSON string // AVS_PROFILE_JSON: the profile as a file, wherever it is
	IdleStop    int    // AVS_IDLE_STOP: minutes a tunnel outlives its last session
	Tool        string // AVS_TOOL: the tool a bare launch starts
	SocksPort   string // AVS_SOCKS_PORT
	TmpDir      string // a Mac always sets it; a Linux runner does not
	RunDir      string // the profile of the running tunnel lies there
	Project     string // the directory a session sees as its project
	TimeZone    string // the computer's, for the sessions
	UID, GID    int    // the user the containers run as

	HomeVolume    string   // mounted at /home/dev: a tool's own, once a tool is loaded
	Profile       *Profile // the exit profile, once it is loaded
	profileSource []byte   // as it was read, for the tunnel's copy of it
	ours          bool     // this invocation started the tunnel that runs now
	TunnelWait    int      // AVS_TUNNEL_WAIT: seconds a launch waits for a tunnel under running sessions
	StaleAfter    int      // AVS_STALE_AFTER: after which a tunnel without sessions is replaced
}

const project = "avs" // the compose project, and the first word of every name

// Open gathers the settings. It makes the project directory, as the shell
// launcher does, and reads avs.env into this process's environment.
func Open() (*Settings, error) {
	s := &Settings{
		TmpDir:   os.Getenv("TMPDIR"),
		TimeZone: hostTimeZone(),
		UID:      os.Getuid(),
		GID:      os.Getgid(),
	}
	if s.TmpDir == "" {
		s.TmpDir = "/tmp"
	}
	s.RunDir = filepath.Join(strings.TrimSuffix(s.TmpDir, "/"), project+"-run")
	root, err := checkout()
	if err != nil {
		return nil, err
	}
	s.Root = root
	loadEnvFile(filepath.Join(root, project+".env"))
	s.Service = envOr("AVS_PROFILE_SERVICE", "agent-vpn-sandbox")
	s.Account = envOr("AVS_PROFILE_ACCOUNT", "exit-profile")
	s.ProfileJSON = os.Getenv("AVS_PROFILE_JSON")
	s.IdleStop, _ = strconv.Atoi(envOr("AVS_IDLE_STOP", "0"))
	s.Tool = os.Getenv("AVS_TOOL")
	s.SocksPort = envOr("AVS_SOCKS_PORT", "17895")
	s.HomeVolume = project + "-home"
	s.TunnelWait, _ = strconv.Atoi(envOr("AVS_TUNNEL_WAIT", "90"))
	s.StaleAfter, _ = strconv.Atoi(envOr("AVS_STALE_AFTER", "120"))
	s.Project = envOr("AVS_PROJECT", filepath.Join(root, "test", "scratch"))
	os.MkdirAll(s.Project, 0o755)
	return s, nil
}

// The checkout: AVS_ROOT, else the directory of this executable — links
// resolved — or the nearest directory above it that has compose.yaml. The
// shell launcher finds its own the same way, through $0.
func checkout() (string, error) {
	if root := os.Getenv("AVS_ROOT"); root != "" {
		return root, nil
	}
	exe, err := os.Executable()
	if err != nil {
		return "", err
	}
	if real, err := filepath.EvalSymlinks(exe); err == nil {
		exe = real
	}
	for dir := filepath.Dir(exe); ; dir = filepath.Dir(dir) {
		if _, err := os.Stat(filepath.Join(dir, "compose.yaml")); err == nil {
			return dir, nil
		}
		if filepath.Dir(dir) == dir {
			return "", fmt.Errorf("cannot find the checkout from %s: run avs-go from where it was built, or set AVS_ROOT", filepath.Dir(exe))
		}
	}
}

// avs.env, next to the launcher: AVS_* keys only, one KEY=VALUE a line, and
// the environment wins over the file.
func loadEnvFile(path string) {
	f, err := os.Open(path)
	if err != nil {
		return
	}
	defer f.Close()
	lines := bufio.NewScanner(f)
	for lines.Scan() {
		line := lines.Text()
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		if !ok || !strings.HasPrefix(key, "AVS_") {
			continue
		}
		if _, set := os.LookupEnv(key); !set {
			os.Setenv(key, value)
		}
	}
}

// The computer's time zone for the sessions: from /etc/localtime, or from
// /etc/timezone where the link is not one.
func hostTimeZone() string {
	if link, err := os.Readlink("/etc/localtime"); err == nil {
		if i := strings.LastIndex(link, "/zoneinfo/"); i >= 0 {
			return link[i+len("/zoneinfo/"):]
		}
	}
	if b, err := os.ReadFile("/etc/timezone"); err == nil {
		if tz := strings.TrimSpace(string(b)); tz != "" {
			return tz
		}
	}
	return "UTC"
}

func envOr(key, fallback string) string {
	if v, ok := os.LookupEnv(key); ok {
		return v
	}
	return fallback
}

func fileExists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}
