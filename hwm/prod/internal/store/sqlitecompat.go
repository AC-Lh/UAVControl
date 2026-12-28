package store

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"fmt"
	"regexp"
	"strings"
	"time"

	"modernc.org/sqlite"
)

// dbTimeLayout 是库内时间戳的统一存储格式：UTC、固定 3 位毫秒、'Z' 结尾。
// 固定宽度保证 TEXT 字典序比较与时间先后一致，替换 PostgreSQL 的 timestamptz。
const dbTimeLayout = "2006-01-02T15:04:05.000Z"

func formatDBTime(t time.Time) string { return t.UTC().Format(dbTimeLayout) }

func parseDBTime(s string) (time.Time, bool) {
	if len(s) != len(dbTimeLayout) || s[10] != 'T' || !strings.HasSuffix(s, "Z") {
		return time.Time{}, false
	}
	t, err := time.Parse(time.RFC3339, s)
	if err != nil {
		return time.Time{}, false
	}
	return t, true
}

func init() {
	sql.Register("hwm-sqlite", &compatDriver{})
}

var (
	namedParamRe = regexp.MustCompile(`\$(\d+)`)
	nowCallRe    = regexp.MustCompile(`\bnow\(\)`)
	// dbNowExpr 由 SQLite 内置 strftime 生成与 dbTimeLayout 完全一致的 UTC 时间戳；
	// %f 固定输出 3 位毫秒，保证 TEXT 字典序比较与时间先后一致。
	dbNowExpr = `strftime('%Y-%m-%dT%H:%M:%fZ','now')`
)

// rewriteSQL 把 PostgreSQL 方言改写为 SQLite 可执行形式：
// $N 占位符 → ?N 编号参数（语义一致，含重复引用）；now() → 内置 strftime 表达式。
// 驱动自定义函数注册是 Driver 实例级的，跨连接不可靠，因此采用文本改写。
func rewriteSQL(query string) string {
	return nowCallRe.ReplaceAllString(namedParamRe.ReplaceAllString(query, "?$1"), dbNowExpr)
}

// convertArgs 把 Go 侧 time.Time 参数统一转成 dbTimeLayout 字符串。
// 驱动默认的 Go 时间格式（含空格与 +0000）会破坏时间字段的字典序比较。
func convertArgs(args []driver.NamedValue) []driver.NamedValue {
	for i := range args {
		if t, ok := args[i].Value.(time.Time); ok {
			args[i].Value = formatDBTime(t)
		}
	}
	return args
}

type compatDriver struct{}

func (d *compatDriver) Open(name string) (driver.Conn, error) {
	base, err := (&sqlite.Driver{}).Open(name)
	if err != nil {
		return nil, err
	}
	return &compatConn{Conn: base}, nil
}

type compatConn struct{ driver.Conn }

func (c *compatConn) ExecContext(ctx context.Context, query string, args []driver.NamedValue) (driver.Result, error) {
	ec, ok := c.Conn.(driver.ExecerContext)
	if !ok {
		return nil, fmt.Errorf("hwm-sqlite: 底层连接不支持 ExecerContext")
	}
	return ec.ExecContext(ctx, rewriteSQL(query), convertArgs(args))
}

func (c *compatConn) QueryContext(ctx context.Context, query string, args []driver.NamedValue) (driver.Rows, error) {
	qc, ok := c.Conn.(driver.QueryerContext)
	if !ok {
		return nil, fmt.Errorf("hwm-sqlite: 底层连接不支持 QueryerContext")
	}
	return qc.QueryContext(ctx, rewriteSQL(query), convertArgs(args))
}

func (c *compatConn) Prepare(query string) (driver.Stmt, error) {
	return c.Conn.Prepare(rewriteSQL(query))
}

// sqliteURI 归一化 DSN 为驱动识别的 file: URI，并统一附加运行参数：
// busy_timeout 应对偶发写锁等待，WAL 提升读写并发，foreign_keys 对齐 PostgreSQL 的级联删除语义。
func sqliteURI(dsn string) string {
	path := strings.ReplaceAll(dsn, "\\", "/")
	if !strings.HasPrefix(path, "file:") {
		path = "file:" + path
	}
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	return path + sep + "_pragma=busy_timeout(10000)&_pragma=journal_mode(WAL)&_pragma=foreign_keys(ON)&_pragma=synchronous(NORMAL)"
}
