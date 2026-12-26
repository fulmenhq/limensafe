package server

import (
	"context"
	"errors"
	"net/http"
	"runtime"
	"slices"
	"testing"
	"time"

	"github.com/fulmenhq/limensafe/internal/config"
	"github.com/fulmenhq/limensafe/internal/observability"
	"github.com/fulmenhq/limensafe/internal/server/control"
)

type testPlane struct {
	start    func() error
	shutdown func(context.Context) error
}

func (p testPlane) Start() error                       { return p.start() }
func (p testPlane) Shutdown(ctx context.Context) error { return p.shutdown(ctx) }

func TestLifecycleShutdown(t *testing.T) {
	for _, cause := range []string{"control", "cancellation", "listener failure"} {
		t.Run(cause, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			life := NewLifecycle(func(context.Context) error { return nil })
			var order []string
			failed := errors.New("listen failed")
			stopped := make(chan struct{})
			plane := func(name string) testPlane {
				return testPlane{func() error {
					if name == "data" {
						switch cause {
						case "control":
							life.RequestShutdown()
							life.RequestShutdown()
						case "cancellation":
							cancel()
						case "listener failure":
							return failed
						}
					}
					<-stopped
					return http.ErrServerClosed
				}, func(ctx context.Context) error {
					order = append(order, name)
					if _, ok := ctx.Deadline(); !ok || ctx.Err() != nil {
						t.Error("shutdown needs a fresh timeout")
					}
					if name == "data" {
						close(stopped)
					}
					return nil
				}}
			}
			err := life.Run(ctx, time.Second, plane("data"), plane("control"))
			want := map[string]error{"control": nil, "cancellation": context.Canceled, "listener failure": failed}[cause]
			if !errors.Is(err, want) || !slices.Equal(order, []string{"control", "data"}) {
				t.Fatalf("shutdown %v: %v", order, err)
			}
		})
	}
}

func TestSignalPolicy(t *testing.T) {
	p, err := signalPolicy()
	if err != nil {
		t.Fatal(err)
	}
	if !p.Subscribed("int") || !p.Subscribed("term") || p.Subscribed("hup") != (runtime.GOOS != "windows") {
		t.Fatalf("subscriptions %v", p.Subscriptions())
	}
	if dt, ok := p.DoubleTap(); !ok || dt.WindowMs != 2000 || dt.ExitCode != 130 {
		t.Fatalf("double tap %v", dt)
	}
	if grace := p.GraceMs(); grace.Int != nil || grace.Term != nil {
		t.Fatal("unexpected process-wide deadline")
	}
}

func TestShutdownDuringReload(t *testing.T) {
	for _, cause := range []string{"cancel", "shutdown", "stalled"} {
		t.Run(cause, func(t *testing.T) {
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			started := make(chan struct{})
			release := make(chan struct{})
			defer close(release)
			finished := make(chan struct{})
			life := NewLifecycle(func(ctx context.Context) error {
				defer close(finished)
				close(started)
				if cause == "stalled" {
					<-release
				} else {
					<-ctx.Done()
				}
				return ctx.Err()
			})
			stopped := make(chan struct{})
			p := testPlane{
				start: func() error {
					go func() { _ = life.Reload(ctx) }()
					<-started
					if cause == "cancel" {
						cancel()
					} else {
						life.RequestShutdown()
					}
					<-stopped
					return http.ErrServerClosed
				},
				shutdown: func(context.Context) error { close(stopped); return nil },
			}
			timeout := time.Second
			if cause == "stalled" {
				timeout = 50 * time.Millisecond
			}
			err := life.Run(ctx, timeout, p)
			if cause == "stalled" {
				if !errors.Is(err, context.DeadlineExceeded) {
					t.Fatalf("expected reload timeout, got %v", err)
				}
				return
			}
			select {
			case <-finished:
			default:
				t.Fatal("reload still active after shutdown")
			}
			if cause == "cancel" && !errors.Is(err, context.Canceled) || cause == "shutdown" && err != nil {
				t.Fatalf("shutdown: %v", err)
			}
		})
	}
}

// A shutdown racing the start goroutine must prevent a late listener.
func TestShutdownBeforeStart(t *testing.T) {
	old := observability.ServerLogger
	defer func() { observability.ServerLogger = old }()
	observability.InitServerLogger("test-service", "error")
	for _, p := range []Plane{New("127.0.0.1", 0), control.New(config.ControlPlaneConfig{Host: "127.0.0.1", BasePath: "/control"}, nil)} {
		if err := p.Shutdown(t.Context()); err != nil {
			t.Fatal(err)
		}
		if err := p.Start(); !errors.Is(err, http.ErrServerClosed) {
			t.Fatalf("%T started after shutdown: %v", p, err)
		}
	}
}

func TestReloadAdmissionDuringStall(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	started := make(chan struct{}, 2)
	release := make(chan struct{})
	life := NewLifecycle(func(ctx context.Context) error {
		select {
		case started <- struct{}{}:
		case <-ctx.Done():
			return ctx.Err()
		}
		select {
		case <-release:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	})
	go life.reloadLoop(ctx, nil)
	results := make(chan error, 9)
	submit := func() { results <- life.Reload(ctx) }
	go submit()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
	for range 8 {
		go submit()
	}
	// Only one additional caller may wait. All others must fail before release.
	for range 7 {
		select {
		case err := <-results:
			if !errors.Is(err, errReloadBusy) {
				t.Fatalf("expected busy, got %v", err)
			}
		case <-started:
			t.Fatal("concurrent validation")
		case <-ctx.Done():
			t.Fatal(ctx.Err())
		}
	}
	close(release)
	for range 2 {
		select {
		case err := <-results:
			if err != nil {
				t.Fatal(err)
			}
		case <-ctx.Done():
			t.Fatal(ctx.Err())
		}
	}
}
