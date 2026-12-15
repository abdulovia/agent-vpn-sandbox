package launcher

import (
	"fmt"
	"strings"
)

// A definition is read, never run: it is a list of literal assignments, one a
// line —
//
//	TOOL_NAME="Codex CLI"          # in double quotes: nothing a shell would expand
//	TOOL_SIGNED_IN='test -s /x'    # in single quotes: anything but a quote of its own
//	TOOL_STATE=/home/dev/.codex    # a bare word
//
// — with comments from a `#` after a blank, and a quoted value that may hold
// more than a line. The shell launcher sources the same file and gets the same
// values; definition_test.go holds the two readers together, bash being the
// reference. A value may be a command (`TOOL_SIGNED_IN`, `TOOL_LOGIN`): it
// runs inside the tool's own image, where the launcher sends it — never on the
// host, where it was read.
func parseDefinition(name string, src []byte) (map[string]string, error) {
	// Either line ending: a checkout on Windows has the other one.
	p := &definition{text: strings.ReplaceAll(string(src), "\r\n", "\n"), name: name, line: 1}
	values := make(map[string]string)
	for {
		p.skipSpaceAndComments()
		if p.done() {
			return values, nil
		}
		key, line := p.word(), p.line
		if !strings.HasPrefix(key, "TOOL_") || p.peek() != '=' {
			return nil, fmt.Errorf("%s, line %d: a definition is assignments to TOOL_* variables, and nothing else", name, line)
		}
		p.next()
		value, err := p.value()
		if err != nil {
			return nil, err
		}
		blank := p.skipBlanks()
		if blank && p.peek() == '#' {
			p.skipLine()
		}
		if !p.done() && p.peek() != '\n' {
			return nil, fmt.Errorf("%s, line %d: something follows the value of %s; a comment starts with `#`, after a blank", name, p.line, key)
		}
		values[key] = value
	}
}

type definition struct {
	text string
	name string
	pos  int
	line int
}

func (p *definition) done() bool { return p.pos >= len(p.text) }

// The character at the point of reading; a zero at the end of the text.
func (p *definition) peek() byte {
	if p.done() {
		return 0
	}
	return p.text[p.pos]
}

func (p *definition) next() byte {
	c := p.text[p.pos]
	if c == '\n' {
		p.line++
	}
	p.pos++
	return c
}

// Blank lines, comments, and the blanks before an assignment.
func (p *definition) skipSpaceAndComments() {
	for !p.done() {
		switch c := p.peek(); {
		case c == ' ' || c == '\t' || c == '\n':
			p.next()
		case c == '#':
			p.skipLine()
		default:
			return
		}
	}
}

// The blanks at the point of reading; whether there were any.
func (p *definition) skipBlanks() bool {
	blank := false
	for p.peek() == ' ' || p.peek() == '\t' {
		p.next()
		blank = true
	}
	return blank
}

func (p *definition) skipLine() {
	for !p.done() && p.peek() != '\n' {
		p.next()
	}
}

// Letters, digits and underscores, as far as they go.
func (p *definition) word() string {
	start := p.pos
	for !p.done() && isNameByte(p.peek()) {
		p.next()
	}
	return p.text[start:p.pos]
}

// A value: a bare word, or one string in quotes of either kind. Two pieces
// side by side — `"a"b` — are not a definition: a value is quoted whole.
func (p *definition) value() (string, error) {
	// A complaint names the line the value starts on: where a quote is opened,
	// not where the text gives up on finding its pair.
	line := p.line
	switch p.peek() {
	case '\'':
		p.next()
		start := p.pos
		for !p.done() && p.peek() != '\'' {
			p.next()
		}
		if p.done() {
			return "", fmt.Errorf("%s, line %d: a value in single quotes is not closed", p.name, line)
		}
		value := p.text[start:p.pos]
		p.next()
		return value, nil
	case '"':
		p.next()
		var b strings.Builder
		for !p.done() && p.peek() != '"' {
			if c := p.peek(); c == '$' || c == '`' || c == '\\' {
				return "", fmt.Errorf("%s, line %d: a value in double quotes holds %q, which a shell reads as an expansion or an escape: single quotes keep everything as it is", p.name, p.line, string(c))
			}
			b.WriteByte(p.next())
		}
		if p.done() {
			return "", fmt.Errorf("%s, line %d: a value in double quotes is not closed", p.name, line)
		}
		p.next()
		return b.String(), nil
	}
	start := p.pos
	for !p.done() && isBareByte(p.peek()) {
		p.next()
	}
	if p.pos == start {
		return "", fmt.Errorf("%s, line %d: a value is a word, or a string in quotes", p.name, line)
	}
	return p.text[start:p.pos], nil
}

func isNameByte(c byte) bool {
	return c == '_' || 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z' || '0' <= c && c <= '9'
}

// What a bare word is made of: a name's characters, and the punctuation of a
// path or a list that needs no quoting. A blank, a quote or a `$` ends the
// word, and the line is then not an assignment.
func isBareByte(c byte) bool {
	return isNameByte(c) || strings.IndexByte("-./:+=@%,#", c) >= 0
}
