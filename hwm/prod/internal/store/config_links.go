package store

import (
	"fmt"
	"net/url"
	"strings"
)

// parseConfigValues 把配置文本解析成 键 -> 值 映射，仅用于关联字段校验。
// 支持 env / ini / yaml 的常见单行写法，解析失败时返回已解析到的部分。
func parseConfigValues(content, format string) map[string]string {
	out := map[string]string{}
	lines := strings.Split(strings.ReplaceAll(content, "\r\n", "\n"), "\n")
	switch format {
	case "ini":
		section := ""
		for _, raw := range lines {
			line := strings.TrimSpace(raw)
			if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
				continue
			}
			if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
				section = strings.TrimSpace(line[1 : len(line)-1])
				continue
			}
			idx := strings.Index(line, "=")
			if idx <= 0 {
				continue
			}
			key := strings.TrimSpace(line[:idx])
			val := cleanConfigValue(line[idx+1:])
			if section != "" {
				out[section+"."+key] = val
			}
			out[key] = val
		}
	case "yaml":
		for _, raw := range lines {
			if raw == "" || raw[0] == ' ' || raw[0] == '\t' || strings.HasPrefix(raw, "#") {
				continue
			}
			idx := strings.Index(raw, ":")
			if idx <= 0 {
				continue
			}
			key := strings.TrimSpace(raw[:idx])
			out[key] = cleanConfigValue(raw[idx+1:])
		}
	default: // env / key=value
		for _, raw := range lines {
			line := strings.TrimSpace(raw)
			if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
				continue
			}
			line = strings.TrimPrefix(line, "export ")
			idx := strings.Index(line, "=")
			if idx <= 0 {
				continue
			}
			out[strings.TrimSpace(line[:idx])] = cleanConfigValue(line[idx+1:])
		}
	}
	return out
}

func cleanConfigValue(v string) string {
	v = strings.TrimSpace(v)
	// 去除行尾注释（仅当注释前有空格，避免误伤 URL / 令牌中的 #）
	if len(v) > 0 && v[0] != '"' && v[0] != '\'' {
		for i := 1; i < len(v); i++ {
			if v[i] == '#' && (v[i-1] == ' ' || v[i-1] == '\t') {
				v = strings.TrimSpace(v[:i])
				break
			}
		}
	}
	if len(v) >= 2 && ((v[0] == '"' && v[len(v)-1] == '"') || (v[0] == '\'' && v[len(v)-1] == '\'')) {
		v = v[1 : len(v)-1]
	}
	return strings.TrimSpace(v)
}

// extractPort 从 URL（srt://host:8890?...）或监听地址（:8890 / 0.0.0.0:8890）中提取端口。
func extractPort(v string) string {
	v = strings.TrimSpace(v)
	if v == "" {
		return ""
	}
	if strings.Contains(v, "://") {
		if u, err := url.Parse(v); err == nil {
			if p := u.Port(); p != "" {
				return p
			}
		}
	}
	if idx := strings.IndexAny(v, "?"); idx >= 0 {
		v = v[:idx]
	}
	if strings.HasPrefix(v, ":") {
		return strings.TrimSpace(v[1:])
	}
	idx := strings.LastIndex(v, ":")
	if idx < 0 || idx == len(v)-1 {
		return ""
	}
	port := v[idx+1:]
	for i := 0; i < len(port); i++ {
		if port[i] < '0' || port[i] > '9' {
			return ""
		}
	}
	return port
}

// ConfigLinkWarnings 对即将下发的配置做跨档案关联校验，返回不阻断保存的告警列表。
// 仅在同一节点已存在关联档案的下发或读取内容时才进行比对。
func (s *Store) ConfigLinkWarnings(nodeID, cfgPath, content string) []string {
	profile := ProfileByPath(cfgPath)
	if profile == nil {
		return nil
	}
	values := parseConfigValues(content, profile.Format)
	warnings := make([]string, 0)
	seen := map[string]bool{}
	addWarning := func(msg string) {
		if msg == "" || seen[msg] {
			return
		}
		seen[msg] = true
		warnings = append(warnings, msg)
	}
	for _, f := range profile.Fields {
		if f.LinkProfile == "" || f.LinkKey == "" {
			continue
		}
		ownVal := strings.TrimSpace(values[f.Key])
		if ownVal == "" {
			continue
		}
		linked := ProfileByID(f.LinkProfile)
		if linked == nil {
			continue
		}
		otherContent, ok := s.configContentFor(nodeID, linked.Path)
		if !ok {
			continue
		}
		otherValues := parseConfigValues(otherContent, linked.Format)
		otherVal := strings.TrimSpace(otherValues[f.LinkKey])
		if otherVal == "" {
			continue
		}
		mismatch := false
		switch f.LinkKind {
		case "port":
			p1, p2 := extractPort(ownVal), extractPort(otherVal)
			mismatch = p1 != "" && p2 != "" && p1 != p2
		default:
			mismatch = !linkValuesEqual(ownVal, otherVal)
		}
		if mismatch {
			tip := f.LinkTip
			if tip == "" {
				tip = "关联配置需保持一致"
			}
			addWarning(fmt.Sprintf("关联校验：%s=%s 与「%s」%s=%s 不一致（%s）",
				f.Key, ownVal, linked.Name, f.LinkKey, otherVal, tip))
		}
	}
	// 档案内联动规则
	if profile.ID == "vision" {
		if strings.TrimSpace(values["UAV_REQUIRE_AUTH"]) == "1" &&
			strings.TrimSpace(values["UAV_CTRL_ALLOW"]) == "" &&
			strings.TrimSpace(values["UAV_CTRL_TOKEN"]) == "" {
			addWarning("联动校验：UAV_REQUIRE_AUTH=1 但 UAV_CTRL_ALLOW 与 UAV_CTRL_TOKEN 均为空，控制通道 8765 可能不监听")
		}
	}
	return warnings
}

func linkValuesEqual(a, b string) bool {
	a, b = strings.TrimSpace(a), strings.TrimSpace(b)
	if a == b {
		return true
	}
	if isAllDigits(a) && isAllDigits(b) {
		a = strings.TrimLeft(a, "0")
		b = strings.TrimLeft(b, "0")
		if a == "" {
			a = "0"
		}
		if b == "" {
			b = "0"
		}
		return a == b
	}
	return false
}

func isAllDigits(v string) bool {
	if v == "" {
		return false
	}
	if v[0] == '-' {
		v = v[1:]
	}
	if v == "" {
		return false
	}
	for i := 0; i < len(v); i++ {
		if v[i] < '0' || v[i] > '9' {
			return false
		}
	}
	return true
}

// configContentFor 读取节点某路径最近一次下发或读取到的内容，用于关联校验。
func (s *Store) configContentFor(nodeID, path string) (string, bool) {
	var content string
	if err := s.DB.QueryRow(`SELECT content FROM config_files WHERE node_id=$1 AND path=$2`, nodeID, path).Scan(&content); err == nil {
		return content, true
	}
	if err := s.DB.QueryRow(`SELECT content FROM config_observed WHERE node_id=$1 AND path=$2`, nodeID, path).Scan(&content); err == nil {
		return content, true
	}
	return "", false
}
