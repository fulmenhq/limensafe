//go:build unix

package server

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"syscall"
	"testing"
	"time"
)

// Exercise the process exit adapter only in a child. Synchronize each
// delivery with the listener or callback instead of sleeping between signals.
func TestLifecycleUnixSignals(t *testing.T) {
	if mode := os.Getenv("LIMENSAFE_TEST_SIGNAL_CHILD"); mode != "" {
		life := NewLifecycle(func(ctx context.Context) error {
			fmt.Println("reload")
			if mode == "blocked" {
				<-ctx.Done()
				return ctx.Err()
			}
			return errors.New("reload failed")
		})
		stopped := make(chan struct{})
		p := testPlane{
			start: func() error { fmt.Println("ready"); <-stopped; return http.ErrServerClosed },
			shutdown: func(ctx context.Context) error {
				close(stopped)
				fmt.Println("draining")
				if mode == "double" {
					<-ctx.Done()
					return ctx.Err()
				}
				return nil
			},
		}
		if err := life.Run(context.Background(), 5*time.Second, p); err != nil {
			t.Fatal(err)
		}
		return
	}
	for _, mode := range []string{"term", "blocked", "double"} {
		t.Run(mode, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestLifecycleUnixSignals$")
			cmd.Env = append(os.Environ(), "LIMENSAFE_TEST_SIGNAL_CHILD="+mode)
			stdout, err := cmd.StdoutPipe()
			if err != nil {
				t.Fatal(err)
			}
			cmd.Stderr = os.Stderr
			if err := cmd.Start(); err != nil {
				t.Fatal(err)
			}
			defer func() {
				if cmd.ProcessState == nil {
					cancel()
					_ = cmd.Wait()
				}
			}()
			lines := bufio.NewScanner(stdout)
			expect := func(want string) {
				t.Helper()
				if !lines.Scan() || lines.Text() != want {
					t.Fatalf("want %s, got %q (%v)", want, lines.Text(), lines.Err())
				}
			}
			send := func(sig os.Signal) {
				t.Helper()
				if err := cmd.Process.Signal(sig); err != nil {
					t.Fatal(err)
				}
			}
			expect("ready")
			if mode != "double" {
				// HUP, including a failed reload, must leave the listener active.
				for range 2 {
					send(syscall.SIGHUP)
					expect("reload")
					if mode == "blocked" {
						break
					}
				}
				send(syscall.SIGTERM)
				expect("draining")
				if err := cmd.Wait(); err != nil {
					t.Fatal(err)
				}
			} else {
				send(os.Interrupt)
				expect("draining")
				send(os.Interrupt)
				var exit *exec.ExitError
				if err := cmd.Wait(); !errors.As(err, &exit) || exit.ExitCode() != 130 {
					t.Fatalf("want exit 130, got %v", err)
				}
			}
		})
	}
}
