package launcher

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// Docker and compose through their command lines, as the shell launcher talks
// to them. Through its API, with no parsing of text, is #35.

func docker(env []string, args ...string) (string, error) {
	return command(env, "docker", args...)
}

// Runs a command with an environment of its own; its output when it succeeds,
// and its last words when it does not.
func command(env []string, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Env = env
	var out, words bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &words
	if err := cmd.Run(); err != nil {
		return out.String(), fmt.Errorf("%s %s: %w: %s", name, strings.Join(args, " "), err, strings.TrimSpace(words.String()))
	}
	return out.String(), nil
}

// Runs a command with an environment of its own; what it wrote to either
// stream, in the order it wrote it, and its error when it failed.
func commandCombined(env []string, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	cmd.Env = env
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	err := cmd.Run()
	return out.String(), err
}

// Whether Docker can be reached, with the shell launcher's message.
func dockerOK() error {
	if _, err := docker(os.Environ(), "info", "--format", "{{.ServerVersion}}"); err != nil {
		return errors.New("Docker is not running, or this user cannot reach its socket. Start Docker and try again.")
	}
	return nil
}

func imagesExist(images ...string) bool {
	_, err := docker(os.Environ(), append([]string{"image", "inspect"}, images...)...)
	return err == nil
}

// The images of the checkout's project that are not the current ones.
func staleImages(current ...string) int {
	out, _ := docker(os.Environ(), "images", "--format", "{{.Repository}}:{{.Tag}}")
	keep := map[string]bool{}
	for _, image := range current {
		keep[image] = true
	}
	n := 0
	for _, line := range strings.Split(out, "\n") {
		if strings.HasPrefix(line, project+"/") && !keep[line] {
			n++
		}
	}
	return n
}

// The arguments of a compose command, with the checkout's files as lib/core.sh
// names them: its own, and the one for the tools a user added when there is
// one. (The file of a sign-in's published ports is for the life of that
// sign-in's tunnel only.)
func (s *Settings) composeArgs(args ...string) []string {
	files := []string{"-f", filepath.Join(s.Root, "compose.yaml")}
	if user := filepath.Join(s.Root, "tools.d", "compose.yaml"); fileExists(user) {
		files = append(files, "-f", user)
	}
	argv := append([]string{"compose", "--project-directory", s.Root}, files...)
	return append(argv, args...)
}

// compose: its output when it succeeds, and the reason when it does not.
func (s *Settings) compose(env []string, args ...string) (string, error) {
	return docker(env, s.composeArgs(args...)...)
}

// compose, with what it wrote to either stream — a log, or a check's verdict.
func (s *Settings) composeCombined(env []string, args ...string) (string, error) {
	return commandCombined(env, "docker", s.composeArgs(args...)...)
}
