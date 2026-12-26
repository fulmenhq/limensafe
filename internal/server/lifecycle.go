package server

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"runtime"
	"sync"
	"time"

	"github.com/fulmenhq/gofulmen/signals"
)

// Plane is a server started and drained by one invocation of serve.
type Plane interface {
	Start() error
	Shutdown(context.Context) error
}

// Lifecycle coordinates process signals, control requests and server exits.
type Lifecycle struct {
	stop     chan struct{}
	once     sync.Once
	reload   func(context.Context) error
	requests chan reloadRequest
}

func NewLifecycle(reload func(context.Context) error) *Lifecycle {
	return &Lifecycle{stop: make(chan struct{}), reload: reload, requests: make(chan reloadRequest, 1)}
}

// RequestShutdown returns before draining so the control request can finish.
func (l *Lifecycle) RequestShutdown() { l.once.Do(func() { close(l.stop) }) }

type reloadRequest struct {
	ctx    context.Context
	result chan error
}

var errReloadBusy = errors.New("configuration reload queue full")

// Reload waits for validation without holding up a concurrent shutdown.
func (l *Lifecycle) Reload(ctx context.Context) error {
	// Keep at most one pending control request behind a stalled validation.
	select {
	case <-l.stop:
		return context.Canceled
	case <-ctx.Done():
		return ctx.Err()
	default:
	}
	req := reloadRequest{ctx, make(chan error, 1)}
	select {
	case l.requests <- req:
	default:
		return errReloadBusy
	}
	select {
	case <-l.stop:
		return context.Canceled
	case <-ctx.Done():
		return ctx.Err()
	case err := <-req.result:
		return err
	}
}

// Serialize validation off the signal and shutdown paths. At most one OS
// reload waits behind the active validation. HTTP callers get their own result.
func (l *Lifecycle) reloadLoop(ctx context.Context, hup <-chan struct{}) {
	for ctx.Err() == nil {
		select {
		case <-ctx.Done():
			return
		case <-hup:
			if ctx.Err() == nil {
				_ = l.reload(ctx)
			}
		case req := <-l.requests:
			if ctx.Err() != nil {
				return
			}
			if req.ctx.Err() != nil {
				continue
			}
			requestCtx, cancel := context.WithCancel(req.ctx)
			stop := context.AfterFunc(ctx, cancel)
			req.result <- l.reload(requestCtx)
			stop()
			cancel()
		}
	}
}

func signalPolicy() (*signals.ManagerPolicy, error) {
	ids := []string{"int", "term"}
	if runtime.GOOS != "windows" {
		ids = append(ids, "hup")
	}
	// Each plane has its own configured timeout. Do not impose an additional
	// process-wide force-exit deadline on a graceful shutdown.
	return signals.NewManagerPolicy(ids, &signals.DoubleTap{WindowMs: 2000, ExitCode: 130}, signals.GraceMs{})
}

// Run starts the planes and drains them in reverse order before returning.
// Each plane must unblock Start when Shutdown is called, even on early shutdown.
func (l *Lifecycle) Run(ctx context.Context, timeout time.Duration, planes ...Plane) error {
	if len(planes) == 0 {
		return errors.New("no servers to start")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	policy, err := signalPolicy()
	if err != nil {
		return err
	}
	mgr := signals.NewManager(policy)
	mgr.SetExitAdapter(signals.ProcessExitAdapter)
	if _, err := mgr.Handle("int", func(string) { fmt.Fprintln(os.Stderr, "Press Ctrl+C again within 2 seconds to force quit") }); err != nil {
		return err
	}
	hup := make(chan struct{}, 1)
	if policy.Subscribed("hup") {
		if _, err := mgr.Handle("hup", func(string) {
			select {
			case hup <- struct{}{}:
			default:
			}
		}); err != nil {
			return err
		}
	}
	drained := make(chan struct{})
	mgr.OnShutdown(func() {
		l.RequestShutdown()
		// Keep the dispatcher listening for a second interrupt during drain.
		<-drained
	})
	if _, err := mgr.Start(); err != nil {
		return err
	}
	defer func() { close(drained); mgr.Stop(); mgr.Wait() }()

	reloadCtx, cancelReload := context.WithCancel(ctx)
	reloadDone := make(chan struct{})
	go func() {
		defer close(reloadDone)
		l.reloadLoop(reloadCtx, hup)
	}()
	results := make(chan error, len(planes))
	for _, p := range planes {
		go func() { results <- p.Start() }()
	}
	remaining := len(planes)
	select {
	case <-l.stop:
	case <-ctx.Done():
		err = ctx.Err()
	case result := <-results:
		remaining--
		if !errors.Is(result, http.ErrServerClosed) {
			err = result
		}
	}
	l.RequestShutdown()
	cancelReload()

	for i := len(planes) - 1; i >= 0; i-- {
		shutdownCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), timeout)
		shutdownErr := planes[i].Shutdown(shutdownCtx)
		cancel()
		err = errors.Join(err, shutdownErr)
	}
	for range remaining {
		if result := <-results; !errors.Is(result, http.ErrServerClosed) {
			err = errors.Join(err, result)
		}
	}
	// Configuration reads may be blocked in filesystem I/O. Bound the join
	// independently of the per-plane shutdown deadlines.
	select {
	case <-reloadDone:
	case <-time.After(timeout):
		err = errors.Join(err, fmt.Errorf("waiting for configuration reload: %w", context.DeadlineExceeded))
	}
	return err
}
