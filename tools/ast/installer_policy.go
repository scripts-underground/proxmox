package main

import (
	"fmt"
	"slices"
	"strings"

	"mvdan.cc/sh/v3/syntax"
)

// validateInstallerTransport prevents direct streaming/substituted installers in
// LXC/addon hooks. This is not data-flow analysis: dynamic commands, arbitrary
// wrappers, nested shell text and cross-function transfers
// stay outside its view. Framework source calls are not installer invocations.
func validateInstallerTransport(file *syntax.File, scriptType ScriptType, slug string, violations *[]string) {
	if scriptType != TypeLXC && scriptType != TypeAddon {
		return
	}
	for _, stmt := range file.Stmts {
		fn, ok := stmt.Cmd.(*syntax.FuncDecl)
		if !ok || fn.Name == nil || !slices.Contains(hookNames, fn.Name.Value) {
			continue
		}
		reported := map[*syntax.Stmt]bool{}
		syntax.Walk(fn.Body, func(node syntax.Node) bool {
			stmt, ok := node.(*syntax.Stmt)
			if !ok {
				return true
			}
			if pipe, ok := stmt.Cmd.(*syntax.BinaryCmd); ok && (pipe.Op.String() == "|" || pipe.Op.String() == "|&") {
				if installerHasDownloadOutput([]*syntax.Stmt{pipe.X}) {
					for _, consumer := range installerStreamCalls(pipe.Y, true) {
						if _, stdin, _ := installerShellInput(getCallExpr(consumer)); stdin {
							reportInstallerTransport(consumer, scriptType, slug, reported, violations)
						}
					}
				}
			}
			script, stdin, command := installerShellInput(getCallExpr(stmt))
			if stdin {
				// Only the last change to fd 0 supplies the interpreter's input.
				for i := len(stmt.Redirs) - 1; i >= 0; i-- {
					redir := stmt.Redirs[i]
					if redirectChangesStdin(redir) {
						if redir.Op == syntax.RdrIn {
							script = redir.Word
						}
						break
					}
				}
			}
			if installerDownloadSubstitution(script) || installerCommandDownload(command) {
				reportInstallerTransport(stmt, scriptType, slug, reported, violations)
			}
			return true
		})
	}
}

func reportInstallerTransport(stmt *syntax.Stmt, scriptType ScriptType, slug string, reported map[*syntax.Stmt]bool, violations *[]string) {
	if reported[stmt] {
		return
	}
	reported[stmt] = true
	*violations = append(*violations, fmt.Sprintf("  scripts/%s/%s.sh:%d: installer transport: curl/wget supplies unchecked bash/sh source; use run_downloaded_script to check the completed download before execution", scriptType, slug, stmt.Pos().Line()))
}

// Only the existing unquoted, unmodified $STD prefix is an understood wrapper.
func installerCommandArgs(call *syntax.CallExpr) []*syntax.Word {
	if call == nil || len(call.Args) == 0 {
		return nil
	}
	args := call.Args
	if len(args[0].Parts) == 1 {
		if param, ok := args[0].Parts[0].(*syntax.ParamExp); ok && param.Short && plainParam(param) && param.Index == nil && param.Param.Value == "STD" {
			args = args[1:]
		}
	}
	return args
}

// Resolve the script operand, stdin mode or actual -c operand for common literal
// bash/sh options. Unknown options remain unclassified. A command's $0/positionals
// and a local script's arguments never become source operands.
func installerShellInput(call *syntax.CallExpr) (script *syntax.Word, stdin bool, command *syntax.Word) {
	args := installerCommandArgs(call)
	if len(args) == 0 {
		return nil, false, nil
	}
	name, literal := shellLiteralWord(args[0])
	if !literal || (name != "bash" && name != "sh") {
		return nil, false, nil
	}
	options, noexec, commandMode := true, false, false
	for i := 1; i < len(args); i++ {
		arg, literal := shellLiteralWord(args[i])
		if options && literal && (arg == "--" || arg == "-") {
			options = false
			continue
		}
		if options && literal && strings.HasPrefix(arg, "-") && len(arg) > 1 {
			if arg == "--noprofile" || arg == "--norc" || arg == "--posix" || arg == "--login" {
				continue
			}
			for j := 1; j < len(arg); j++ {
				switch arg[j] {
				case 's':
					stdin = true
				case 'c':
					commandMode = true
				case 'n':
					noexec = true
				case 'o', 'O':
					// Only separate literal option operands are understood.
					if j != len(arg)-1 || i+1 == len(args) {
						return nil, false, nil
					}
					i++
					option, ok := shellLiteralWord(args[i])
					if !ok {
						return nil, false, nil
					}
					noexec = noexec || (arg[j] == 'o' && option == "noexec")
				case 'a', 'e', 'f', 'u', 'v', 'x', 'E', 'l':
					// These switches do not select a different source of code.
				default:
					return nil, false, nil
				}
			}
			continue
		}
		if noexec {
			return nil, false, nil
		}
		if commandMode {
			return nil, false, args[i]
		}
		if stdin {
			return nil, true, nil
		}
		if literal && (arg == "/dev/stdin" || arg == "/dev/fd/0") {
			return nil, true, nil
		}
		return args[i], false, nil
	}
	return nil, !noexec && !commandMode, nil
}

