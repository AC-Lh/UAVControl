// Package danger 提供服务端与 Agent 共用的高危命令内容黑名单，避免 Agent 引入 store 依赖。
package danger

import "regexp"

// DefaultPatterns 覆盖破坏性删除、磁盘格式化、覆盖设备、关机重启与放宽根权限。
var DefaultPatterns = []string{
	`(?i)\brm\s+-[a-z]*r[a-z]*f\s+(--no-preserve-root\s+)?/`,
	`(?i)\bmkfs(\.[a-z0-9]+)?\s+`,
	`(?i)\bdd\s+if=.*of=/dev/`,
	`(?i)\b(shutdown|reboot|poweroff|halt)\b`,
	`(?i)\bchmod\s+(-R\s+)?777\s+/`,
	`(?i)\bchown\s+(-R\s+)?\S+\s+/`,
}

// Match 判断命令内容是否命中黑名单；patterns 为空时使用默认黑名单。
func Match(content string, patterns []string) (bool, error) {
	if len(patterns) == 0 {
		patterns = DefaultPatterns
	}
	for _, raw := range patterns {
		re, err := regexp.Compile(raw)
		if err != nil {
			return false, err
		}
		if re.MatchString(content) {
			return true, nil
		}
	}
	return false, nil
}
