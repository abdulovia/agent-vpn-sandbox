package launcher

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
)

// Images are named by a fingerprint of everything that goes into them, so a
// changed pin, lockfile or script means a new image and an old one is never
// reused by mistake. The lists are the shell launcher's (lib/core.sh, where
// test/lint.sh holds them against the COPY lines of the Dockerfiles), and the
// sums are taken the same way: the two launchers must name one image alike.

var tunnelInputs = []string{
	"tunnel/Dockerfile", "tunnel/entrypoint.sh", "tunnel/avs-iptables",
	"shared/egress-check.sh", "shared/outbound-types", "shared/endpoint-types",
}
var baseInputs = []string{"base/Dockerfile", "base/entrypoint.sh", "shared/egress-check.sh"}

func (s *Settings) TunnelTag() string { return fingerprint(s.Root, tunnelInputs) }
func (s *Settings) BaseTag() string   { return fingerprint(s.Root, baseInputs) }

// The contents of the files, one after the other; a file that cannot be read
// is left out, as `cat` leaves it.
func fingerprint(root string, inputs []string) string {
	sum := sha256.New()
	for _, rel := range inputs {
		if b, err := os.ReadFile(filepath.Join(root, rel)); err == nil {
			sum.Write(b)
		}
	}
	return "v" + hex.EncodeToString(sum.Sum(nil))[:12]
}

// The tag of a tool's image: the base tag, then every file of the tool's
// directory under its path from the checkout — or, for a tool the user brings,
// its one file. From the checkout, as tool_tag does it: the same files are the
// same image wherever the checkout is (#52).
func (s *Settings) ToolTag(id string) string {
	sum := sha256.New()
	fmt.Fprintln(sum, s.BaseTag())
	var files []string
	dir := filepath.Join(s.Root, "tools", id)
	if fileExists(filepath.Join(dir, "tool.sh")) {
		filepath.WalkDir(dir, func(path string, d fs.DirEntry, err error) error {
			if err != nil || !d.Type().IsRegular() || d.Name() == "README.md" {
				return nil
			}
			files = append(files, path)
			return nil
		})
	} else {
		files = append(files, filepath.Join(s.Root, "tools.d", id+".sh"))
	}
	sort.Strings(files)
	for _, path := range files {
		rel, _ := filepath.Rel(s.Root, path)
		fmt.Fprintf(sum, "--- %s\n", filepath.ToSlash(rel)) // the same name on every OS
		if b, err := os.ReadFile(path); err == nil {
			sum.Write(b)
		}
	}
	return "v" + hex.EncodeToString(sum.Sum(nil))[:12]
}

func (s *Settings) TunnelImage() string { return "avs/tunnel:" + s.TunnelTag() }
func (s *Settings) BaseImage() string   { return "avs/base:" + s.BaseTag() }
func (s *Settings) ToolImage(id string) string {
	return "avs/" + id + ":" + s.ToolTag(id)
}
