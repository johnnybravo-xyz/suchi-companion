// SPDX-License-Identifier: AGPL-3.0-or-later

// Loaded into Suchi's core/api test package via go test -overlay. Reuse its
// isolated database, blob store and multi-system fixtures, not a user's archive.
package api

import (
	"crypto/sha256"
	"fmt"
	"net/http/httptest"
	"os"
	"os/exec"
	"testing"

	"github.com/johnnybravo-xyz/suchi/core/approvals"
	"github.com/johnnybravo-xyz/suchi/core/auth"
	"github.com/johnnybravo-xyz/suchi/core/httpx"
	"github.com/johnnybravo-xyz/suchi/core/ui"
	pluginapi "github.com/johnnybravo-xyz/suchi/plugin-api"
	localauth "github.com/johnnybravo-xyz/suchi/plugins/local-auth"
)

func TestCompanionWire(t *testing.T) {
	s, mux := newSystemsBoundaryServer(t)
	seedSystemsBoundary(t, s)
	local, err := localauth.New(t.Context(), s.DB, s.Log, false, false)
	if err != nil {
		t.Fatal(err)
	}
	s.TokenIssuer = local.IssueAPIToken
	s.PasswordHasher = localauth.HashPassword
	s.PasswordVerifier = localauth.VerifyPassword
	s.SharePublicURL = "https://links.example"
	s.Approvals = approvals.New(s.DB, s.Log)
	pair := createMobilePairing(t, s)
	hash, err := localauth.HashPassword("contract-test-only")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.DB.Write.Exec(`UPDATE users SET password_hash=? WHERE id=1`, hash); err != nil {
		t.Fatal(err)
	}
	spec := approvals.Spec{Start: "review", States: map[string]approvals.State{
		"review": {Kind: "approve", Assignee: "user:1", Choices: []string{"approve"}, On: map[string]string{"approve": "done"}},
		"done":   {Kind: "end"},
	}}
	if _, err := s.Approvals.Register(t.Context(), 1, spec, "utility", nil); err != nil {
		t.Fatal(err)
	}
	run, err := s.Approvals.Start(t.Context(), 1, "utility", 103, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Approvals.Advance(t.Context(), run, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := s.DB.Write.Exec(`UPDATE documents SET created_at=-86400, content=content||' 2026-03-15' WHERE id=103`); err != nil {
		t.Fatal(err)
	}
	if _, err := s.DB.Write.Exec(`
		INSERT INTO saved_views(system_id, owner_id, name, filter_json, display, position, shared, created_at, updated_at)
		VALUES (1, 5, 'Shared utilities', '{"q":"utility","coverage":{"from":"2026-01","to":"2026-12","basis":"issued"}}', 'list', 0, 1, 0, 0)
	`); err != nil {
		t.Fatal(err)
	}
	seedDateIntelligence(t, s, 103, "pending", "2026-03-15")
	blobs, err := ui.New(s.DB, s.CAS, nil, s.Log)
	if err != nil {
		t.Fatal(err)
	}
	mux.HandleFunc("POST /api/token/", local.TokenHandler)
	mux.HandleFunc("POST /api/logout", local.LogoutHandler)
	mux.HandleFunc("GET /api/documents/{id}/download", blobs.Download)
	mux.HandleFunc("GET /api/documents/{id}/preview", blobs.Preview)
	chain := &auth.Chain{Authenticators: []pluginapi.Authenticator{local}}
	server := httptest.NewServer(httpx.Authenticate(chain, s.Log)(httpx.SecFetchSite(mux)))
	defer server.Close()
	https := httptest.NewTLSServer(server.Config.Handler)
	defer https.Close()

	cmd := exec.CommandContext(t.Context(), "flutter", "test", "--no-pub", "-r", "expanded", "tool/contract/client_test.dart")
	cmd.Dir = os.Getenv("COMPANION_ROOT")
	cmd.Env = append(cmd.Environ(), "SUCHI_TEST_ORIGIN="+server.URL, "SUCHI_TEST_PAIRING="+pair.Code,
		"SUCHI_TEST_HTTPS="+https.URL, fmt.Sprintf("SUCHI_TEST_CERT=%x", sha256.Sum256(https.Certificate().Raw)))
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
}
