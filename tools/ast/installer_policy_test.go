package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestInstallerTransportPolicy(t *testing.T) {
	cases := []struct {
		name, body string
		want       int
	}{
		{"curl pipe", `curl -fsSL "$url" | bash`, 1},
		{"wget pipe", `wget -qO- "$url" | sh`, 1},
		{"quiet producer", `$STD curl -fsSL "$url" | bash -s -- update`, 1},
		{"quiet consumer", `curl -fsSL "$url" | $STD sh -s -- -y`, 1},
		{"quiet both", `$STD wget -qO- "$url" | $STD bash -euxs -- 'literal arg'`, 1},
		{"environment", `MODE=yes curl -fsSL "$url" | HOME=/opt $STD bash -s`, 1},
		{"pipe stderr", `curl -fsSL "$url" |& bash -s`, 1},
		{"pipe after installer", `curl -fsSL "$url" | bash -s | tee log`, 1},
		{"pipe before download", `printf input | curl -fsSL "$url" | sh`, 1},
		{"intermediate filter", `curl -fsSL "$url" | sed 's/old/new/' | bash`, 1},
		{"grouped intermediate filter", `curl -fsSL "$url" | (cat | sh)`, 1},
		{"process intermediate filter", `bash <(curl -fsSL "$url" | cat)`, 1},
		{"stdin option terminator", `curl -fsSL "$url" | bash --`, 1},
		{"stdin single dash", `curl -fsSL "$url" | sh -`, 1},
		{"explicit stdin file", `curl -fsSL "$url" | bash /dev/stdin`, 1},
		{"explicit stdin fd", `wget -qO- "$url" | sh /dev/fd/0`, 1},
		{"conditional pipeline", `ready && curl -fsSL "$url" | bash || return $?`, 1},
		{"nested pipeline", `if ready; then (curl -fsSL "$url" | bash -s) | cat; fi`, 1},
		{"compound producer", `{ prepare; curl -fsSL "$url"; } | bash`, 1},
		{"compound consumer", `wget -qO- "$url" | (prepare && sh -s)`, 1},
		{"two producers one consumer", `{ curl -fsSL "$first"; wget -qO- "$second"; } | bash`, 1},
		{"overlapping pipeline observations", `curl -fsSL "$first" | (wget -qO- "$second" | bash)`, 1},
		{"two consumers", `curl -fsSL "$url" | { bash; sh; }`, 2},
		{"nested hook helper", `adapter() { curl -fsSL "$url" | sh; }; adapter`, 1},
		{"executed expansion", `printf '%s' "$(curl -fsSL "$url" | bash)"`, 1},
		{"curl process substitution", `bash <(curl -fsSL "$url")`, 1},
		{"wget process substitution", `$STD sh -eu <(wget -qO- "$url") -y`, 1},
		{"process flags", `$STD bash --noprofile --norc -eu -o pipefail -O extglob -- <(curl -fsSL "$url") update`, 1},
		{"process compound", `bash <(prepare && { curl -fsSL "$url"; })`, 1},
		{"quoted command names", `'curl' -fsSL "$url" | "ba"sh -s`, 1},
		{"process stdin", `bash -s -- update < <(curl -fsSL "$url")`, 1},
		{"process fd zero", `$STD sh 0< <(wget -qO- "$url")`, 1},
		{"last stdin wins", `bash < /dev/null < <(curl -fsSL "$url")`, 1},
		{"same stdin duplicate", `curl -fsSL "$url" | bash 0<&0`, 1},
		{"same stdout duplicate", `curl -fsSL "$url" 1>&1 | sh`, 1},
		{"stderr redirect", `curl -fsSL "$url" 2>log | bash 2>>log`, 1},
		{"multiple shapes", "curl -fsSL \"$url\" | sh\n$STD bash <(curl -fsSL \"$url\")", 2},
		{"curl command substitution", `bash -c "$(curl -fsSL "$url")" -- --unattended`, 1},
		{"wget command substitution", `$STD sh -c "$(wget -qO- "$url")" name -y`, 1},
		{"command substitution backticks", "bash -c \"`curl -fsSL URL`\"", 1},
		{"command cluster", `bash -euxc "$(curl -fsSL "$url")" -s --lxc`, 1},
		{"command cluster trailing flags", `bash -ceu "$(curl -fsSL "$url")"`, 1},
		{"command separate flags", `bash --noprofile --norc -o pipefail -O extglob -c "$(curl URL)"`, 1},
		{"command options after c", `bash -c -e -o pipefail "$(curl URL)"`, 1},
		{"command option terminator", `bash -c -- "$(curl URL)"`, 1},
		{"command overrides stdin option", `bash -sc "$(curl URL)"`, 1},
		{"command login", `bash --login -lc "$(curl URL)"`, 1},
		{"command joined parts", `bash -c "prefix; $(curl URL); suffix"`, 1},
		{"command compound producer", `bash -c "$(prepare && { curl URL | cat; })"`, 1},
		{"command multiple substitutions deduplicated", `bash -c "$(curl URL); $(wget -qO- URL)"`, 1},
		{"command with unrelated stdin", `curl OTHER | bash -c "$(curl URL)" < /dev/null`, 1},
		{"checked helper", `$STD run_downloaded_script "$url" bash update`, 0},
		{"checked adapter", `run_downloaded_script "$url" app_installer 'literal arg'`, 0},
		{"bootstrap footer in hook", `source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc")`, 0},
		{"installed framework source", `. <(curl -fsSL "$REPO_BASE/misc/tools.func")`, 0},
		{"json consumer", `curl -fsSL "$url" | jq -r .version`, 0},
		{"archive consumer", `$STD wget -qO- "$url" | tar -xz`, 0},
		{"key consumer", `curl -fsSL "$url" | gpg --dearmor`, 0},
		{"process data consumer", `diff <(curl -fsSL "$url") local.json`, 0},
		{"quoted examples", `printf '%s\n' 'curl -fsSL URL | bash' "bash <(wget -qO- URL)"`, 0},
		{"comment", `# curl -fsSL URL | bash`, 0},
		{"literal heredoc", "cat <<'EXAMPLE'\ncurl -fsSL URL | bash\nbash <(wget -qO- URL)\nEXAMPLE", 0},
		{"dynamic consumer", `curl -fsSL "$url" | "$shell"`, 0},
		{"dynamic producer", `"$downloader" "$url" | bash`, 0},
		{"dynamic command suffix", `curl${suffix} "$url" | bash`, 0},
		{"dynamic wrapper", `$OTHER bash <(curl -fsSL "$url")`, 0},
		{"wrapper default", `${STD:-silent} bash <(curl -fsSL "$url")`, 0},
		{"quoted wrapper text", `'$STD' bash <(curl -fsSL "$url")`, 0},
		{"quoted wrapper expansion", `"$STD" bash <(curl -fsSL "$url")`, 0},
		{"arbitrary wrapper", `curl -fsSL "$url" | env bash`, 0},
		{"literal command", `bash -c 'echo hello'`, 0},
		{"literal nested shell text", `bash -c 'bash -c "$(curl URL)"'`, 0},
		{"login nested shell text", `su - brew -c 'bash -c "$(curl URL)"'`, 0},
		{"command substitution argv0 only", `bash -c 'echo hello' "$(curl URL)"`, 0},
		{"command substitution positional only", `$STD bash -ec 'echo "$1"' name "$(curl URL)"`, 0},
		{"command substitution script argument", `bash local.sh -c "$(curl URL)"`, 0},
		{"command substitution stdin argument", `bash -s -- -c "$(curl URL)"`, 0},
		{"command substitution option operand", `bash -o "$(curl URL)" -c ':'`, 0},
		{"command noexec", `bash -nc "$(curl URL)"`, 0},
		{"command noexec after c", `bash -c -o noexec "$(curl URL)"`, 0},
		{"command missing operand", `curl URL | bash -c`, 0},
		{"command unknown option", `bash --unknown -c "$(curl URL)"`, 0},
		{"command redirected download", `bash -c "$(curl URL > metadata.json)"`, 0},
		{"command other producer", `bash -c "$(printf 'echo hello')"`, 0},
		{"command nested argument producer", `bash -c "$(printf '%s' "$(curl URL)")"`, 0},
		{"curl metadata outside command", `version=$(curl URL); bash -c 'echo hello'`, 0},
		{"command checked file", `curl -fsSL -o "$file" URL && bash "$file"`, 0},
		{"command heredoc example", "cat <<'EXAMPLE'\nbash -c \"$(curl URL)\"\nEXAMPLE", 0},
		{"fixed command receives data", `curl -fsSL "$url" | bash -c 'cat'`, 0},
		{"cluster command receives data", `curl -fsSL "$url" | bash -ec 'cat'`, 0},
		{"local script receives data", `curl -fsSL "$url" | bash local-script.sh`, 0},
		{"process substitution script argument", `bash local-script.sh <(curl -fsSL "$url")`, 0},
		{"process substitution stdin argument", `bash -s -- <(curl -fsSL "$url")`, 0},
		{"process substitution option operand", `bash -o <(curl -fsSL "$url") local-script.sh`, 0},
		{"output substitution", `bash >(curl -fsSL "$url")`, 0},
		{"joined substitution path", `bash prefix<(curl -fsSL "$url")`, 0},
		{"other substitution producer", `bash <(printf '%s' 'curl -fsSL URL')`, 0},
		{"curl in argument only", `bash <(printf '%s' "$(curl -fsSL "$url")")`, 0},
		{"function declaration is not producer", `{ fetch() { curl -fsSL "$url"; }; printf ':'; } | bash`, 0},
		{"separate commands", `curl -fsSL "$url"; printf ':' | bash`, 0},
		{"replaced stdin", `curl -fsSL "$url" | bash < local-script.sh`, 0},
		{"replaced compound stdin", `curl -fsSL "$url" | { bash; } < local-script.sh`, 0},
		{"replaced process stdin", `bash < <(curl -fsSL "$url") < /dev/null`, 0},
		{"other input descriptor", `bash 3< <(curl -fsSL "$url")`, 0},
		{"redirected producer stdout", `curl -fsSL "$url" >download.sh | bash`, 0},
		{"redirected compound stdout", `{ curl -fsSL "$url"; } >download.sh | bash`, 0},
		{"redirected both outputs", `curl -fsSL "$url" &>download.log | bash`, 0},
		{"redirected stdout fd", `curl -fsSL "$url" 1>&2 | sh`, 0},
		{"redirected process stdout", `bash <(curl -fsSL "$url" >download.sh)`, 0},
		{"disconnected filter output", `curl -fsSL "$url" | cat >download.sh | bash`, 0},
		{"disconnected filter input", `curl -fsSL "$url" | (cat <local.json | bash)`, 0},
		{"disconnected group filter", `curl -fsSL "$url" | { cat <local.json; cat >download.sh; } | bash`, 0},
		{"syntax check only", `curl -fsSL "$url" | bash -n`, 0},
		{"syntax check option", `bash -o noexec <(curl -fsSL "$url")`, 0},
		{"missing option operand", `curl -fsSL "$url" | bash -o`, 0},
		{"unknown literal options", `curl -fsSL "$url" | bash --unknown`, 0},
		{"unknown options", `curl -fsSL "$url" | bash "$options"`, 0},
	}
	for _, c := range cases {
		for _, scriptType := range []ScriptType{TypeLXC, TypeAddon} {
			t.Run(string(scriptType)+"/"+c.name, func(t *testing.T) {
				source := "REPO_BASE=offline\ninstall_script() {\n:\n" + c.body + "\n}\n"
				if scriptType == TypeLXC {
					source += "source <(curl -fsSL \"$REPO_BASE/misc/bootstrap/lxc\") --script-id \"fixture\" -- \"$@\"\n"
				}
				var violations []string
				analyzeScript(source, scriptType, "fixture", &violations)
				if len(violations) != c.want {
					t.Fatalf("violations=%v; want %d installer transport diagnostics", violations, c.want)
				}
				for _, violation := range violations {
					if !strings.Contains(violation, fmt.Sprintf("scripts/%s/fixture.sh:", scriptType)) ||
						!strings.Contains(violation, "installer transport:") || !strings.Contains(violation, "run_downloaded_script") {
						t.Fatalf("unexpected diagnostic: %s", violation)
					}
				}
			})
		}
	}
}

