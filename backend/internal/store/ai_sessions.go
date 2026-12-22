//go:build with_ai

package store

import (
	"cmp"
	"database/sql"
	"encoding/json"
	"errors"
	"slices"
	"time"

	"github.com/ackwrap/ackrun/internal/model"
)

// Keep the validated CLI conversation ID out of ordinary history responses,
// session summaries and realtime events. It expires with the request row.
type storedAIRequest struct {
	model.AIRequest
	Conversation string `json:"cli_conversation,omitempty"`
}

// Input includes the cache buckets exactly once. Existing billing has already
// subtracted any included cache tokens from input_tokens.
const observedInputSQL = `json_extract(data,'$.input_tokens') + coalesce(json_extract(data,'$.cache_read_tokens'),0) + coalesce(json_extract(data,'$.cache_write_tokens'),0)`
const knownCacheSQL = `json_extract(data,'$.context.input_known') AND json_extract(data,'$.context.cache_read_known')`

const sessionStatsSQL = `
 count(*),
 coalesce(sum(json_extract(data,'$.status')>=400),0),
 coalesce(sum(CASE WHEN json_extract(data,'$.context.input_known') THEN
  ` + observedInputSQL + ` END),0),
 coalesce(sum(CASE WHEN json_extract(data,'$.context.output_known') THEN json_extract(data,'$.output_tokens') END),0),
 coalesce(sum(json_extract(data,'$.cache_read_tokens')),0),
 coalesce(sum(json_extract(data,'$.cache_write_tokens')),0),
 coalesce(sum(json_extract(data,'$.context.input_known')),0),
 coalesce(sum(json_extract(data,'$.context.output_known')),0),
 coalesce(sum(json_extract(data,'$.context.cache_read_known')),0),
 coalesce(sum(json_extract(data,'$.context.cache_write_known')),0),
 coalesce(sum(json_extract(data,'$.priced')),0),
 coalesce(sum(json_extract(data,'$.cost')),0),
 coalesce(sum(json_extract(data,'$.context.compacted')),0),
 coalesce(sum(json_extract(data,'$.context.compact_request')),0),
 coalesce(sum(CASE WHEN ` + knownCacheSQL + ` THEN ` + observedInputSQL + ` END),0),
 coalesce(sum(CASE WHEN ` + knownCacheSQL + ` THEN json_extract(data,'$.cache_read_tokens') END),0)`

func sessionDest(s *model.AISessionStats) []any {
	return []any{&s.Requests, &s.Failed, &s.Input, &s.Output, &s.CacheRead, &s.CacheWrite, &s.InputSamples,
		&s.OutputSamples, &s.ReadSamples, &s.WriteSamples, &s.Priced, &s.Cost, &s.Compactions, &s.CompactRequests, &s.CacheBase, &s.Hits}
}

