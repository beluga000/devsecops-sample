// Package api 는 샘플 서비스의 HTTP 핸들러를 제공한다.
package api

import (
	"encoding/json"
	"net/http"
	"regexp"
	"sync/atomic"
)

// namePattern 은 입력값 허용 목록(allow-list) 검증에 쓴다.
var namePattern = regexp.MustCompile(`^[\p{L}\p{N} _-]{1,32}$`)

// Server 는 라우팅과 준비 상태를 가진다.
type Server struct {
	ready   atomic.Bool
	version string
}

// New 는 버전 정보를 받아 Server 를 만든다.
func New(version string) *Server {
	return &Server{version: version}
}

// SetReady 는 readiness 상태를 바꾼다. 종료 중에는 false 로 둬서 트래픽을 끊는다.
func (s *Server) SetReady(v bool) { s.ready.Store(v) }

// Routes 는 보안 헤더 미들웨어가 적용된 핸들러를 돌려준다.
func (s *Server) Routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.healthz)
	mux.HandleFunc("GET /readyz", s.readyz)
	mux.HandleFunc("GET /api/v1/hello", s.hello)
	return securityHeaders(mux)
}

func (s *Server) healthz(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func (s *Server) readyz(w http.ResponseWriter, _ *http.Request) {
	if !s.ready.Load() {
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"status": "not-ready"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"status": "ready"})
}

func (s *Server) hello(w http.ResponseWriter, r *http.Request) {
	name := r.URL.Query().Get("name")
	if name == "" {
		name = "world"
	}
	if !namePattern.MatchString(name) {
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid name"})
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{
		"message": "hello, " + name,
		"version": s.version,
	})
}

func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