// Walk only the selected command operand's syntax, never reparsing quoted text.
// A visible command substitution is unsafe when its connected output contains a
// known downloader. Nested argument substitutions do not supply that stream.
func installerCommandDownload(word *syntax.Word) bool {
	if word == nil {
		return false
	}
	found := false
	syntax.Walk(word, func(node syntax.Node) bool {
		if substitution, ok := node.(*syntax.CmdSubst); ok {
			found = found || installerHasDownloadOutput(substitution.Stmts)
			return false
		}
		return true
	})
	return found
}

func installerDownloadSubstitution(word *syntax.Word) bool {
	if word == nil || len(word.Parts) != 1 {
		return false
	}
	proc, ok := word.Parts[0].(*syntax.ProcSubst)
	return ok && proc.Op.String() == "<(" && installerHasDownloadOutput(proc.Stmts)
}

func installerHasDownloadOutput(stmts []*syntax.Stmt) bool {
	for _, stmt := range stmts {
		for _, producer := range installerStreamCalls(stmt, false) {
			args := installerCommandArgs(getCallExpr(producer))
			if len(args) > 0 {
				name, literal := shellLiteralWord(args[0])
				if literal && (name == "curl" || name == "wget") {
					return true
				}
			}
		}
	}
	return false
}

// Follow connected pipelines through groups, subshells and &&/||. An
// intermediate filter does not establish completed transport before execution.
// Do not walk into arguments, substitutions or function declarations looking
// for a downloader: those commands do not supply this stream directly.
func installerStreamCalls(stmt *syntax.Stmt, input bool) []*syntax.Stmt {
	if stmt == nil {
		return nil
	}
	for _, redir := range stmt.Redirs {
		if (input && redirectChangesStdin(redir)) || (!input && installerRedirectChangesStdout(redir)) {
			return nil
		}
	}
	var stmts []*syntax.Stmt
	switch cmd := stmt.Cmd.(type) {
	case *syntax.CallExpr:
		return []*syntax.Stmt{stmt}
	case *syntax.Block:
		stmts = cmd.Stmts
	case *syntax.Subshell:
		stmts = cmd.Stmts
	case *syntax.BinaryCmd:
		if cmd.Op.String() == "|" || cmd.Op.String() == "|&" {
			near, far := cmd.Y, cmd.X
			if input {
				near, far = cmd.X, cmd.Y
			}
			calls := installerStreamCalls(near, input)
			if installerConnectsStream(near) {
				calls = append(calls, installerStreamCalls(far, input)...)
			}
			return calls
		}
		stmts = []*syntax.Stmt{cmd.X, cmd.Y}
	}
	var calls []*syntax.Stmt
	for _, child := range stmts {
		calls = append(calls, installerStreamCalls(child, input)...)
	}
	return calls
}

// A filter is a possible stream connection only while its syntactic stdin and
// stdout remain connected. This does not infer the filter's runtime behavior.
func installerConnectsStream(stmt *syntax.Stmt) bool {
	if stmt == nil {
		return false
	}
	for _, redir := range stmt.Redirs {
		if redirectChangesStdin(redir) || installerRedirectChangesStdout(redir) {
			return false
		}
	}
	var stmts []*syntax.Stmt
	switch cmd := stmt.Cmd.(type) {
	case *syntax.CallExpr:
		return true
	case *syntax.Block:
		stmts = cmd.Stmts
	case *syntax.Subshell:
		stmts = cmd.Stmts
	case *syntax.BinaryCmd:
		if cmd.Op.String() == "|" || cmd.Op.String() == "|&" {
			return installerConnectsStream(cmd.X) && installerConnectsStream(cmd.Y)
		}
		stmts = []*syntax.Stmt{cmd.X, cmd.Y}
	}
	for _, child := range stmts {
		if installerConnectsStream(child) {
			return true
		}
	}
	return false
}

func installerRedirectChangesStdout(redir *syntax.Redirect) bool {
	if redir.Op.String() == "&>" || redir.Op.String() == "&>>" {
		return true
	}
	if redir.N != nil {
		if strings.TrimLeft(redir.N.Value, "0") != "1" {
			return false
		}
	} else {
		switch redir.Op.String() {
		case ">", ">>", ">&", ">|":
		default:
			return false
		}
	}
	if redir.Op.String() == ">&" {
		fd, literal := shellLiteralWord(redir.Word)
		if literal && strings.TrimLeft(fd, "0") == "1" {
			return false
		}
	}
	return true
}
