package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestHello(t *testing.T) {
	s := New("test")
	h := s.Routes()

	cases := []struct {
		name   string
		query  string
		status int
		msg    string
	}{
		{"기본값", "", http.StatusOK, "hello, world"},
		{"정상 입력", "?name=gopher", http.StatusOK, "hello, gopher"},
		{"한글 입력", "?name=%ED%99%8D%EA%B8%B8%EB%8F%99", http.StatusOK, "hello, 홍길동"},
		{"스크립트 주입 거부", "?name=%3Cscript%3E", http.StatusBadRequest, ""},
		{"길이 초과 거부", "?name=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", http.StatusBadRequest, ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/api/v1/hello"+tc.query, nil))
			if rec.Code != tc.status {
				t.Fatalf("status = %d, want %d", rec.Code, tc.status)
			}
			if rec.Header().Get("X-Content-Type-Options") != "nosniff" {
				t.Fatal("보안 헤더 누락")
			}
			if tc.msg == "" {
				return
			}
			var body map[string]string
			if err := json.NewDecoder(rec.Body).Decode(&body); err != nil {
				t.Fatal(err)
			}
			if body["message"] != tc.msg {
				t.Fatalf("message = %q, want %q", body["message"], tc.msg)
			}
		})
	}
}

func TestReadiness(t *testing.T) {
	s := New("test")
	h := s.Routes()

	get := func() int {
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/readyz", nil))
		return rec.Code
	}
	if got := get(); got != http.StatusServiceUnavailable {
		t.Fatalf("준비 전 status = %d", got)
	}
	s.SetReady(true)
	if got := get(); got != http.StatusOK {
		t.Fatalf("준비 후 status = %d", got)
	}
}

func TestMethodNotAllowed(t *testing.T) {
	rec := httptest.NewRecorder()
	New("test").Routes().ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodPost, "/api/v1/hello", nil))
	if rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("status = %d", rec.Code)
	}
}
