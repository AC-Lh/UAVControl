package store

import "time"

// PruneTasks 清理超过保留期的已完成任务记录，避免 tasks 表随运行时间无限膨胀 (INT-06)。
func (s *Store) PruneTasks(olderThan time.Duration) (int64, error) {
	if olderThan <= 0 {
		olderThan = 7 * 24 * time.Hour
	}
	cutoff := time.Now().UTC().Add(-olderThan).Format(dbTimeLayout)
	res, err := s.DB.Exec(`DELETE FROM tasks WHERE status NOT IN ('pending','dispatched')
		AND created_at < $1`, cutoff)
	if err != nil {
		return 0, err
	}
	n, _ := res.RowsAffected()
	return n, nil
}
