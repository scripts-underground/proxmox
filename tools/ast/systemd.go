package main

import (
	"iter"
	"strings"

	"mvdan.cc/sh/v3/expand"
	"mvdan.cc/sh/v3/syntax"
)

// systemdHeredocUser is shared by direct writes and recipe renderers. A
// runtime expansion can introduce directives or sections anywhere in the
// unit, so the source can identify a template but cannot prove its user.
func systemdHeredocUser(doc *syntax.Redirect, sourceLines []string) (user string, unit bool) {
	for _, part := range doc.Word.Parts {
		if lit, ok := part.(*syntax.Lit); !ok || strings.Contains(lit.Value, `\`) {
			// Quoting any part of the delimiter makes the body literal.
			return systemdUnitUser(strings.Join(sourceLines, "\n"))
		}
	}
	for _, part := range doc.Hdoc.Parts {
		if _, ok := part.(*syntax.Lit); !ok {
			_, unit = systemdUnitUser(strings.Join(sourceLines, "\n"))
			return "", unit
		}
	}
	// The parser has already joined escaped newlines and stripped <<- tabs.
	// With only literal nodes, Document just removes heredoc escape quoting.
	body, err := expand.Document(nil, doc.Hdoc)
	if err != nil {
		_, unit = systemdUnitUser(strings.Join(sourceLines, "\n"))
		return "", unit
	}
	return systemdUnitUser(body)
}

// systemdLogicalLines follows systemd's config lexer: ignore comment lines
// even within a continuation, and replace an unescaped trailing \ with a space.
func systemdLogicalLines(body string) iter.Seq[string] {
	return func(yield func(string) bool) {
		var pending strings.Builder
		for line := range strings.SplitSeq(body, "\n") {
			line = strings.TrimSuffix(line, "\r")
			if trimmed := strings.TrimSpace(line); strings.HasPrefix(trimmed, "#") || strings.HasPrefix(trimmed, ";") {
				continue
			}
			n := len(line)
			for n > 0 && line[n-1] == '\\' {
				n--
			}
			if (len(line)-n)%2 != 0 {
				pending.WriteString(line[:len(line)-1])
				pending.WriteByte(' ')
				continue
			}
			if pending.Len() != 0 {
				pending.WriteString(line)
				line = pending.String()
				pending.Reset()
			}
			if !yield(strings.TrimSpace(line)) {
				return
			}
		}
		if pending.Len() != 0 {
			yield(strings.TrimSpace(pending.String()))
		}
	}
}

// Use the same logical lines for recognizing a unit and reading its service
// directives. An enabled DynamicUser without a User leaves the user unknown.
func systemdUnitUser(body string) (user string, unit bool) {
	inService, dynamic := false, false
	for line := range systemdLogicalLines(body) {
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			inService = line == "[Service]"
			unit = unit || inService || line == "[Unit]"
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		if !inService || !ok {
			continue
		}
		value = strings.TrimSpace(value)
		switch strings.TrimSpace(key) {
		case "User":
			user = value
		case "DynamicUser":
			switch strings.ToLower(value) {
			case "1", "yes", "y", "true", "t", "on":
				dynamic = true
			case "0", "no", "n", "false", "f", "off":
				dynamic = false
			}
		}
	}
	if user == "" && !dynamic {
		user = "root"
	}
	return user, unit
}
