package main

import "testing"

func TestSystemdDynamicUser(t *testing.T) {
	const path = "/etc/systemd/system/worker.service"
	for _, tc := range []struct{ name, unit, user string }{
		{"enabled", "DynamicUser=yes", ""},
		{"boolean alias", "DynamicUser = ON", ""},
		{"explicit user", "DynamicUser=yes\nUser=worker", "worker"},
		{"empty user", "User=\nDynamicUser=yes", ""},
		{"disabled", "DynamicUser=yes\nDynamicUser=no", "root"},
		{"continued argument", "ExecStart=/bin/echo \\\nDynamicUser=yes", "root"},
		{"comments inside continuation", "ExecStart=/bin/echo \\\n # a comment\n ; another comment\nUser=nobody", "root"},
		{"continued boolean", "DynamicUser=\\\n yes", ""},
		{"continued user", "User=\\\n worker", "worker"},
		{"continued section lookalike", "ExecStart=/bin/echo \\\n[Unit]\nDynamicUser=yes", ""},
		{"escaped backslash", "ExecStart=/bin/echo \\\\\nDynamicUser=yes", ""},
		{"backslash before trailing space", "ExecStart=/bin/echo \\ \nDynamicUser=yes", ""},
		{"absent", "", "root"},
		{"other section", "[Unit]\nDynamicUser=yes", "root"},
		{"user in other section", "[Unit]\nUser=nobody", "root"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			body := "[Service]\n" + tc.unit + "\n"
			if service, ok := systemdService(path, body); !ok || service.User != tc.user {
				t.Errorf("direct service = %+v, want user %q", service, tc.user)
			}
			recipe := "render() {\ncat <<'UNIT'\n" + body + "UNIT\n}"
			ast := analyzeRenderedRecipe(t, recipe, "  render > "+path)
			if len(ast.SystemdServices) != 1 || ast.SystemdServices[0].User != tc.user {
				t.Errorf("rendered services = %+v, want one service with user %q", ast.SystemdServices, tc.user)
			}
			if tc.user == "" && len(ast.Users) != 0 {
				t.Errorf("users = %+v, want no inferred user", ast.Users)
			}
		})
	}
}

func TestSystemdBodyRequiresLogicalSection(t *testing.T) {
	const path = "/etc/systemd/system/worker.service"
	for _, body := range []string{"# [Unit]\n", "key=\\\n[Service]\n"} {
		if service, ok := systemdService(path, body); ok {
			t.Errorf("direct service = %+v for %q without a section", service, body)
		}
		ast := analyzeRenderedRecipe(t, "render() {\ncat <<'UNIT'\n"+body+"UNIT\n}", "  render > "+path)
		if len(ast.SystemdServices) != 0 {
			t.Errorf("rendered services = %+v for %q without a section", ast.SystemdServices, body)
		}
	}
}
