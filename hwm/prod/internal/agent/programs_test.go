package agent

import (
	"log/slog"
	"os"
	"testing"
)

func TestChooseProgramAction(t *testing.T) {
	cases := []struct {
		desired, status, mode string
		force                 bool
		want                  string
	}{
		{"running", "stopped", "always", false, "start"},
		{"running", "stopped", "on-failure", false, ""},
		{"running", "failed", "on-failure", false, "start"},
		{"running", "failed", "never", false, ""},
		{"running", "failed", "never", true, "start"},
		{"running", "running", "always", false, ""},
		{"stopped", "running", "always", false, "stop"},
		{"stopped", "running", "never", false, ""},
		{"stopped", "running", "never", true, "stop"},
	}
	for _, c := range cases {
		got := chooseProgramAction(c.desired, c.status, c.mode, c.force)
		if got != c.want {
			t.Errorf("chooseProgramAction(%s,%s,%s,%v)=%q want %q", c.desired, c.status, c.mode, c.force, got, c.want)
		}
	}
}

func TestSplitProgramArgs(t *testing.T) {
	got := splitProgramArgs(`--config "C:\Program Files\app\cfg.yml" --port 8080`)
	want := []string{"--config", `C:\Program Files\app\cfg.yml`, "--port", "8080"}
	if len(got) != len(want) {
		t.Fatalf("got %v want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("arg %d: got %q want %q", i, got[i], want[i])
		}
	}
}

func TestApplyManagedProgramsAndSnapshot(t *testing.T) {
	a := &Agent{logger: slog.New(slog.NewTextHandler(os.Stderr, nil))}
	raw := map[string]any{
		"auto_reconcile": true,
		"interval_sec":   12,
		"manage": []any{
			map[string]any{
				"name": "vision", "label": "视觉服务", "exe": `C:\HWM\apps\vision.exe`,
				"args": "--cam 0", "work_dir": `C:\HWM\apps`, "desired": "running", "restart_policy": "on-failure",
			},
			map[string]any{
				"name": "hwm-agent", "exe": `C:\HWM\agent.exe`, "desired": "running",
			},
		},
	}
	a.applyManagedPrograms(raw)
	if len(a.managed) != 1 || a.managed[0].Name != "vision" {
		t.Fatalf("expected only vision managed, got %+v", a.managed)
	}
	if a.managed[0].Exe != `C:\HWM\apps\vision.exe` || a.managed[0].WorkDir != `C:\HWM\apps` {
		t.Fatalf("program fields not applied: %+v", a.managed[0])
	}
	snap := a.programSnapshot()
	if len(snap) != 1 || snap[0]["name"] != "vision" || snap[0]["status"] != "unknown" {
		t.Fatalf("unexpected snapshot: %+v", snap)
	}
}
