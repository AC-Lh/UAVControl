package server

import (
	"net/http"
	"testing"
)

func TestWindowsOnlyEnrollmentAndHeartbeat(t *testing.T) {
	e := newTestEnv(t, nil)
	code, tok, _ := e.req(t, "POST", "/api/v1/enrollment-tokens", map[string]any{
		"group": "Windows", "node_type": "host", "ttl_minutes": 10, "auto_approve": true,
	}, "", nil)
	if code != 201 {
		t.Fatalf("create token: %d %v", code, tok)
	}
	code, data, _ := e.req(t, "POST", "/api/v1/agent/enroll", map[string]any{
		"token": tok["token"], "name": "linux-box", "os": "linux/amd64", "version": "0.3.0",
	}, "", nil)
	if code != 400 || data["code"] != "WINDOWS_ONLY" {
		t.Fatalf("non-windows enroll should be 400 WINDOWS_ONLY, got %d %v", code, data)
	}
	nodeID := createNode(t, e, "", "win-box-01", true)
	code, data, _ = e.req(t, "POST", "/api/v1/agent/heartbeat", map[string]any{
		"node_id": nodeID, "os": "linux/arm64", "metrics": map[string]any{},
	}, "", nil)
	if code != 400 || data["code"] != "WINDOWS_ONLY" {
		t.Fatalf("non-windows heartbeat should be 400 WINDOWS_ONLY, got %d %v", code, data)
	}
}

func TestProgramUploadDefaultsHelpers(t *testing.T) {
	if got := defaultProgramName("VisionTool.exe"); got != "VisionTool" {
		t.Fatalf("defaultProgramName = %q", got)
	}
	if got := defaultProgramName("视觉 程序.exe"); got != "app" {
		t.Fatalf("non-ascii defaultProgramName = %q", got)
	}
	if got := parentDir(`D:\HWM\apps\demo\demo.exe`); got != `D:\HWM\apps\demo` {
		t.Fatalf("parentDir = %q", got)
	}
}

func TestProgramsAndPowerAPI(t *testing.T) {
	e := newTestEnv(t, nil)
	nodeID := createNode(t, e, "", "win-host-01", true)
	if code, data := heartbeat(t, e, nodeID, 20, 0, ""); code != 200 {
		t.Fatalf("heartbeat: %d %v", code, data)
	}

	// 1. 程序清单：禁止挂载解释器
	code, data, _ := e.req(t, "PUT", "/api/v1/nodes/"+nodeID+"/programs", map[string]any{
		"auto_reconcile": true, "interval_sec": 10,
		"manage": []any{map[string]any{"name": "evil", "exe": `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`}},
	}, "", nil)
	if code != 403 || data["code"] != "FORBIDDEN_PROGRAM_EXE" {
		t.Fatalf("interpreter exe should be rejected: %d %v", code, data)
	}
	code, data, _ = e.req(t, "PUT", "/api/v1/nodes/"+nodeID+"/programs", map[string]any{
		"auto_reconcile": true, "interval_sec": 10,
		"manage": []any{map[string]any{
			"name": "vision", "label": "视觉程序", "exe": `C:\HWM\apps\vision.exe`,
			"args": "--cam 0", "work_dir": `C:\HWM\apps`, "desired": "running", "restart_policy": "always",
		}},
	}, "", nil)
	if code != 200 || int(data["count"].(float64)) != 1 {
		t.Fatalf("programs put: %d %v", code, data)
	}
	code, data, _ = e.req(t, "GET", "/api/v1/nodes/"+nodeID+"/programs", nil, "", nil)
	if code != 200 {
		t.Fatalf("programs get: %d %v", code, data)
	}

	// 2. 程序启停与巡检任务派发
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/programs/vision/action", map[string]any{"action": "restart"}, "", nil)
	if code != 202 || data["status"] != "dispatched" {
		t.Fatalf("program action: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/programs/reconcile", map[string]any{}, "", nil)
	if code != 202 || data["status"] != "dispatched" {
		t.Fatalf("program reconcile: %d %v", code, data)
	}

	// 3. 心跳上报程序真实运行状态
	code, data, _ = e.req(t, "POST", "/api/v1/agent/heartbeat", map[string]any{
		"node_id": nodeID, "os": "windows/amd64", "metrics": map[string]any{"cpu_pct": 12.0},
		"programs": []any{map[string]any{"name": "vision", "status": "running", "pid": 4321, "started_at": 1700000000}},
	}, "", nil)
	if code != 200 || data["managed_programs"] == nil {
		t.Fatalf("heartbeat programs: %d %v", code, data)
	}
	var status string
	var pid int
	if err := e.store.DB.QueryRow(`SELECT status,pid FROM managed_programs WHERE node_id=$1 AND name='vision'`, nodeID).Scan(&status, &pid); err != nil {
		t.Fatalf("query program state: %v", err)
	}
	if status != "running" || pid != 4321 {
		t.Fatalf("unexpected program state: status=%s pid=%d", status, pid)
	}

	// 4. 电源：关机派发任务并写事件，WoL 先校验 MAC 与开关
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/power", map[string]any{"action": "shutdown"}, "", nil)
	if code != 202 || data["status"] != "dispatched" {
		t.Fatalf("power shutdown: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/power", map[string]any{"action": "wol"}, "", nil)
	if code != 400 || data["code"] != "BAD_MAC" {
		t.Fatalf("wol without mac should be 400 BAD_MAC, got %d %v", code, data)
	}
	code, data, _ = e.req(t, "PUT", "/api/v1/nodes/"+nodeID+"/power-config", map[string]any{
		"mac": "AA:BB:CC:DD:EE:FF", "wol_enabled": true,
	}, "", nil)
	if code != 200 {
		t.Fatalf("power-config: %d %v", code, data)
	}
	code, data, _ = e.req(t, "POST", "/api/v1/nodes/"+nodeID+"/power", map[string]any{"action": "wol"}, "", nil)
	if code != 202 || data["status"] != "dispatched" {
		t.Fatalf("power wol: %d %v", code, data)
	}
	code, data, _ = e.req(t, "GET", "/api/v1/power-events", nil, "", nil)
	if code != 200 {
		t.Fatalf("power-events: %d %v", code, data)
	}

	// 5. 权限点：关机/重启/WoL 仅 admin 可用（power.control）
	if perm := requiredPermission(http.MethodPost, "/api/v1/nodes/"+nodeID+"/power"); perm != "power.control" {
		t.Fatalf("power permission mismatch: %s", perm)
	}
	if perm := requiredPermission(http.MethodPut, "/api/v1/nodes/"+nodeID+"/programs"); perm != "program.write" {
		t.Fatalf("programs permission mismatch: %s", perm)
	}
	if perm := requiredPermission(http.MethodGet, "/api/v1/nodes/"+nodeID+"/programs"); perm != "program.read" {
		t.Fatalf("programs read permission mismatch: %s", perm)
	}
}
