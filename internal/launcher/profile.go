package launcher

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
)

// The exit profile: the addresses the outside world must see, and where the
// tunnel connects. It lives in the login Keychain on a Mac, in a file of mode
// 600 anywhere else, or in the file AVS_PROFILE_JSON names — as the shell
// launcher keeps it (lib/secrets.sh, lib/tunnel.sh). Its values are never
// printed by a command of its own; `status` names the addresses, and nothing
// else.
type Profile struct {
	V4, V6 string // the exit's addresses; V6 may be empty
	Host   string // where the tunnel connects
	Port   string // and on which port
	SHA    string // the profile's fingerprint: a tunnel is labelled with it
}

// True when the profile can be read.
func (s *Settings) profileAvailable() bool {
	if s.ProfileJSON != "" {
		return readable(s.ProfileJSON)
	}
	if keychain() {
		_, err := s.fromKeychain()
		return err == nil
	}
	return readable(s.profileFile())
}

// The profile as it is kept, read and validated. From here on it is the
// launch's profile (s.Profile), for whatever needs it next.
func (s *Settings) LoadProfile() (*Profile, error) {
	b, err := s.readProfile()
	if err != nil || len(bytes.TrimSpace(b)) == 0 {
		return nil, errors.New("no exit profile. Set it with 'avs profile set' (the profile as JSON on stdin), 'avs profile import' from another computer (the encrypted blob on stdin), or AVS_PROFILE_JSON.")
	}
	p, err := parseProfile(b)
	if err != nil {
		return nil, err
	}
	p.SHA = fmt.Sprintf("%x", sha256.Sum256(b))
	s.Profile, s.profileSource = p, b
	return p, nil
}

// The profile for a tunnel: loaded, and copied into the run directory — at one
// stable path for the life of the tunnel, since a new path on every launch
// would make compose see a changed configuration and recreate the tunnel under
// running sessions. The same profile is not written twice. Nothing is printed.
func (s *Settings) ProfileForRun() error {
	if _, err := s.LoadProfile(); err != nil {
		return err
	}
	file := s.tunnelProfileFile()
	stored, _ := os.ReadFile(file + ".sha")
	if string(stored) != s.Profile.SHA+"\n" || !readable(file) {
		if err := writeProfile(file, s.profileSource); err != nil {
			return err
		}
		os.WriteFile(file+".sha", []byte(s.Profile.SHA+"\n"), 0o600)
	}
	return nil
}

func (s *Settings) tunnelProfileFile() string {
	return filepath.Join(s.RunDir, "tunnel_profile")
}

// The run directory is the profile's protection on the host (mode 700, as the
// shell launcher makes it); the file itself may be read by others, because
// inside the tunnel container sing-box runs as its own user. Written beside
// its place and renamed over it: a tunnel starting meanwhile reads a whole
// file, or the one before.
func writeProfile(file string, content []byte) error {
	dir := filepath.Dir(file)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return err
	}
	tmp := file + ".new"
	if err := os.WriteFile(tmp, content, 0o600); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0o644); err != nil {
		os.Remove(tmp)
		return err
	}
	return os.Rename(tmp, file)
}

func (s *Settings) readProfile() ([]byte, error) {
	switch {
	case s.ProfileJSON != "":
		return os.ReadFile(s.ProfileJSON)
	case keychain():
		return s.fromKeychain()
	}
	return os.ReadFile(s.profileFile())
}

// A Mac has the Keychain; anywhere else, a file.
func keychain() bool {
	return runtime.GOOS == "darwin" && fileExists("/usr/bin/security")
}

func (s *Settings) fromKeychain() ([]byte, error) {
	return exec.Command("/usr/bin/security", "find-generic-password", "-s", s.Service, "-a", s.Account, "-w").Output()
}

func (s *Settings) profileFile() string {
	config := os.Getenv("XDG_CONFIG_HOME")
	if config == "" {
		home, _ := os.UserHomeDir()
		config = filepath.Join(home, ".config")
	}
	return filepath.Join(config, "avs", "profile")
}

func readable(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	f.Close()
	return true
}

// What the profile says. The addresses are required; where the tunnel
// connects is the endpoint's first peer, or the outbound's server and port
// (443 unless it says another).
func parseProfile(b []byte) (*Profile, error) {
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.UseNumber()
	var node any
	if err := dec.Decode(&node); err != nil {
		return nil, errors.New("the exit profile is damaged: not JSON.")
	}
	p := &Profile{V4: text(at(node, "exit", "ipv4")), V6: text(at(node, "exit", "ipv6"))}
	if p.V4 == "" {
		return nil, errors.New("the exit profile is damaged: no exit.ipv4.")
	}
	if has(node, "endpoint") {
		p.Host, p.Port = text(at(node, "endpoint", "peers", "0", "address")), text(at(node, "endpoint", "peers", "0", "port"))
	} else {
		p.Host, p.Port = text(at(node, "outbound", "server")), text(at(node, "outbound", "server_port"))
		if p.Port == "" {
			p.Port = "443"
		}
	}
	if p.Host == "" || p.Port == "" {
		return nil, errors.New("the exit profile is damaged: no server to reach.")
	}
	return p, nil
}

// A value of the profile by its path, an array by its index.
func at(node any, path ...string) any {
	for _, key := range path {
		switch n := node.(type) {
		case map[string]any:
			node = n[key]
		case []any:
			i := 0
			if _, err := fmt.Sscanf(key, "%d", &i); err != nil || i < 0 || i >= len(n) {
				return nil
			}
			node = n[i]
		default:
			return nil
		}
	}
	return node
}

func has(node any, key string) bool {
	_, ok := node.(map[string]any)[key]
	return ok
}

// A value as `jq -r` prints it: a string as it is, a number as it was written,
// nothing for the rest.
func text(v any) string {
	switch t := v.(type) {
	case string:
		return t
	case json.Number:
		return t.String()
	}
	return ""
}
