package store

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"regexp"
	"strings"

	"hwm/internal/danger"
)

// DefaultDangerPatterns 返回高危命令内容黑名单的独立副本（可由策略覆盖扩展）。
func DefaultDangerPatterns() []any {
	out := make([]any, 0, len(danger.DefaultPatterns))
	for _, p := range danger.DefaultPatterns {
		out = append(out, p)
	}
	return out
}

// 下行命令字段白名单（H21）：host/path 会拼进 shell 命令，必须拒绝元字符
var (
	downlinkHostRe = regexp.MustCompile(`^[A-Za-z0-9._:\-\[\]]{1,128}$`)
	downlinkPathRe = regexp.MustCompile(`^[A-Za-z0-9._~/\-]{0,128}$`)
)

func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

const PolicySchemaVersion = 1

var DefaultPolicy = map[string]any{
	"downlink": map[string]any{
		"enabled":      true,
		"inflight_max": float64(8),
		"video": map[string]any{
			"enabled":       true,
			"protocol":      "udp",
			"host":          "0.0.0.0",
			"port":          float64(5600),
			"path":          "/video",
			"codec":         "h264",
			"bitrate_kbps":  float64(4000),
			"fps":           float64(30),
			"start_command": "",
			"stop_command":  "",
		},
		"data": map[string]any{
			"enabled":       true,
			"protocol":      "tcp",
			"host":          "0.0.0.0",
			"port":          float64(5700),
			"path":          "/data",
			"interval_ms":   float64(1000),
			"start_command": "",
			"stop_command":  "",
		},
	},
	"metrics": map[string]any{"interval_sec": float64(2)},
	"agent": map[string]any{
		"heartbeat_interval_sec": float64(2),
		"heartbeat_timeout_sec":  float64(15),
	},
	"proc": map[string]any{
		"monitor_interval_sec": float64(10),
		"monitor_max_items":    float64(20),
		"log_tail_lines_max":   float64(2000),
	},
	"command": map[string]any{
		"timeout_sec_default":    float64(60),
		"timeout_sec_max":        float64(3600),
		"output_max_bytes":       float64(2097152),
		"shell_allow":            []any{"bash", "cmd", "powershell"},
		"danger_patterns":        DefaultDangerPatterns(),
		"danger_confirm_required": true,
	},
	"file":       map[string]any{"max_size_mb": float64(2048)},
	"configpush": map[string]any{"backup_keep": float64(3), "first_batch_count": float64(1), "rollout_batch_pct": []any{float64(10), float64(100)}, "operator_path_prefixes": []any{}},
	"upgrade":    map[string]any{"signature_required": true},
	"alert": map[string]any{
		"cpu_pct": float64(90), "cpu_duration_sec": float64(300),
		"mem_pct": float64(90), "mem_duration_sec": float64(300),
		"disk_pct": float64(85), "offline_sec": float64(60), "service_down_sec": float64(30),
	},
}

type policyRule struct {
	kind   string // bool, int, string, enum, strings, ints, object
	lo     int
	hi     int
	minLen int
	maxLen int
	values []string
	fields map[string]policyRule
}

var policySchema = map[string]map[string]policyRule{
	"downlink": {
		"enabled":      {kind: "bool"},
		"inflight_max": {kind: "int", lo: 1, hi: 64},
		"video": {kind: "object", fields: map[string]policyRule{
			"enabled":       {kind: "bool"},
			"protocol":      {kind: "enum", values: []string{"udp", "rtp", "tcp"}},
			"host":          {kind: "string", minLen: 1, maxLen: 128},
			"port":          {kind: "int", lo: 1, hi: 65535},
			"path":          {kind: "string", minLen: 0, maxLen: 128},
			"codec":         {kind: "enum", values: []string{"h264", "h265", "mjpeg"}},
			"bitrate_kbps":  {kind: "int", lo: 100, hi: 50000},
			"fps":           {kind: "int", lo: 1, hi: 120},
			"start_command": {kind: "string", minLen: 0, maxLen: 512},
			"stop_command":  {kind: "string", minLen: 0, maxLen: 512},
		}},
		"data": {kind: "object", fields: map[string]policyRule{
			"enabled":       {kind: "bool"},
			"protocol":      {kind: "enum", values: []string{"tcp", "udp", "ws"}},
			"host":          {kind: "string", minLen: 1, maxLen: 128},
			"port":          {kind: "int", lo: 1, hi: 65535},
			"path":          {kind: "string", minLen: 0, maxLen: 128},
			"interval_ms":   {kind: "int", lo: 100, hi: 60000},
			"start_command": {kind: "string", minLen: 0, maxLen: 512},
			"stop_command":  {kind: "string", minLen: 0, maxLen: 512},
		}},
	},
	"metrics": {
		"interval_sec": {kind: "int", lo: 2, hi: 30},
	},
	"agent": {
		"heartbeat_interval_sec": {kind: "int", lo: 2, hi: 30},
		"heartbeat_timeout_sec":  {kind: "int", lo: 6, hi: 120},
	},
	"proc": {
		"monitor_interval_sec": {kind: "int", lo: 5, hi: 60},
		"monitor_max_items":    {kind: "int", lo: 1, hi: 50},
		"log_tail_lines_max":   {kind: "int", lo: 100, hi: 2000},
	},
	"command": {
		"timeout_sec_default":     {kind: "int", lo: 1, hi: 3600},
		"timeout_sec_max":         {kind: "int", lo: 1, hi: 3600},
		"output_max_bytes":        {kind: "int", lo: 65536, hi: 2097152},
		"shell_allow":             {kind: "strings"},
		"danger_patterns":         {kind: "strings"},
		"danger_confirm_required": {kind: "bool"},
	},
	"file": {
		"max_size_mb": {kind: "int", lo: 1, hi: 20480},
	},
	"configpush": {
		"backup_keep":            {kind: "int", lo: 1, hi: 10},
		"first_batch_count":      {kind: "int", lo: 1, hi: 20},
		"rollout_batch_pct":      {kind: "ints"},
		"operator_path_prefixes": {kind: "strings"},
	},
	"upgrade": {
		"signature_required": {kind: "bool"},
	},
	"alert": {
		"cpu_pct":          {kind: "int", lo: 1, hi: 100},
		"cpu_duration_sec": {kind: "int", lo: 1, hi: 3600},
		"mem_pct":          {kind: "int", lo: 1, hi: 100},
		"mem_duration_sec": {kind: "int", lo: 1, hi: 3600},
		"disk_pct":         {kind: "int", lo: 1, hi: 100},
		"offline_sec":      {kind: "int", lo: 10, hi: 600},
		"service_down_sec": {kind: "int", lo: 5, hi: 600},
	},
}

