package main

import (
	"fmt"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

type bakedRecipe struct {
	file      *syntax.File
	functions []string
	firstLine int
	stripped  []int
}

func (r *bakedRecipe) line(p syntax.Pos) int { return r.firstLine + int(p.Line()) - 1 }

func (r *bakedRecipe) byteCol(p syntax.Pos) int {
	col := int(p.Col())
	if i := int(p.Line()) - 1; i >= 0 && i < len(r.stripped) {
		col += r.stripped[i]
	}
	return col
}

type recipeLoads map[*syntax.CallExpr]*bakedRecipe

// The bundle transports every var_lxc_* value as data. A direct hook load,
// not the spelling of a variable suffix, distinguishes code from data.
func findBakedRecipes(file *syntax.File, src string, lines []string) (map[*syntax.Redirect]*bakedRecipe, recipeLoads, error) {
	loads := map[string][]*syntax.CallExpr{}
	for _, stmt := range file.Stmts {
		fn, ok := stmt.Cmd.(*syntax.FuncDecl)
		if !ok || !slices.Contains(hookNames, fn.Name.Value) {
			continue
		}
		syntax.Walk(fn.Body, func(n syntax.Node) bool {
			if _, nested := n.(*syntax.FuncDecl); nested {
				return false
			}
			if s, ok := n.(*syntax.Stmt); ok {
				if name := recipeLoadVariable(s); strings.HasPrefix(name, "var_lxc_") {
					loads[name] = append(loads[name], getCallExpr(s))
				}
			}
			return true
		})
	}

	bodies := map[*syntax.Redirect]*bakedRecipe{}
	consumers := recipeLoads{}
	for _, stmt := range file.Stmts {
		call := getCallExpr(stmt)
		if call == nil || len(call.Args) != 0 || len(stmt.Redirs) != 0 || stmt.Background || stmt.Negated {
			continue
		}
		for _, assign := range call.Assigns {
			if assign.Name == nil || len(loads[assign.Name.Value]) == 0 {
				continue
			}
			doc := recipeHeredoc(assign, src)
			if doc == nil {
				continue
			}
			first, end := int(doc.Hdoc.Pos().Line()), int(doc.Hdoc.End().Line())
			r := &bakedRecipe{firstLine: first, stripped: make([]int, end-first)}
			var body strings.Builder
			for i, line := range lines[first-1 : end-1] {
				if doc.Op == syntax.DashHdoc {
					trimmed := strings.TrimLeft(line, "\t")
					r.stripped[i] = len(line) - len(trimmed)
					line = trimmed
				}
				body.WriteString(line)
				body.WriteByte('\n')
			}
			parsed, err := parseBash(body.String(), "")
			if err != nil {
				if pe, ok := err.(syntax.ParseError); ok {
					return nil, nil, fmt.Errorf("%d:%d: baked recipe %s: %s", r.line(pe.Pos), r.byteCol(pe.Pos), assign.Name.Value, pe.Text)
				}
				return nil, nil, fmt.Errorf("%d: baked recipe %s: %w", first, assign.Name.Value, err)
			}
			r.file = parsed
			for _, s := range parsed.Stmts {
				if fn, ok := s.Cmd.(*syntax.FuncDecl); ok {
					r.functions = append(r.functions, fn.Name.Value)
				}
			}
			bodies[doc] = r
			for _, load := range loads[assign.Name.Value] {
				consumers[load] = r
			}
		}
	}
	return bodies, consumers, nil
}

func recipeLoadVariable(stmt *syntax.Stmt) string {
	call := getCallExpr(stmt)
	if call == nil || len(call.Args) == 0 {
		return ""
	}
	command := literalCommandWord(call)
	if command == "eval" && len(call.Args) == 2 {
		return quotedVariable(call.Args[1])
	}
	if (command == "source" || command == ".") && len(call.Args) >= 2 {
		path, _ := shellLiteralWord(call.Args[1])
		if path == "/dev/stdin" || path == "/dev/fd/0" {
			// Bash applies redirects in order; only the last change to fd 0
			// can supply the data that source reads.
			for i := len(stmt.Redirs) - 1; i >= 0; i-- {
				redir := stmt.Redirs[i]
				if !redirectChangesStdin(redir) {
					continue
				}
				if redir.Op == syntax.WordHdoc {
					return quotedVariable(redir.Word)
				}
				break
			}
		}
	}
	return ""
}

func redirectChangesStdin(redir *syntax.Redirect) bool {
	if redir.Op == syntax.DplIn {
		// Duplicating fd 0 onto itself leaves its current input in place.
		if fd, ok := shellLiteralWord(redir.Word); ok && fd != "" && strings.TrimLeft(fd, "0") == "" {
			return false
		}
	}
	if redir.N != nil {
		return strings.TrimLeft(redir.N.Value, "0") == ""
	}
	switch redir.Op {
	case syntax.RdrIn, syntax.RdrInOut, syntax.DplIn, syntax.Hdoc, syntax.DashHdoc, syntax.WordHdoc:
		return true
	}
	return false
}

func wordParts(word *syntax.Word) []syntax.WordPart {
	if word == nil {
		return nil
	}
	if len(word.Parts) == 1 {
		if quoted, ok := word.Parts[0].(*syntax.DblQuoted); ok && !quoted.Dollar {
			return quoted.Parts
		}
	}
	return word.Parts
}

func quotedVariable(word *syntax.Word) string {
	if len(word.Parts) == 1 {
		if quoted, ok := word.Parts[0].(*syntax.DblQuoted); ok && !quoted.Dollar && len(quoted.Parts) == 1 {
			if part, ok := quoted.Parts[0].(*syntax.ParamExp); ok && plainParam(part) && part.Index == nil {
				return part.Param.Value
			}
		}
	}
	return ""
}

func plainParam(part *syntax.ParamExp) bool {
	return part.Param != nil && !part.Excl && !part.Length && !part.Width && part.Exp == nil && part.Slice == nil && part.Repl == nil && part.Names == 0
}

// catHeredoc recognizes a simple cat taking a heredoc on stdin, shared by
// recipe captures and service renderers.
func catHeredoc(stmt *syntax.Stmt) *syntax.Redirect {
	call := getCallExpr(stmt)
	if call == nil || len(call.Assigns) != 0 || len(call.Args) != 1 || callExprCommandName(call) != "cat" ||
		len(stmt.Redirs) != 1 || stmt.Background || stmt.Negated {
		return nil
	}
	redir := stmt.Redirs[0]
	if redir.Hdoc != nil && redirectChangesStdin(redir) {
		return redir
	}
	return nil
}

func recipeHeredoc(assign *syntax.Assign, src string) *syntax.Redirect {
	parts := wordParts(assign.Value)
	if assign.Append || assign.Index != nil || len(parts) != 1 {
		return nil
	}
	subst, ok := parts[0].(*syntax.CmdSubst)
	if !ok || len(subst.Stmts) != 1 {
		return nil
	}
	doc := catHeredoc(subst.Stmts[0])
	if doc == nil {
		return nil
	}
	if !strings.ContainsAny(src[doc.Word.Pos().Offset():doc.Word.End().Offset()], "'\"\\") {
		return nil
	}
	return doc
}
