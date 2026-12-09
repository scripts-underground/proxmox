package main

import (
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

// shellLiteralWord decodes one complete Bash word without evaluating it.
// Only ordinary literal parts are supported. Words that could need further
// expansion (including unquoted glob, brace or tilde syntax) stay unresolved.
func shellLiteralWord(word *syntax.Word) (string, bool) {
	if word == nil || len(word.Parts) == 0 {
		return "", false
	}
	// A lone opening bracket is the test builtin, not a glob expression.
	if word.Lit() == "[" {
		return "[", true
	}
	var value strings.Builder
	for i, part := range word.Parts {
		switch p := part.(type) {
		case *syntax.Lit:
			if (i == 0 && strings.HasPrefix(p.Value, "~")) || !appendShellLiteral(&value, p.Value, false) {
				return "", false
			}
		case *syntax.SglQuoted:
			if p.Dollar {
				return "", false
			}
			value.WriteString(p.Value)
		case *syntax.DblQuoted:
			if p.Dollar {
				return "", false
			}
			for _, item := range p.Parts {
				lit, ok := item.(*syntax.Lit)
				if !ok || !appendShellLiteral(&value, lit.Value, true) {
					return "", false
				}
			}
		default:
			return "", false
		}
	}
	return value.String(), true
}

func appendShellLiteral(out *strings.Builder, raw string, doubleQuoted bool) bool {
	for i := 0; i < len(raw); i++ {
		b := raw[i]
		if b == '\\' && i+1 < len(raw) {
			next := raw[i+1]
			if !doubleQuoted || strings.ContainsRune("\\\"$`\n", rune(next)) {
				i++
				if next != '\n' {
					out.WriteByte(next)
				}
				continue
			}
		}
		if !doubleQuoted && strings.ContainsRune("*?[{", rune(b)) {
			return false
		}
		out.WriteByte(b)
	}
	return true
}

// literalCommandWord retains path qualification for exact command matching.
func literalCommandWord(call *syntax.CallExpr) string {
	if call == nil || len(call.Args) == 0 {
		return ""
	}
	name, _ := shellLiteralWord(call.Args[0])
	return name
}