func DeepMerge(base, override map[string]any) map[string]any {
	out := make(map[string]any, len(base))
	for k, v := range base {
		if m, ok := v.(map[string]any); ok {
			cp := make(map[string]any, len(m))
			for mk, mv := range m {
				cp[mk] = mv
			}
			out[k] = cp
		} else if list, ok := v.([]any); ok {
			cp := make([]any, len(list))
			copy(cp, list)
			out[k] = cp
		} else {
			out[k] = v
		}
	}
	for k, v := range override {
		if om, ok := v.(map[string]any); ok {
			if bm, ok2 := out[k].(map[string]any); ok2 {
				out[k] = DeepMerge(bm, om)
				continue
			}
		}
		out[k] = v
	}
	return out
}

func asInt(v any) (int, bool) {
	switch n := v.(type) {
	case float64:
		if math.IsNaN(n) || math.IsInf(n, 0) || n != math.Trunc(n) {
			return 0, false
		}
		return int(n), true
	case int:
		return n, true
	case int64:
		return int(n), true
	case json.Number:
		i, err := n.Int64()
		return int(i), err == nil
	default:
		return 0, false
	}
}

func ValidatePolicy(cfg map[string]any) error {
	if cfg == nil {
		return fmt.Errorf("策略必须是 JSON 对象")
	}
	for section, raw := range cfg {
		rules, ok := policySchema[section]
		if !ok {
			return fmt.Errorf("未知配置段: %s", section)
		}
		values, ok := raw.(map[string]any)
		if !ok {
			return fmt.Errorf("配置段 %s 必须是对象", section)
		}
		if err := validatePolicyValues(section, values, rules); err != nil {
			return err
		}
	}
	if up, ok := cfg["upgrade"].(map[string]any); ok {
		if sig, exists := up["signature_required"]; exists {
			if b, ok := sig.(bool); !ok || !b {
				return fmt.Errorf("upgrade.signature_required 为安全硬约束，不可关闭")
			}
		}
	}
	if cp, ok := cfg["configpush"].(map[string]any); ok {
		if _, exists := cp["allow_symlink_target"]; exists {
			return fmt.Errorf("configpush.allow_symlink_target 为固定安全约束，不可配置")
		}
	}
	// H21：下行命令的 host/path 会拼进 shell 命令，入口即拒绝非法字符
	if dl, ok := cfg["downlink"].(map[string]any); ok {
		for _, sec := range []string{"video", "data"} {
			m, ok := dl[sec].(map[string]any)
			if !ok {
				continue
			}
			if h, ok := m["host"].(string); ok && !downlinkHostRe.MatchString(h) {
				return fmt.Errorf("downlink.%s.host 含非法字符（仅允许字母数字与 . _ : - [ ]）", sec)
			}
			if p, ok := m["path"].(string); ok && !downlinkPathRe.MatchString(p) {
				return fmt.Errorf("downlink.%s.path 含非法字符（仅允许字母数字与 . _ ~ / -）", sec)
			}
		}
	}
	if cmd, ok := cfg["command"].(map[string]any); ok {
		if pats, ok := cmd["danger_patterns"].([]any); ok {
			for _, raw := range pats {
				if _, err := regexp.Compile(asString(raw)); err != nil {
					return fmt.Errorf("command.danger_patterns 含非法正则: %v", err)
				}
			}
		}
	}
	return nil
}