func (s *Store) aiSessions(since int64, f model.AIHistoryFilter) (model.AIHistory, error) {
	page := &model.AISessionPage{Items: []model.AISession{}, SnapshotID: f.SnapshotID}
	result := model.AIHistory{Sessions: page, Recent: []model.AIRequest{}, Days: []model.AIDay{}}
	// Freeze the input rows across pages. A new request in an older conversation
	// must not move it to an already visited page.
	if page.SnapshotID == 0 {
		if err := s.db.QueryRow("SELECT coalesce(max(id),0) FROM ai_requests").Scan(&page.SnapshotID); err != nil {
			return result, err
		}
	}
	where := `ts>=? AND id<=? AND coalesce(json_extract(data,'$.path'),'')!='/internal/intent'`
	args := []any{since, page.SnapshotID}
	if f.Client != "" {
		where += " AND " + aiDimensions["client"] + "=?"
		args = append(args, f.Client)
	}
	if f.ProjectID != "" {
		where += " AND " + aiDimensions["project"] + "=?"
		args = append(args, f.ProjectID)
	}
	session := aiDimensions["session"]
	summary := "SELECT " + sessionStatsSQL + ",count(distinct " + session + "),count(*)-count(" + session + ") FROM ai_requests WHERE " + where
	if err := s.db.QueryRow(summary, args...).Scan(append(sessionDest(&page.Summary), &page.Total, &page.Unassigned)...); err != nil {
		return result, err
	}
	if page.Total == 0 {
		return result, nil
	}
	// Rank within each session before applying the cursor, so totals cover the
	// entire requested period even when multiple turns share a millisecond.
	query := `WITH ranked AS (
 SELECT ts,id,data,` + session + ` AS conversation,
 row_number() OVER(PARTITION BY ` + session + ` ORDER BY ts DESC,id DESC) AS rank
 FROM ai_requests WHERE ` + where + " AND " + session + ` IS NOT NULL)
 SELECT ` + sessionStatsSQL + `,min(ts),max(CASE WHEN rank=1 THEN id END) AS latest_id,
 max(CASE WHEN rank=1 THEN data END),max(ts) AS latest_time,
 json_group_array(json_object('row_id',id,'time',ts,'context',json_extract(data,'$.context'),
  'input',CASE WHEN json_extract(data,'$.context.input_known') AND json_extract(data,'$.status')<400 THEN ` + observedInputSQL + ` END))
 FILTER (WHERE rank<=32)
 FROM ranked GROUP BY conversation`
	if f.BeforeID > 0 {
		query += " HAVING (latest_time,latest_id)<(?,?)"
		args = append(args, f.BeforeTime, f.BeforeID)
	}
	rows, err := s.db.Query(query+" ORDER BY latest_time DESC,latest_id DESC LIMIT ?", append(args, f.Limit+1)...)
	if err != nil {
		return result, err
	}
	defer rows.Close()
	for rows.Next() {
		if len(page.Items) == f.Limit {
			last := page.Items[len(page.Items)-1].Latest
			result.NextTime, result.NextID = last.Time, last.RowID
			break
		}
		var item model.AISession
		var data, points []byte
		var id, when int64
		if err = rows.Scan(append(sessionDest(&item.AISessionStats), &item.First, &id, &data, &when, &points)...); err != nil {
			return result, err
		}
		var last storedAIRequest
		if err = json.Unmarshal(data, &last); err != nil {
			return result, err
		}
		item.Latest = last.AIRequest
		item.Latest.Time, item.Latest.RowID = when, id
		item.Latest.ResumeID = last.Conversation
		if item.Points, err = sessionPoints(points); err != nil {
			return result, err
		}
		page.Items = append(page.Items, item)
	}
	return result, rows.Err()
}

// Adapted from yetone/magpie internal/gui/context.go (compacted, toolSessions,
// contextOfRecsFor) @ 757c20deefb6a63d4462174c5f91a192145c65c5.
// Copyright (c) 2026 yetone, MIT. See ../ai/gateway/AI-Gateway-LICENSE.txt.
// Keep the heuristic separate from confirmed output and compaction requests.
func sessionPoints(raw []byte) ([]model.AIContextPoint, error) {
	type pointRow struct {
		model.AIContextPoint
		Context model.AIRequestContext `json:"context"`
	}
	var rows []pointRow
	if err := json.Unmarshal(raw, &rows); err != nil {
		return nil, err
	}
	slices.SortFunc(rows, func(a, b pointRow) int {
		if a.Time != b.Time {
			return cmp.Compare(a.Time, b.Time)
		}
		return cmp.Compare(a.RowID, b.RowID)
	})
	tooled := false
	for _, r := range rows {
		if r.Context.WithTools && !r.Context.CompactRequest {
			tooled = true
			break
		}
	}
	out := make([]model.AIContextPoint, 0, len(rows))
	var previous int64
	for _, r := range rows {
		ctx := r.Context
		if tooled && !ctx.WithTools && !ctx.CompactRequest && !ctx.Compacted {
			continue
		}
		p := r.AIContextPoint
		p.Window, p.Compacted, p.CompactRequest = ctx.Window, ctx.Compacted, ctx.CompactRequest
		if ctx.Compacted || ctx.CompactRequest || ctx.HasCompaction || p.Input == nil {
			previous = 0
		} else {
			p.Inferred = previous >= 20000 && *p.Input < previous*6/10
			previous = *p.Input
		}
		out = append(out, p)
	}
	return out, nil
}

func (s *Store) AIResumeRequest(projectID, sessionKey string, retention int) (model.AIRequest, error) {
	if retention < 1 || retention > 365 {
		retention = 30
	}
	var data []byte
	err := s.db.QueryRow(`SELECT data FROM ai_requests WHERE ts>=? AND json_extract(data,'$.project_id')=?
 AND json_extract(data,'$.session_key')=? ORDER BY ts DESC,id DESC LIMIT 1`,
		time.Now().AddDate(0, 0, -retention).UnixMilli(), projectID, sessionKey).Scan(&data)
	if errors.Is(err, sql.ErrNoRows) {
		return model.AIRequest{}, nil
	}
	if err != nil {
		return model.AIRequest{}, err
	}
	var req storedAIRequest
	if err = json.Unmarshal(data, &req); err != nil {
		return model.AIRequest{}, err
	}
	req.ResumeID = req.Conversation
	return req.AIRequest, nil
}
