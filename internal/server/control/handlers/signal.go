package handlers

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"

	"github.com/fulmenhq/gofulmen/signals"

	apperrors "github.com/fulmenhq/limensafe/internal/errors"
)

type signalRequest struct {
	Signal    string `json:"signal"`
	Reason    string `json:"reason,omitempty"`
	Requester string `json:"requester,omitempty"`
}

var allowedSignals = map[string]struct{}{
	"SIGHUP":  {},
	"SIGTERM": {},
}

func Signal(next http.Handler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// Enforce the endpoint limit on the original body before normalizing it.
		raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, signals.MaxAdminRequestBodyBytes))
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			w.Header().Set("Content-Type", "application/json")
			w.WriteHeader(http.StatusRequestEntityTooLarge)
			_ = json.NewEncoder(w).Encode(map[string]any{"success": false, "message": "", "error": "request body too large"})
			return
		}
		var req signalRequest
		if err != nil || json.Unmarshal(raw, &req) != nil {
			apperrors.RespondWithError(w, r, apperrors.NewInvalidInputError("invalid request body"))
			return
		}

		canonical, err := normalizeSignal(req.Signal)
		if err != nil {
			apperrors.RespondWithError(w, r, apperrors.NewInvalidInputError(err.Error()))
			return
		}
		if _, ok := allowedSignals[canonical]; !ok {
			apperrors.RespondWithError(w, r, apperrors.NewInvalidInputError("signal "+canonical+" is not allowed"))
			return
		}

		// Strip client-controlled grace period by construction.
		forward := signalRequest{Signal: canonical, Reason: req.Reason, Requester: req.Requester}
		body, err := json.Marshal(forward)
		if err != nil {
			apperrors.RespondWithError(w, r, apperrors.WrapInternal(r.Context(), err, "failed to encode signal request"))
			return
		}

		r2 := r.Clone(r.Context())
		r2.Body = io.NopCloser(bytes.NewReader(body))
		r2.ContentLength = int64(len(body))
		r2.Header.Set("Content-Type", "application/json")
		next.ServeHTTP(w, r2)
	}
}

func Reload(next http.Handler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		body, err := json.Marshal(signalRequest{Signal: "SIGHUP"})
		if err != nil {
			apperrors.RespondWithError(w, r, apperrors.WrapInternal(r.Context(), err, "failed to encode reload request"))
			return
		}
		r2 := r.Clone(r.Context())
		r2.Body = io.NopCloser(bytes.NewReader(body))
		r2.ContentLength = int64(len(body))
		r2.Header.Set("Content-Type", "application/json")
		next.ServeHTTP(w, r2)
	}
}

func normalizeSignal(s string) (string, error) {
	name := strings.TrimSpace(s)
	if name == "" {
		return "", errors.New("signal field is required")
	}

	upper := strings.ToUpper(name)
	if strings.HasPrefix(upper, "SIG") {
		return upper, nil
	}

	return "SIG" + upper, nil
}
