package control

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"runtime"
	"strings"
	"testing"

	"github.com/fulmenhq/limensafe/internal/config"
)

func TestSignalDispatch(t *testing.T) {
	var reloads, stops int
	handler := New(config.ControlPlaneConfig{BearerToken: "secret"}, NewSignalHandler(func(ctx context.Context) error {
		reloads++
		if _, ok := ctx.Deadline(); ok {
			t.Error("client supplied reload deadline")
		}
		return nil
	}, func() { stops++ })).Handler()
	post := func(path, body, token string, code int, want string) {
		t.Helper()
		r := httptest.NewRequest(http.MethodPost, "/control/"+path, strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != code || (want != "" && (strings.TrimSpace(w.Body.String()) != want || w.Header().Get("Content-Type") != "application/json")) {
			t.Fatalf("%s: %d %s", path, w.Code, w.Body.String())
		}
	}
	for _, path := range []string{"signal", "config/reload"} {
		post(path, `{"signal":"TERM"}`, "bad", 401, "")
	}
	post("signal", `{"signal":"INT"}`, "secret", 400, "")
	post("signal", `{"signal":"TERM"} {}`, "secret", 400, "")
	post("signal", `{"signal":"TERM","reason":"`+strings.Repeat("x", 8192)+`"}`, "secret", 413, "")
	if stops+reloads != 0 {
		t.Fatal("rejected request dispatched")
	}
	status := 200
	hup := `{"success":true,"message":"signal SIGHUP processed successfully","signal":"SIGHUP"}`
	if runtime.GOOS == "windows" {
		status = 400
		hup = `{"success":false,"message":"","error":"signal SIGHUP is not supported on this platform"}`
	}
	post("config/reload", "", "secret", status, hup)
	post("signal", `{"signal":"hup","grace_period_seconds":1}`, "secret", status, hup)
	for range 3 {
		post("signal", `{"signal":" term "}`, "secret", 200, `{"success":true,"message":"signal SIGTERM processed successfully","signal":"SIGTERM"}`)
	}
	post("config/reload", "", "secret", 429, `{"success":false,"message":"","error":"rate limit exceeded"}`)
	wantReloads := 2
	if runtime.GOOS == "windows" {
		wantReloads = 0
	}
	if stops != 3 || reloads != wantReloads {
		t.Fatalf("stops=%d reloads=%d", stops, reloads)
	}
}

func TestReloadFailure(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("SIGHUP unavailable")
	}
	h := New(config.ControlPlaneConfig{}, NewSignalHandler(func(context.Context) error { return errors.New("sensitive detail") }, func() { t.Fatal("unexpected stop") })).Handler()
	w := httptest.NewRecorder()
	h.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/control/config/reload", nil))
	if w.Code != 500 || strings.Contains(w.Body.String(), "sensitive detail") {
		t.Fatalf("response %d %s", w.Code, w.Body.String())
	}
}
