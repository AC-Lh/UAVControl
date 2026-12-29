package server

import (
	"context"
	"crypto/subtle"
	"net/http"
	"strings"

	"hwm/internal/store"
)

type Principal struct {
	UserID      string
	Username    string
	Role        string
	Permissions map[string]bool
}

func (p *Principal) Can(perm string) bool {
	if p == nil {
		return false
	}
	return p.Permissions[perm]
}

var rolePermissions = map[string][]string{
	"viewer":   {"node.read", "config.read", "policy.read", "audit.read", "system.read", "program.read"},
	"operator": {"node.read", "config.read", "policy.read", "audit.read", "system.read", "program.read",
		"node.write", "cmd.exec", "config.write", "alert.ack", "program.write"},
	"admin": {"node.read", "config.read", "policy.read", "audit.read", "system.read", "program.read",
		"node.write", "cmd.exec", "cmd.exec_danger", "config.write", "alert.ack", "program.write",
		"policy.write", "audit.export", "enroll.write", "system.admin", "power.control"},
}

func principalForUser(u *store.User) *Principal {
	perms := map[string]bool{}
	for _, p := range rolePermissions[u.Role] {
		perms[p] = true
	}
	return &Principal{UserID: u.ID, Username: u.Username, Role: u.Role, Permissions: perms}
}

func localPrincipal() *Principal {
	return principalForUser(&store.User{Username: "local", Role: "admin"})
}

type principalKey struct{}

func principalFromContext(ctx context.Context) *Principal {
	p, _ := ctx.Value(principalKey{}).(*Principal)
	if p == nil {
		return localPrincipal()
	}
	return p
}

// authenticateManagement 解析操作者身份并注入 context。
// AuthMode=required 时强制用户会话（管理口共享令牌仅作自动化引导）；optional 兼容本机免登录。
func (s *Server) authenticateManagement(w http.ResponseWriter, r *http.Request, path string) bool {
	token := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	p := localPrincipal()
	if s.cfg.AuthMode == "required" {
		if path == "/api/v1/auth/login" || path == "/healthz" || path == "/readyz" {
			return true
		}
		u, err := s.store.ValidateSession(token)
		if err != nil {
			writeErr(w, err, "")
			return false
		}
		if u == nil {
			// 共享管理令牌仍可用于自动化脚本，身份记为 mgmt-token（具备管理员权限）。
			if s.cfg.MgmtToken != "" && subtle.ConstantTimeCompare([]byte(token), []byte(s.cfg.MgmtToken)) == 1 {
				p = principalForUser(&store.User{Username: "mgmt-token", Role: "admin"})
			} else {
				writeJSON(w, 401, map[string]any{"code": "AUTH_REQUIRED", "message": "请先登录管理端"})
				return false
			}
		} else {
			p = principalForUser(u)
		}
	} else if token != "" && !strings.HasPrefix(token, "mgmt-") {
		if u, err := s.store.ValidateSession(token); err == nil && u != nil {
			p = principalForUser(u)
		}
	}
	*r = *r.WithContext(context.WithValue(r.Context(), principalKey{}, p))
	return true
}