func TestInstallerTransportScopeAndLocations(t *testing.T) {
	for _, hook := range hookNames {
		t.Run(hook, func(t *testing.T) {
			source := "REPO_BASE=offline\n" + hook + "() {\n  $STD bash <(curl -fsSL URL)\n}\n"
			var violations []string
			analyzeScript(source, TypeAddon, "location", &violations)
			if len(violations) != 1 || !strings.Contains(violations[0], "scripts/addon/location.sh:3: installer transport:") {
				t.Fatalf("missing exact consumer location: %v", violations)
			}
		})
	}
	for _, scriptType := range []ScriptType{TypePVE, TypeVM} {
		t.Run(string(scriptType), func(t *testing.T) {
			var violations []string
			analyzeScript("REPO_BASE=offline\ninstall_script() { curl -fsSL URL | bash; }\n", scriptType, "fixture", &violations)
			if len(violations) != 0 {
				t.Fatalf("non-LXC/addon policy changed: %v", violations)
			}
		})
	}
	t.Run("outside hooks", func(t *testing.T) {
		var violations []string
		analyzeScript("REPO_BASE=offline\nhelper() { curl -fsSL URL | bash; }\ncurl -fsSL URL | bash\nsource <(curl -fsSL \"$REPO_BASE/misc/bootstrap/addon_lxc\")\n", TypeAddon, "fixture", &violations)
		if len(violations) != 0 {
			t.Fatalf("non-hook policy changed: %v", violations)
		}
	})
}

func TestMaintainedInstallerTransport(t *testing.T) {
	for _, scriptType := range []ScriptType{TypeLXC, TypeAddon} {
		paths, err := filepath.Glob(filepath.Join("../../scripts", string(scriptType), "*.sh"))
		if err != nil || len(paths) == 0 {
			t.Fatalf("maintained %s inventory: %v", scriptType, err)
		}
		for _, path := range paths {
			t.Run(path, func(t *testing.T) {
				source, err := os.ReadFile(path)
				if err != nil {
					t.Fatal(err)
				}
				file, err := parseBash(string(source), path)
				if err != nil {
					t.Fatal(err)
				}
				var violations []string
				validateInstallerTransport(file, scriptType, strings.TrimSuffix(filepath.Base(path), ".sh"), &violations)
				if len(violations) != 0 {
					t.Fatalf("maintained installer transport: %v", violations)
				}
			})
		}
	}
}
