package store

import (
	"database/sql"
	"fmt"
)

type reorderID interface {
	~int | ~int64
}

func validateCompleteReorderIDs[T reorderID](tx *sql.Tx, table string, ids []T) error {
	var label string
	switch table {
	case "proxy_collections":
		label = "Policy groups"
	case "dns_servers":
		label = "DNS Server"
	case "dns_rules":
		label = "DNS Rules"
	case "node_groups":
		label = "Node groups"
	case "route_rules":
		label = "Routes"
	default:
		return fmt.Errorf("Sorting table is not supported: %s", table)
	}
	if len(ids) == 0 {
		return fmt.Errorf("%s  ID cannot be empty", label)
	}
	requested := make(map[int64]struct{}, len(ids))
	for _, rawID := range ids {
		id := int64(rawID)
		if id <= 0 {
			return fmt.Errorf("%s  ID invalid: %d", label, id)
		}
		if _, found := requested[id]; found {
			return fmt.Errorf("%s  ID Repeat: %d", label, id)
		}
		requested[id] = struct{}{}
	}

	rows, err := tx.Query(`SELECT id FROM ` + table)
	if err != nil {
		return err
	}
	existing := make(map[int64]struct{}, len(ids))
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			rows.Close()
			return err
		}
		existing[id] = struct{}{}
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	if err := rows.Close(); err != nil {
		return err
	}
	if len(existing) != len(requested) {
		return fmt.Errorf("%s  Sort must contain all IDs", label)
	}
	for id := range requested {
		if _, found := existing[id]; !found {
			return fmt.Errorf("%s does not exist: %d", label, id)
		}
	}
	return nil
}