// requiredPermission 返回指定管理接口所需权限点；空串表示无需额外权限。
func requiredPermission(method, path string) string {
	if !strings.HasPrefix(path, "/api/v1/") || strings.HasPrefix(path, "/api/v1/auth/") {
		return ""
	}
	if path == "/api/v1/system/version" || path == "/api/v1/service-profiles" {
		return "system.read"
	}
	if strings.HasPrefix(path, "/api/v1/users") {
		return "system.admin"
	}
	// Windows 主机电源与挂载程序权限点
	if strings.Contains(path, "/programs") {
		if method == http.MethodGet || method == http.MethodHead {
			return "program.read"
		}
		return "program.write"
	}
	if strings.HasPrefix(path, "/api/v1/power-events") {
		if method == http.MethodGet || method == http.MethodHead {
			return "node.read"
		}
		return "power.control"
	}
	if strings.Contains(path, "/power-config") || strings.HasSuffix(path, "/power") {
		return "power.control"
	}
	if method == http.MethodGet || method == http.MethodHead {
		switch {
		case strings.HasPrefix(path, "/api/v1/audit-logs"):
			return "audit.read"
		case strings.HasPrefix(path, "/api/v1/policies"):
			return "policy.read"
		case strings.HasPrefix(path, "/api/v1/configs"):
			return "config.read"
		case strings.HasPrefix(path, "/api/v1/enrollment-tokens"):
			return "enroll.write"
		default:
			return "node.read"
		}
	}
	switch {
	case strings.HasPrefix(path, "/api/v1/audit-logs/export"):
		return "audit.export"
	case strings.HasPrefix(path, "/api/v1/audit-logs"):
		return "audit.read"
	case strings.HasPrefix(path, "/api/v1/policies"):
		return "policy.write"
	case strings.HasPrefix(path, "/api/v1/enrollment-tokens"):
		return "enroll.write"
	case strings.HasPrefix(path, "/api/v1/configs"):
		return "config.write"
	case strings.HasPrefix(path, "/api/v1/commands"):
		return "cmd.exec"
	case strings.Contains(path, "/processes/") || strings.Contains(path, "/services/") ||
		strings.HasSuffix(path, "/approve") || strings.HasSuffix(path, "/reject") ||
		strings.HasSuffix(path, "/disable") || strings.HasSuffix(path, "/enable") ||
		strings.HasSuffix(path, "/delete") || strings.HasSuffix(path, "/managed-services"):
		return "node.write"
	case strings.HasPrefix(path, "/api/v1/alerts"):
		return "alert.ack"
	default:
		return "node.write"
	}
}

// handleAuthAPI 处理登录、会话、改密与用户管理；返回 true 表示请求已处理。
func (s *Server) handleAuthAPI(w http.ResponseWriter, r *http.Request, path string, p *Principal) (bool, error) {
	switch {
	case path == "/api/v1/auth/login" && r.Method == http.MethodPost:
		body, err := s.decodeBody(r)
		if err != nil {
			return true, err
		}
		u, err := s.store.Authenticate(strVal(body["username"]), strVal(body["password"]))
		if err != nil {
			s.store.AuditBestEffort(strVal(body["username"]), "auth.login", "console", "denied", "")
			return true, err
		}
		token, err := s.store.CreateSession(u.ID)
		if err != nil {
			return true, err
		}
		s.store.AuditBestEffort(u.Username, "auth.login", "console", "ok", "")
		writeJSON(w, 200, map[string]any{"token": token, "user": u, "permissions": rolePermissions[u.Role]})
		return true, nil
	case path == "/api/v1/auth/logout" && r.Method == http.MethodPost:
		token := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		s.store.AuditBestEffort(p.Username, "auth.logout", "console", "ok", "")
		return true, s.store.DeleteSession(token)
	case path == "/api/v1/auth/me" && r.Method == http.MethodGet:
		writeJSON(w, 200, map[string]any{"user": map[string]any{
			"username": p.Username, "role": p.Role, "user_id": p.UserID,
		}, "permissions": rolePermissions[p.Role]})
		return true, nil
	case path == "/api/v1/auth/change-password" && r.Method == http.MethodPost:
		body, err := s.decodeBody(r)
		if err != nil {
			return true, err
		}
		return true, s.store.ChangePassword(p.UserID, strVal(body["old_password"]), strVal(body["new_password"]))
	case path == "/api/v1/users" && r.Method == http.MethodGet:
		list, err := s.store.ListUsers()
		if err != nil {
			return true, err
		}
		writeJSON(w, 200, map[string]any{"users": list})
		return true, nil
	case path == "/api/v1/users" && r.Method == http.MethodPost:
		body, err := s.decodeBody(r)
		if err != nil {
			return true, err
		}
		if err := s.store.CreateUser(strVal(body["username"]), strVal(body["password"]),
			strVal(body["display_name"]), strVal(body["role"])); err != nil {
			return true, err
		}
		s.store.AuditBestEffort(p.Username, "user.create", strVal(body["username"]), "ok", "")
		writeJSON(w, 201, map[string]any{"ok": true})
		return true, nil
	case strings.HasPrefix(path, "/api/v1/users/") && r.Method == http.MethodPut:
		id := strings.TrimPrefix(path, "/api/v1/users/")
		body, err := s.decodeBody(r)
		if err != nil {
			return true, err
		}
		if err := s.store.SetUserStatus(id, strVal(body["status"]), strVal(body["role"])); err != nil {
			return true, err
		}
		s.store.AuditBestEffort(p.Username, "user.update", id, "ok", "")
		writeJSON(w, 200, map[string]any{"ok": true})
		return true, nil
	}
	return false, nil
}
