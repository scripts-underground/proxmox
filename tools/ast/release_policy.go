package main

import (
	"bytes"
	"fmt"
	"regexp"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

// This is a bounded source policy, not a shell control-flow proof. Literal
// checker calls in LXC/addon update hooks must use the established direct positive
// if and immediately preserve $? in its else branch. Dynamic command names,
// eval, helper indirection and service/runtime behavior remain outside its view.
func validateReleaseChecks(file *syntax.File, collection ScriptType, slug string, violations *[]string) {
	for _, stmt := range file.Stmts {
		fn, ok := stmt.Cmd.(*syntax.FuncDecl)
		if !ok || fn.Name.Value != "update_script" {
			continue
		}
		accepted := map[*syntax.CallExpr]bool{}
		var scopeEdges []bool
		blockedScopes := 0
		root := releaseAnalysisRoot(fn.Body)
		if root != nil {
			syntax.Walk(root, func(node syntax.Node) bool {
				if node == nil {
					if scopeEdges[len(scopeEdges)-1] {
						blockedScopes--
					}
					scopeEdges = scopeEdges[:len(scopeEdges)-1]
					return false
				}
				// A return inside another function, child shell or expansion cannot
				// establish the update hook's terminal status. Do not certify it.
				boundary := false
				switch part := node.(type) {
				case *syntax.FuncDecl, *syntax.CmdSubst, *syntax.ProcSubst, *syntax.CoprocClause:
					boundary = true
				case *syntax.Subshell:
					boundary = node != root
				case *syntax.Stmt:
					boundary = part.Background || part.Coprocess || part.Disown
				case *syntax.BinaryCmd:
					boundary = part.Op.String() == "|" || part.Op.String() == "|&"
				}
				scopeEdges = append(scopeEdges, boundary)
				if boundary {
					blockedScopes++
				}
				if blockedScopes > 0 {
					return true
				}
				clause, ok := node.(*syntax.IfClause)
				if !ok || len(clause.Cond) != 1 || clause.Else == nil || len(clause.Else.Cond) != 0 || clause.Else.Else != nil {
					return true
				}
				condition := clause.Cond[0]
				call, ok := condition.Cmd.(*syntax.CallExpr)
				if !ok || !releaseStatementUndecorated(condition) || !releaseCheckerInputs(call.Assigns) || !isReleaseChecker(call) {
					return true
				}
				otherwise := clause.Else.Then
				if len(otherwise) < 2 {
					return true
				}
				prefix, name := releaseStatusCapture(otherwise[0])
				if name == "" {
					return true
				}
				// Parse the supported contract with the caller's own variable name;
				// compare its complete syntax rather than substring evidence.
				expected, err := syntax.NewParser().Parse(strings.NewReader(fmt.Sprintf("%s%s=$?\n[[ \"$%s\" == 1 ]] || return \"$%s\"\n", prefix, name, name, name)), "release-contract")
				if err == nil && releaseStatementsEqual(otherwise[:2], expected.Stmts) {
					accepted[call] = true
				}
				return true
			})
		}
		syntax.Walk(fn.Body, func(node syntax.Node) bool {
			call, ok := node.(*syntax.CallExpr)
			if ok && isReleaseChecker(call) && !accepted[call] {
				*violations = append(*violations, fmt.Sprintf("  scripts/%s/%s.sh:%d: release check: cannot establish non-1 error propagation; use direct if/else with status=$? (or local status=$?) and [[ \"$status\" == 1 ]] || return \"$status\"", collection, slug, call.Pos().Line()))
			}
			return true
		})
	}
}

// Both `local status=$?` and `status=$?` keep the checker's status. Return the
// declaration prefix and variable name of a single capture, or an empty name.
// The caller still compares the complete statement, including the $? value.
func releaseStatusCapture(stmt *syntax.Stmt) (prefix, name string) {
	switch cmd := stmt.Cmd.(type) {
	case *syntax.DeclClause:
		if cmd.Variant.Value == "local" && len(cmd.Args) == 1 && cmd.Args[0].Name != nil {
			return "local ", cmd.Args[0].Name.Value
		}
	case *syntax.CallExpr:
		if len(cmd.Args) == 0 && len(cmd.Assigns) == 1 && cmd.Assigns[0].Name != nil {
			return "", cmd.Assigns[0].Name.Value
		}
	}
	return "", ""
}

func isReleaseChecker(call *syntax.CallExpr) bool {
	switch literalCommandWord(call) {
	case "check_for_gh_release", "check_for_codeberg_release", "check_for_gl_release", "check_for_gh_tag":
		return true
	}
	return false
}

func releaseStatementUndecorated(stmt *syntax.Stmt) bool {
	return stmt != nil && !stmt.Negated && !stmt.Background && !stmt.Disown && !stmt.Coprocess && len(stmt.Redirs) == 0
}

// A sole synchronous subshell carries the function's terminal result. This does
// not prove its EXIT trap or invocation context preserves that result at runtime.
// Unwrap only this one shell; further child scopes remain analysis boundaries.
func releaseAnalysisRoot(body *syntax.Stmt) syntax.Node {
	if !releaseStatementUndecorated(body) {
		return nil
	}
	switch cmd := body.Cmd.(type) {
	case *syntax.Subshell:
		return cmd
	case *syntax.Block:
		if len(cmd.Stmts) == 1 && releaseStatementUndecorated(cmd.Stmts[0]) {
			if shell, ok := cmd.Stmts[0].Cmd.(*syntax.Subshell); ok {
				return shell
			}
		}
		return cmd
	}
	return nil
}

// These observed command-prefix inputs remain scoped to the checker. This is a
// bounded syntax recognizer, not a restriction on the helpers' runtime API.
func releaseCheckerInputs(assigns []*syntax.Assign) bool {
	seen := map[string]bool{}
	for _, assign := range assigns {
		if assign.Name == nil || assign.Naked || assign.Append || assign.Index != nil || assign.Array != nil {
			return false
		}
		name := assign.Name.Value
		if (name != "UPDATE_FORCE" && name != "var_appversion") || seen[name] {
			return false
		}
		seen[name] = true
		if assign.Value != nil && !releaseScalarParts(assign.Value.Parts) {
			return false
		}
	}
	return true
}

var releaseInputParameterName = regexp.MustCompile(`^[a-zA-Z_][a-zA-Z0-9_]*$`)

func releaseScalarParts(parts []syntax.WordPart) bool {
	for _, part := range parts {
		switch value := part.(type) {
		case *syntax.Lit:
		case *syntax.SglQuoted:
			if value.Dollar {
				return false
			}
		case *syntax.DblQuoted:
			if value.Dollar || !releaseScalarParts(value.Parts) {
				return false
			}
		case *syntax.ParamExp:
			if !plainParam(value) || value.Index != nil || !releaseInputParameterName.MatchString(value.Param.Value) {
				return false
			}
		default:
			return false
		}
	}
	return true
}

func releaseStatementsEqual(actual, expected []*syntax.Stmt) bool {
	if len(actual) != len(expected) {
		return false
	}
	for i := range actual {
		var a, b bytes.Buffer
		printer := syntax.NewPrinter()
		if printer.Print(&a, actual[i]) != nil || printer.Print(&b, expected[i]) != nil || a.String() != b.String() {
			return false
		}
	}
	return true
}
