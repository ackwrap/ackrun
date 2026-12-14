package service

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"sort"
	"strconv"

	"github.com/ackwrap/ackrun/internal/model"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	boxapi "github.com/sagernet/sing-box/service/api"
	"github.com/sagernet/sing/common/auth"
	singservice "github.com/sagernet/sing/service"
)

type nodeExposureRuntime interface {
	Sync(ctx context.Context, items []model.NodeExposureWithNode) error
	Upsert(item model.NodeExposureWithNode) error
	Delete(id int64) error
}

// Select the service that owns Ackwrap's Runtime API listener. Imported
// configs need not use the generator's service tag.
func embeddedNodeExposureController(ctx context.Context, services []option.Service) *boxapi.Service {
	manager := singservice.FromContext[adapter.ServiceManager](ctx)
	for i, item := range services {
		api, ok := item.Options.(*option.APIServiceOptions)
		if !ok || api.Secret == "" || api.ListenPort != singboxRuntimeAPIPort ||
			api.Listen == nil || netip.Addr(*api.Listen).String() != singboxRuntimeAPIHost {
			continue
		}
		tag := item.Tag
		if tag == "" {
			tag = strconv.Itoa(i)
		}
		service, _ := manager.Get(tag)
		exposures, _ := service.(*boxapi.Service)
		return exposures
	}
	return nil
}

type embeddedNodeExposureRuntime struct{ core *SingboxService }

func NewEmbeddedNodeExposureRuntime(core *SingboxService) nodeExposureRuntime {
	return embeddedNodeExposureRuntime{core}
}

// The caller holds lifecycleMu, so applying or rolling back a database
// mutation always addresses the same runtime service.
func (svc *SingboxService) nodeExposureController(startup bool) (*boxapi.Service, error) {
	svc.mu.Lock()
	defer svc.mu.Unlock()
	run := svc.readyEmbeddedRunLocked()
	if startup && !svc.stopping {
		// Only the after-start hook may access an instance before readiness.
		run = svc.embeddedRun
	}
	if run == nil {
		return nil, ErrCoreNotReady
	}
	core, ok := run.instance.(*embeddedLibraryInstance)
	if !ok || core.nodeExposures == nil {
		return nil, errors.New("No node exposure service available for the current core example")
	}
	return core.nodeExposures, nil
}

type nodeExposureController interface {
	NodeExposureIDs(context.Context) ([]string, error)
	UpsertMixedNodeExposure(context.Context, string, netip.AddrPort, []auth.User, string) error
	DeleteNodeExposure(context.Context, string) error
}

func (r embeddedNodeExposureRuntime) Sync(ctx context.Context, items []model.NodeExposureWithNode) error {
	controller, err := r.core.nodeExposureController(true)
	if err != nil {
		return err
	}
	return syncNodeExposureRuntime(ctx, controller, items)
}

func syncNodeExposureRuntime(ctx context.Context, controller nodeExposureController, items []model.NodeExposureWithNode) error {
	ids, err := controller.NodeExposureIDs(ctx)
	if err != nil {
		return err
	}
	activeIDs := make(map[int64]bool, len(ids))
	for _, value := range ids {
		id, err := strconv.ParseInt(value, 10, 64)
		if err != nil || id <= 0 {
			return fmt.Errorf("Core returns invalid node exposure ID: %q", value)
		}
		activeIDs[id] = true
	}
	// Remove unreachable bindings first, even when an unrelated upsert fails.
	for _, item := range items {
		if item.Enabled && item.NodeExists && item.NodeEnabled {
			delete(activeIDs, item.ID)
		}
	}
	var syncErr error
	for id := range activeIDs {
		if err := deleteNodeExposure(ctx, controller, id); err != nil {
			syncErr = errors.Join(syncErr, fmt.Errorf("cleanup node exposure %d: %w", id, err))
		}
	}
	sort.Slice(items, func(i, j int) bool { return items[i].ID < items[j].ID })
	for _, item := range items {
		if !item.Enabled || !item.NodeExists || !item.NodeEnabled {
			continue
		}
		if err := upsertNodeExposure(ctx, controller, item); err != nil {
			syncErr = errors.Join(syncErr, fmt.Errorf("sync node exposure %d: %w", item.ID, err))
		}
	}
	return errors.Join(syncErr, context.Cause(ctx))
}

func (r embeddedNodeExposureRuntime) Upsert(item model.NodeExposureWithNode) error {
	controller, err := r.core.nodeExposureController(false)
	if err != nil {
		return err
	}
	return upsertNodeExposure(context.Background(), controller, item)
}

func upsertNodeExposure(ctx context.Context, controller nodeExposureController, item model.NodeExposureWithNode) error {
	if !item.Enabled {
		return deleteNodeExposure(ctx, controller, item.ID)
	}
	outboundTag := nodeExposureOutboundTag(item)
	if outboundTag == "" {
		return errors.New("Target node cannot generate station tabs")
	}
	addr, err := netip.ParseAddr(item.Listen)
	if err != nil || item.ListenPort < 1 || item.ListenPort > 65535 || item.InboundType != "mixed" {
		return errors.New("Node exposure must use valid Mixed listening addresses and ports")
	}
	var users []auth.User
	if item.Username != "" && item.Password != "" {
		users = []auth.User{{Username: item.Username, Password: item.Password}}
	}
	return controller.UpsertMixedNodeExposure(ctx, strconv.FormatInt(item.ID, 10), netip.AddrPortFrom(addr, uint16(item.ListenPort)), users, outboundTag)
}

func (r embeddedNodeExposureRuntime) Delete(id int64) error {
	controller, err := r.core.nodeExposureController(false)
	if err != nil {
		return err
	}
	return deleteNodeExposure(context.Background(), controller, id)
}

func deleteNodeExposure(ctx context.Context, controller nodeExposureController, id int64) error {
	err := controller.DeleteNodeExposure(ctx, strconv.FormatInt(id, 10))
	if errors.Is(err, boxapi.ErrRuntimeNodeExposureNotFound) {
		return nil
	}
	return err
}

func nodeExposureOutboundTag(item model.NodeExposureWithNode) string {
	base := sanitizeOutboundTag(item.NodeName)
	if base == "" {
		base = sanitizeOutboundTag(item.NodeType)
	}
	if base == "" {
		base = "node"
	}
	return fmt.Sprintf("%s-%s", base, item.NodeUID)
}
