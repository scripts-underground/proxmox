package main

import (
	"regexp"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

var systemdUnitPath = regexp.MustCompile(`^/(etc|lib|usr/lib)/systemd/system/[A-Za-z0-9_.@:-]+\.(service|timer|socket)$`)

// Match unit text emitted on stdout by a recipe helper and redirected by
// the caller, either directly or through a staged file moved into place.
// No shell commands run and unsupported paths/expansions stay unresolved.
func (w *walker) addRenderedServices(file *syntax.File, services []SystemdService) []SystemdService {
	seen := map[string]bool{}
	for _, service := range services {
		seen[service.Name] = true
	}
	add := func(path, body string) {
		if !systemdUnitPath.MatchString(path) {
			return
		}
		if service, ok := systemdService(path, body); ok && !seen[service.Name] {
			seen[service.Name] = true
			services = append(services, service)
		}
	}
	for _, recipe := range w.recipeOrder {
		renderers := unitRenderers(recipe, w.scriptLines)
		inspect := func(node syntax.Node) bool {
			stmt, ok := node.(*syntax.Stmt)
			if ok {
				body, dest := renderedOutput(stmt, renderers)
				if dest != nil {
					path, _ := sourceIdentityLiteral(dest)
					add(path, body)
				}
			}
			return true
		}
		syntax.Walk(recipe.file, inspect)
		for _, stmt := range file.Stmts {
			fn, ok := stmt.Cmd.(*syntax.FuncDecl)
			if !ok {
				continue
			}
			loaded := false
			syntax.Walk(fn.Body, func(n syntax.Node) bool {
				if call, ok := n.(*syntax.CallExpr); ok && w.recipeLoads[call] == recipe {
					loaded = true
				}
				if loaded {
					inspect(n)
				}
				return true
			})
		}
		findStagedUnits(recipe.file, renderers, add)
	}
	return services
}

func unitRenderers(recipe *bakedRecipe, lines []string) map[string]string {
	renderers := map[string]string{}
	for _, stmt := range recipe.file.Stmts {
		fn, ok := stmt.Cmd.(*syntax.FuncDecl)
		if !ok {
			continue
		}
		syntax.Walk(fn.Body, func(node syntax.Node) bool {
			if _, captured := node.(*syntax.CmdSubst); captured {
				return false
			}
			stmt, ok := node.(*syntax.Stmt)
			if !ok {
				return true
			}
			call := getCallExpr(stmt)
			if call == nil || len(call.Args) != 1 || callExprCommandName(call) != "cat" || len(stmt.Redirs) != 1 {
				return true
			}
			redir := stmt.Redirs[0]
			if redir.Hdoc == nil {
				return true
			}
			body := strings.Join(lines[recipe.line(redir.Hdoc.Pos())-1:recipe.line(redir.Hdoc.End())-1], "\n")
			if isSystemdBody(body) {
				// A renderer can have multiple template branches. Keep a user
				// only when every template agrees; do not invent a branch.
				name := fn.Name.Value
				if previous, exists := renderers[name]; exists {
					a, _ := systemdService("unit.service", previous)
					b, _ := systemdService("unit.service", body)
					if a.User != b.User {
						body = "[Service]\nUser="
					}
				}
				renderers[name] = body
			}
			return true
		})
	}
	return renderers
}

func renderedOutput(stmt *syntax.Stmt, renderers map[string]string) (string, *syntax.Word) {
	if call := getCallExpr(stmt); call != nil && len(stmt.Redirs) == 1 {
		redir := stmt.Redirs[0]
		if body, ok := renderers[callExprCommandName(call)]; ok && redir.Op == syntax.RdrOut && (redir.N == nil || redir.N.Value == "1") {
			return body, redir.Word
		}
	}
	return "", nil
}

type stagedUnit struct {
	loop   string
	path   string
	body   string
	values []string
}

func findStagedUnits(file *syntax.File, renderers map[string]string, add func(path, body string)) {
	// Bash locals are visible to called helpers. Only admit uniquely named
	// literal arrays; other word forms do not provide a finite unit list.
	arrays := map[string][]string{}
	syntax.Walk(file, func(node syntax.Node) bool {
		a, ok := node.(*syntax.Assign)
		if !ok || a.Name == nil || a.Array == nil {
			return true
		}
		var values []string
		if _, duplicate := arrays[a.Name.Value]; !duplicate && !a.Append {
			for _, e := range a.Array.Elems {
				value, literal := sourceIdentityLiteral(e.Value)
				if !literal || e.Index != nil {
					values = nil
					break
				}
				values = append(values, value)
			}
		}
		arrays[a.Name.Value] = values
		return true
	})
	for _, stmt := range file.Stmts {
		fn, ok := stmt.Cmd.(*syntax.FuncDecl)
		if !ok {
			continue
		}
		var staged []stagedUnit
		syntax.Walk(fn.Body, func(node syntax.Node) bool {
			loop, ok := node.(*syntax.ForClause)
			if !ok || loop.Select {
				return true
			}
			iter, ok := loop.Loop.(*syntax.WordIter)
			if !ok {
				return true
			}
			values := literalLoopValues(iter, arrays)
			for _, bodyStmt := range loop.Do {
				for s := bodyStmt; s != nil; {
					if bin, ok := s.Cmd.(*syntax.BinaryCmd); ok && bin.Op == syntax.OrStmt {
						s = bin.X
						continue
					}
					body, output := renderedOutput(s, renderers)
					if output != nil {
						staged = append(staged, stagedUnit{iter.Name.Value, pathTemplate(output, "", ""), body, values})
					}
					call := getCallExpr(s)
					if call != nil && len(call.Args) >= 3 && callExprCommandName(call) == "mv" {
						src, dest := call.Args[len(call.Args)-2], call.Args[len(call.Args)-1]
						path := pathTemplate(src, "", "")
						for _, unit := range staged {
							if path == "" || path != unit.path || iter.Name.Value != unit.loop || !slices.Equal(unit.values, values) {
								continue
							}
							for _, value := range values {
								add(pathTemplate(dest, iter.Name.Value, value), unit.body)
							}
						}
					}
					break
				}
			}
			return false // Do not borrow another loop's stage operations.
		})
	}
}

func literalLoopValues(iter *syntax.WordIter, arrays map[string][]string) []string {
	var values []string
	for _, item := range iter.Items {
		if value, ok := sourceIdentityLiteral(item); ok {
			values = append(values, value)
			continue
		}
		if len(item.Parts) != 1 {
			return nil
		}
		quoted, ok := item.Parts[0].(*syntax.DblQuoted)
		if !ok || quoted.Dollar || len(quoted.Parts) != 1 {
			return nil
		}
		param, ok := quoted.Parts[0].(*syntax.ParamExp)
		if !ok || !plainParam(param) {
			return nil
		}
		index, ok := param.Index.(*syntax.Word)
		if !ok || index.Lit() != "@" || len(arrays[param.Param.Value]) == 0 {
			return nil
		}
		values = append(values, arrays[param.Param.Value]...)
	}
	return values
}

func pathTemplate(word *syntax.Word, variable, value string) string {
	if literal, ok := sourceIdentityLiteral(word); ok {
		return literal
	}
	var result strings.Builder
	for _, part := range wordParts(word) {
		switch p := part.(type) {
		case *syntax.Lit:
			result.WriteString(p.Value)
		case *syntax.ParamExp:
			if !plainParam(p) || p.Index != nil {
				return ""
			}
			if p.Param.Value == variable {
				result.WriteString(value)
			} else {
				result.WriteString("${" + p.Param.Value + "}")
			}
		default:
			return ""
		}
	}
	return result.String()
}