// IsDangerCommand 按生效策略的高危正则黑名单判定命令内容。
func IsDangerCommand(content string, cfg map[string]any) (bool, error) {
	pats, ok := toMap(cfg["command"])["danger_patterns"].([]any)
	if !ok || len(pats) == 0 {
		return danger.Match(content, nil)
	}
	list := make([]string, 0, len(pats))
	for _, raw := range pats {
		list = append(list, asString(raw))
	}
	return danger.Match(content, list)
}

func validatePolicyValues(prefix string, values map[string]any, rules map[string]policyRule) error {
	for key, val := range values {
		rule, ok := rules[key]
		if !ok {
			return fmt.Errorf("未知配置键: %s.%s", prefix, key)
		}
		switch rule.kind {
		case "bool":
			if _, ok := val.(bool); !ok {
				return fmt.Errorf("%s.%s 必须是布尔值", prefix, key)
			}
		case "int":
			n, ok := asInt(val)
			if !ok {
				return fmt.Errorf("%s.%s 必须是整数", prefix, key)
			}
			if n < rule.lo || n > rule.hi {
				return fmt.Errorf("%s.%s 超出范围 %d–%d", prefix, key, rule.lo, rule.hi)
			}
		case "string":
			s, ok := val.(string)
			if !ok {
				return fmt.Errorf("%s.%s 必须是字符串", prefix, key)
			}
			if len(s) < rule.minLen || len(s) > rule.maxLen {
				return fmt.Errorf("%s.%s 长度超出范围 %d–%d", prefix, key, rule.minLen, rule.maxLen)
			}
		case "enum":
			s, ok := val.(string)
			if !ok {
				return fmt.Errorf("%s.%s 必须是字符串", prefix, key)
			}
			valid := false
			for _, item := range rule.values {
				if s == item {
					valid = true
					break
				}
			}
			if !valid {
				return fmt.Errorf("%s.%s 必须是 %s 之一", prefix, key, strings.Join(rule.values, "/"))
			}
		case "strings":
			arr, ok := val.([]any)
			if !ok {
				return fmt.Errorf("%s.%s 必须是数组", prefix, key)
			}
			for _, item := range arr {
				if s, ok := item.(string); !ok || strings.TrimSpace(s) == "" {
					return fmt.Errorf("%s.%s 必须是非空字符串数组", prefix, key)
				}
			}
		case "ints":
			arr, ok := val.([]any)
			if !ok {
				return fmt.Errorf("%s.%s 必须是数组", prefix, key)
			}
			for _, item := range arr {
				n, ok := asInt(item)
				if !ok || n < 1 || n > 100 {
					return fmt.Errorf("%s.%s 必须是 1–100 的整数数组", prefix, key)
				}
			}
		case "object":
			m, ok := val.(map[string]any)
			if !ok {
				return fmt.Errorf("%s.%s 必须是对象", prefix, key)
			}
			if err := validatePolicyValues(prefix+"."+key, m, rule.fields); err != nil {
				return err
			}
		}
	}
	return nil
}

// DownlinkCommands 根据生效策略生成工作机下行视频/数据控制命令。
func DownlinkCommands(cfg map[string]any) map[string]any {
	dl := toMap(cfg["downlink"])
	video := toMap(dl["video"])
	data := toMap(dl["data"])
	videoStart := strings.TrimSpace(asString(video["start_command"]))
	if videoStart == "" {
		videoStart = fmt.Sprintf("hwm-downlink video start --protocol %s --host %s --port %d --path %s --codec %s --bitrate %d --fps %d",
			asString(video["protocol"]), shellQuote(asString(video["host"])), toIntVal(video["port"], 5600),
			shellQuote(asString(video["path"])), asString(video["codec"]), toIntVal(video["bitrate_kbps"], 4000), toIntVal(video["fps"], 30))
	}
	videoStop := strings.TrimSpace(asString(video["stop_command"]))
	if videoStop == "" {
		videoStop = "hwm-downlink video stop"
	}
	dataStart := strings.TrimSpace(asString(data["start_command"]))
	if dataStart == "" {
		dataStart = fmt.Sprintf("hwm-downlink data start --protocol %s --host %s --port %d --path %s --interval %d",
			asString(data["protocol"]), shellQuote(asString(data["host"])), toIntVal(data["port"], 5700),
			shellQuote(asString(data["path"])), toIntVal(data["interval_ms"], 1000))
	}
	dataStop := strings.TrimSpace(asString(data["stop_command"]))
	if dataStop == "" {
		dataStop = "hwm-downlink data stop"
	}
	return map[string]any{
		"video": map[string]any{
			"enabled": video["enabled"] != false,
			"start":   videoStart,
			"stop":    videoStop,
			"status":  "hwm-downlink video status",
			"config":  video,
		},
		"data": map[string]any{
			"enabled": data["enabled"] != false,
			"start":   dataStart,
			"stop":    dataStop,
			"status":  "hwm-downlink data status",
			"config":  data,
		},
	}
}

func PolicyHash(cfg map[string]any) string {
	b, _ := json.Marshal(cfg)
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])[:16]
}

func PolicySHA256(cfgText string) string {
	sum := sha256.Sum256([]byte(cfgText))
	return hex.EncodeToString(sum[:])
}
