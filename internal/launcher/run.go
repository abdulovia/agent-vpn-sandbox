package launcher

import (
	"os"
	"strconv"
	"strings"
)

// What every compose command is given: the environment.

// The environment of a compose command: this process's own, and what
// compose.yaml asks for — the checkout, the tags of the images, the user and
// the time zone of the sessions — and, once the profile is loaded, its values.
// A variable named here replaces the environment's own: never two of one name.
func (s *Settings) ComposeEnv() []string {
	vars := map[string]string{}
	for _, kv := range os.Environ() {
		if k, v, ok := strings.Cut(kv, "="); ok {
			vars[k] = v
		}
	}
	put := func(pairs ...string) {
		for i := 0; i+1 < len(pairs); i += 2 {
			vars[pairs[i]] = pairs[i+1]
		}
	}
	put("AVS_ROOT", s.Root, "AVS_TUNNEL_TAG", s.TunnelTag(), "AVS_BASE_TAG", s.BaseTag(),
		"AVS_PROJECT", s.Project, "AVS_UID", strconv.Itoa(s.UID), "AVS_GID", strconv.Itoa(s.GID),
		"AVS_TZ", s.TimeZone, "AVS_SOCKS_PORT", s.SocksPort, "AVS_HOME_VOLUME", s.HomeVolume)
	// compose.yaml names the image of every tool: all of them must resolve.
	for _, id := range s.ToolIDs() {
		put(tagVar(id), s.ToolTag(id))
	}
	if p := s.Profile; p != nil {
		put("AVS_PROFILE_FILE", s.tunnelProfileFile(), "AVS_PROFILE_SHA", p.SHA,
			"AVS_EXPECT_V4", p.V4, "AVS_EXPECT_V6", p.V6, "AVS_EXIT_HOST", p.Host, "AVS_EXIT_PORT", p.Port)
	}
	env := make([]string, 0, len(vars))
	for k, v := range vars {
		env = append(env, k+"="+v)
	}
	return env
}

// The environment with variables of its own replaced or added, by name.
func envWith(env []string, pairs ...string) []string {
	replaced := map[string]bool{}
	for i := 0; i+1 < len(pairs); i += 2 {
		name, _, _ := strings.Cut(pairs[i], "=")
		replaced[name] = true
	}
	out := make([]string, 0, len(env)+len(pairs))
	for _, kv := range env {
		if name, _, _ := strings.Cut(kv, "="); !replaced[name] {
			out = append(out, kv)
		}
	}
	return append(out, pairs...)
}
