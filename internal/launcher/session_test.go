package launcher

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestEnvWith(t *testing.T) {
	env := envWith([]string{"A=1", "B=2", "C=3"}, "B=two", "D=4")
	if got, want := strings.Join(env, " "), "A=1 C=3 B=two D=4"; got != want {
		t.Errorf("envWith: %q, want %q", got, want)
	}
}

// compose.yaml asks for variables the environment may carry already — a test
// exports AVS_PROJECT — and each must be in the command's environment once,
// with the value of the launch.
func TestComposeEnvReplacesTheEnvironmentsOwn(t *testing.T) {
	t.Setenv("AVS_PROJECT", "/somewhere/else")
	t.Setenv("AVS_UID", "1000")
	s := &Settings{Root: "/root", Project: "/the/project", UID: 501, GID: 20, TimeZone: "UTC", HomeVolume: "avs-home-toy"}
	env := envOnce(t, s.ComposeEnv())
	for name, want := range map[string]string{"AVS_PROJECT": "/the/project", "AVS_UID": "501", "AVS_GID": "20", "AVS_ROOT": "/root", "AVS_HOME_VOLUME": "avs-home-toy"} {
		if env[name] != want {
			t.Errorf("%s is %q, want %q", name, env[name], want)
		}
	}
	if _, there := env["AVS_PROFILE_FILE"]; there {
		t.Errorf("the profile's values are given before it is loaded: %q", env["AVS_PROFILE_FILE"])
	}
	s.Profile = &Profile{V4: "203.0.113.10", V6: "", SHA: "abc", Host: "192.0.2.1", Port: "51820"}
	env = envOnce(t, s.ComposeEnv())
	for name, want := range map[string]string{"AVS_PROFILE_SHA": "abc", "AVS_EXPECT_V4": "203.0.113.10", "AVS_EXIT_PORT": "51820", "AVS_TUNNEL_TAG": s.TunnelTag()} {
		if env[name] != want {
			t.Errorf("with the profile loaded, %s is %q, want %q", name, env[name], want)
		}
	}
}

// The environment as its names and values; the test fails when a name is in
// it twice.
func envOnce(t *testing.T, env []string) map[string]string {
	t.Helper()
	values := map[string]string{}
	for _, kv := range env {
		name, value, _ := strings.Cut(kv, "=")
		if _, twice := values[name]; twice {
			t.Errorf("%s is in the environment twice", name)
		}
		values[name] = value
	}
	return values
}

// The volume of a project's directory, named as lib/volumes.sh names it: the
// first sixteen hexadecimal digits of the digest of the project's path and the
// directory's. A volume one launcher made serves the other.
func TestVolumeName(t *testing.T) {
	if got, want := volumeName("/srv/work/proj", "node_modules"), "avs-vol-82d00fd4a28faf13"; got != want {
		t.Errorf("volumeName: %s, want %s", got, want)
	}
	if volumeName("/srv/work/proj", "a") == volumeName("/srv/work/proj", "b") {
		t.Errorf("two directories of a project share a volume")
	}
}

// What the project's list says: `./` and a closing slash gone, comments and
// empty lines skipped, and each directory mounted where the session sees it.
func TestProjectVolumes(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, ".avs-volumes"), []byte("./node_modules\n# a comment\n\ndist/\n  build  \n"), 0o644)
	var want []string
	for _, p := range []string{"node_modules", "dist", "build"} {
		want = append(want, "-v", volumeName(dir, p)+":/host"+dir+"/"+p)
	}
	if got := strings.Join(projectVolumes(dir), " "); got != strings.Join(want, " ") {
		t.Errorf("projectVolumes:\n%s\nwant\n%s", got, strings.Join(want, " "))
	}
}

// Without a list of volumes, nothing is mounted and nothing is read.
func TestProjectVolumesWithoutList(t *testing.T) {
	if got := projectVolumes(t.TempDir()); got != nil {
		t.Errorf("no list, no volumes: %q", got)
	}
}

// What `tail -n` and `tail -n 1` print, of a text that ends with a newline or
// does not.
func TestTailAndLastLine(t *testing.T) {
	for text, want := range map[string]string{"a\nb\nc\n": "b\nc\n", "a\nb\nc": "b\nc", "only\n": "only\n", "": ""} {
		if got := tailLines(text, 2); got != want {
			t.Errorf("tailLines(%q): %q, want %q", text, got, want)
		}
	}
	for text, want := range map[string]string{"a\nb\nc\n": "c", "a\n\n": "a", "": "", "\n": ""} {
		if got := lastLine(text); got != want {
			t.Errorf("lastLine(%q): %q, want %q", text, got, want)
		}
	}
	if orNone("") != "no entries" || orNone("egress: ok") != "egress: ok" {
		t.Errorf("orNone")
	}
	for text, want := range map[string]int{"501": 501, "": 0, "12x": 0, "-1": 0} {
		if got := atoi(text); got != want {
			t.Errorf("atoi(%q) = %d, want %d", text, got, want)
		}
	}
}

// The temporary directories a killed launch left behind, older than an hour,
// and nothing else: not the run directory (`avs-run`), not a young one.
func TestRemoveStaleTempDirs(t *testing.T) {
	dir := t.TempDir()
	os.MkdirAll(filepath.Join(dir, "avs.abc123"), 0o755)
	os.MkdirAll(filepath.Join(dir, "avs-run"), 0o755)
	os.MkdirAll(filepath.Join(dir, "avs-abcdef"), 0o755)
	os.WriteFile(filepath.Join(dir, "avs.notadir"), nil, 0o644)
	old := time.Now().Add(-2 * time.Hour)
	os.Chtimes(filepath.Join(dir, "avs.abc123"), old, old)
	os.Chtimes(filepath.Join(dir, "avs-run"), old, old)
	os.Chtimes(filepath.Join(dir, "avs.notadir"), old, old)
	if got := removeStaleTempDirs(dir, time.Now()); got != 1 {
		t.Errorf("removed %d, want the one old directory", got)
	}
	for _, kept := range []string{"avs-run", "avs-abcdef", "avs.notadir"} {
		if !fileExists(filepath.Join(dir, kept)) {
			t.Errorf("%s was removed", kept)
		}
	}
}

// The profile's copy: a private directory, a file others may read, and no
// half of it ever in place of the whole. Windows keeps no modes of a file:
// there the copy is checked whole, and nothing asks for its mode.
func TestWriteProfile(t *testing.T) {
	file := filepath.Join(t.TempDir(), "avs-run", "tunnel_profile")
	if err := writeProfile(file, []byte("{}")); err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" {
		info, err := os.Stat(file)
		if err != nil || info.Mode().Perm() != 0o644 {
			t.Errorf("the copy's mode: %v, %v", info, err)
		}
		dir, err := os.Stat(filepath.Dir(file))
		if err != nil || dir.Mode().Perm() != 0o700 {
			t.Errorf("the run directory's mode: %v, %v", dir, err)
		}
	}
	if err := writeProfile(file, []byte("{\"exit\":1}")); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(file); string(b) != "{\"exit\":1}" {
		t.Errorf("the second write: %q", b)
	}
	if leftovers, _ := filepath.Glob(filepath.Join(filepath.Dir(file), "*")); len(leftovers) != 1 {
		t.Errorf("left beside the copy: %q", leftovers)
	}
}

// What AppleScript is given: a quote in the text does not end the string.
func TestAppleString(t *testing.T) {
	if got, want := appleString(`say "hi"\there`), `"say \"hi\"\\there"`; got != want {
		t.Errorf("appleString: %s, want %s", got, want)
	}
}
