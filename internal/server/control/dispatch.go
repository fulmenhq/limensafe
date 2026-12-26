package control

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"runtime"
	"time"

	"github.com/fulmenhq/gofulmen/signals"
	"golang.org/x/time/rate"
)

type signalResponse struct {
	Success bool   `json:"success"`
	Message string `json:"message"`
	Signal  string `json:"signal,omitempty"`
	Error   string `json:"error,omitempty"`
}

// NewSignalHandler adapts the callback API to the existing control response.
// Both authenticated routes share one bucket, ten per minute with burst five.
func NewSignalHandler(reload func(context.Context) error, stop func()) http.Handler {
	limiter := rate.NewLimiter(rate.Every(6*time.Second), 5)
	endpoint := signals.NewAdminSignalEndpoint(func(ctx context.Context, id string) error {
		switch id {
		case "hup":
			return reload(ctx)
		case "term":
			stop()
			return nil
		default:
			return errors.New("unsupported signal")
		}
	}, signals.AdminSignalEndpointConfig{AllowedSignals: []string{"HUP", "TERM"}})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fail := func(code int, message string) {
			w.WriteHeader(code)
			_ = json.NewEncoder(w).Encode(signalResponse{Error: message})
		}
		if !limiter.Allow() {
			fail(http.StatusTooManyRequests, "rate limit exceeded")
			return
		}
		// The router passes only normalized requests with client grace removed.
		var req signals.SignalEndpointRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			fail(http.StatusBadRequest, "invalid request body")
			return
		}
		if runtime.GOOS == "windows" && req.Signal == "SIGHUP" {
			fail(http.StatusBadRequest, "signal SIGHUP is not supported on this platform")
			return
		}
		status, _ := endpoint.HandleRequest(r.Context(), req, signals.SignalEndpointMetadata{})
		if status != http.StatusAccepted {
			fail(status, "signal processing failed")
			return
		}
		_ = json.NewEncoder(w).Encode(signalResponse{Success: true, Message: "signal " + req.Signal + " processed successfully", Signal: req.Signal})
	})
}
