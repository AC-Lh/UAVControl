package server

import (
	"testing"

	"hwm/internal/store"
)

func TestRBACAndDangerCommandGate(t *testing.T) {
	e := newTestEnv(t, func(cfg *Config) {
		cfg.AuthMode = "required"
	})

	if _, _, err := e.store.EnsureAdmin("admin-pass-12345"); err != nil {
		t.Fatal(err)
	}
	if err := e.store.CreateUser("viewer1", "viewer-pass-12345", "只读", "viewer"); err != nil {
		t.Fatal(err)
	}
	if err := e.store.CreateUser("op1", "operator-pass-12345", "操作员", "operator"); err != nil {
		t.Fatal(err)
	}

	login := func(user, pass string) string {
		t.Helper()
		code, data, _ := e.req(t, "POST", "/api/v1/auth/login", map[string]any{"username": user, "password": pass}, "", nil)
		if code != 200 {
			t.Fatalf("login %s failed: %d %v", user, code, data)
		}
		token, _ := data["token"].(string)
		if token == "" {
			t.Fatalf("login %s returned empty token", user)
		}
		return token
	}
	adminToken := login("admin", "admin-pass-12345")
	viewerToken := login("viewer1", "viewer-pass-12345")
	opToken := login("op1", "operator-pass-12345")
	nodeID := createNode(t, e, adminToken, "pi-rbac-01", true)
	if code, _ := heartbeat(t, e, nodeID, 12, 0, ""); code != 200 {
		t.Fatalf("heartbeat to bring node online: %d", code)
	}

	// 未登录访问管理 API 必须 401
	if code, _, _ := e.req(t, "GET", "/api/v1/overview", nil, "", nil); code != 401 {
		t.Fatalf("unauthenticated overview should be 401, got %d", code)
	}
	// viewer 只读放行，写操作 403
	if code, _, _ := e.req(t, "GET", "/api/v1/nodes", nil, viewerToken, nil); code != 200 {
		t.Fatalf("viewer read nodes should be 200, got %d", code)
	}
	if code, data, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []string{nodeID}, "shell": "bash", "content": "echo ok"}, viewerToken, nil); code != 403 {
		t.Fatalf("viewer command should be 403, got %d %v", code, data)
	}
	if code, _, _ := e.req(t, "PUT", "/api/v1/policies/global/global", map[string]any{}, viewerToken, nil); code != 403 {
		t.Fatalf("viewer policy update should be 403, got %d", code)
	}
	// operator 可执行普通命令，但高危命令必须 403
	if code, data, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []string{nodeID}, "shell": "bash", "content": "echo ok"}, opToken, nil); code != 201 {
		t.Fatalf("operator normal command should be 201, got %d %v", code, data)
	}
	if code, data, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []string{nodeID}, "shell": "bash", "content": "rm -rf /tmp/test"}, opToken, nil); code != 403 {
		t.Fatalf("operator danger command should be 403, got %d %v", code, data)
	}
	// admin 未二次确认也被拒，带 confirm_danger 且具备 cmd.exec_danger 才放行
	if code, _, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []string{nodeID}, "shell": "bash", "content": "sudo shutdown -h now"}, adminToken, nil); code != 403 {
		t.Fatalf("admin danger command without confirm should be 403, got %d", code)
	}
	if code, data, _ := e.req(t, "POST", "/api/v1/commands", map[string]any{
		"node_ids": []string{nodeID}, "shell": "bash", "content": "sudo shutdown -h now",
		"confirm_danger": true}, adminToken, nil); code != 201 {
		t.Fatalf("admin confirmed danger command should be 201, got %d %v", code, data)
	}
	// 审计链记录真实操作者且完整
	code, verify, _ := e.req(t, "GET", "/api/v1/audit-logs/verify", nil, adminToken, nil)
	if code != 200 || verify["ok"] != true {
		t.Fatalf("audit chain broken: %d %v", code, verify)
	}
	code, logsResp, _ := e.req(t, "GET", "/api/v1/audit-logs?limit=100", nil, adminToken, nil)
	if code != 200 {
		t.Fatalf("audit logs read failed: %d", code)
	}
	logs, _ := logsResp["logs"].([]any)
	matched := 0
	for _, raw := range logs {
		row, _ := raw.(map[string]any)
		action, _ := row["action"].(string)
		if action == "auth.denied" || action == "command.denied" || action == "auth.login" {
			if row["actor"] == "local" {
				t.Fatalf("audit actor should be real username, got local for %s", action)
			}
			matched++
		}
	}
	if matched < 4 {
		t.Fatalf("expected audit entries with real actors, got %d", matched)
	}
	// 改密后旧口令失效、登出后令牌失效
	if code, _, _ := e.req(t, "POST", "/api/v1/auth/change-password", map[string]any{
		"old_password": "viewer-pass-12345", "new_password": "viewer-new-pass-12345"}, viewerToken, nil); code != 200 {
		t.Fatalf("change password should be 200, got %d", code)
	}
	if _, err := e.store.Authenticate("viewer1", "viewer-pass-12345"); err == nil {
		t.Fatal("old password should fail")
	}
	if code, _, _ := e.req(t, "POST", "/api/v1/auth/logout", nil, adminToken, nil); code != 200 {
		t.Fatalf("logout should be 200, got %d", code)
	}
	if code, _, _ := e.req(t, "GET", "/api/v1/overview", nil, adminToken, nil); code != 401 {
		t.Fatalf("logged-out token should be 401, got %d", code)
	}
	// 高危正则配置非法时策略保存被拒
	if err := store.ValidatePolicy(map[string]any{"command": map[string]any{"danger_patterns": []any{"[unclosed"}}}); err == nil {
		t.Fatal("invalid danger regex should be rejected")
	}
}

func TestRequiredAuthAcceptsSessionWithMgmtToken(t *testing.T) {
	e := newTestEnv(t, func(cfg *Config) {
		cfg.AuthMode = "required"
		cfg.MgmtToken = "shared-mgmt-token"
	})
	if _, _, err := e.store.EnsureAdmin("admin-pass-12345"); err != nil {
		t.Fatal(err)
	}
	if code, _, _ := e.req(t, "GET", "/api/v1/overview", nil, "", nil); code != 401 {
		t.Fatalf("unauthenticated should be 401, got %d", code)
	}
	code, data, _ := e.req(t, "POST", "/api/v1/auth/login", map[string]any{
		"username": "admin", "password": "admin-pass-12345"}, "", nil)
	if code != 200 {
		t.Fatalf("login should bypass mgmt token, got %d %v", code, data)
	}
	session, _ := data["token"].(string)
	if code, _, _ := e.req(t, "GET", "/api/v1/overview", nil, session, nil); code != 200 {
		t.Fatalf("session token should work with mgmt token enabled, got %d", code)
	}
	if code, _, _ := e.req(t, "GET", "/metrics", nil, "shared-mgmt-token", nil); code != 200 {
		t.Fatalf("mgmt token should still work for metrics, got %d", code)
	}
	if code, _, _ := e.req(t, "GET", "/metrics", nil, "", nil); code != 401 {
		t.Fatalf("metrics without token should be 401, got %d", code)
	}
}
