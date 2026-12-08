#!/usr/bin/python3
"""Builds the Linnet demo sandbox: made-up projects and chat history.

    scripts/demo/seed.py [root]        # default root: ~/LinnetDemo

Layout (the demo app treats <root>/home as "~"):
    <root>/home/Developer/<project>/...          real folders with a few files
    <root>/home/.claude/projects/<enc>/<id>.jsonl chats in the CLI's transcript format

Everything is fictional. Re-running wipes and rebuilds the sandbox.
"""
import json
import os
import re
import shutil
import sys
import time
import uuid
from datetime import datetime, timezone

ROOT = os.path.abspath(os.path.expanduser(sys.argv[1] if len(sys.argv) > 1 else "~/LinnetDemo"))
HOME = os.path.join(ROOT, "home")
DEV = os.path.join(HOME, "Developer")
PROJECTS = os.path.join(HOME, ".claude", "projects")
MODEL = "claude-opus-5-5"
NOW = time.time()

# ---------------------------------------------------------------- project folders

FILES = {
    "ledger-api": {
        "go.mod": "module github.com/northwind/ledger-api\n\ngo 1.24\n",
        "README.md": "# ledger-api\n\nDouble-entry ledger and payments service.\n",
        "internal/payments/handler.go": "package payments\n",
        "internal/payments/idempotency.go": "package payments\n",
        "internal/payments/handler_test.go": "package payments\n",
        "internal/store/postgres.go": "package store\n",
        "migrations/0007_idempotency_keys.sql": "-- idempotency keys\n",
    },
    "aurora-weather": {
        "Package.swift": "// swift-tools-version:6.0\n",
        "README.md": "# Aurora\n\nA calm little weather app for iOS and macOS.\n",
        "Sources/Aurora/Services/ForecastService.swift": "import Foundation\n",
        "Sources/Aurora/Views/HourlyStrip.swift": "import SwiftUI\n",
        "Sources/Aurora/Views/ForecastCard.swift": "import SwiftUI\n",
        "Sources/Aurora/Support/UnitFormatter.swift": "import Foundation\n",
        "Tests/AuroraTests/UnitFormatterTests.swift": "import XCTest\n",
    },
    "pixel-garden": {
        "package.json": "{\n  \"name\": \"pixel-garden\",\n  \"private\": true\n}\n",
        "src/main.ts": "export {}\n",
        "src/sprites/atlas.ts": "export {}\n",
        "src/world/daylight.ts": "export {}\n",
    },
    "docs-site": {
        "astro.config.mjs": "export default {}\n",
        "src/content/docs/getting-started.md": "# Getting started\n",
    },
    "ml-experiments": {
        "pyproject.toml": "[project]\nname = \"ml-experiments\"\n",
        "notebooks/tokenizers.ipynb": "{}\n",
        "bench/throughput.py": "\n",
    },
    "dotfiles": {
        ".zshrc": "# zsh\n",
        "install.sh": "#!/bin/sh\n",
    },
}

# ---------------------------------------------------------------- transcript builder


class Chat:
    def __init__(self, project, title, age_hours):
        self.cwd = os.path.join(DEV, project)
        self.title = title
        self.id = str(uuid.uuid4())
        self.t = NOW - age_hours * 3600 - 600
        self.lines = []
        self.last = None
        self.tools = {}

    def _line(self, obj):
        self.t += 7
        u = str(uuid.uuid4())
        base = {"parentUuid": self.last, "isSidechain": False, "userType": "external", "cwd": self.cwd,
                "sessionId": self.id, "version": "2.4.1", "gitBranch": "main", "uuid": u,
                "timestamp": datetime.fromtimestamp(self.t, timezone.utc).isoformat().replace("+00:00", "Z")}
        base.update(obj)
        self.lines.append(base)
        self.last = u

    def user(self, text):
        self._line({"type": "user", "message": {"role": "user", "content": text}})
        return self

    def _assistant(self, block):
        self._line({"type": "assistant", "message": {
            "id": "msg_" + uuid.uuid4().hex[:20], "type": "message", "role": "assistant", "model": MODEL,
            "content": [block], "stop_reason": None,
            "usage": {"input_tokens": 8, "output_tokens": 120, "cache_read_input_tokens": 21000,
                      "cache_creation": {"ephemeral_1h_input_tokens": 600, "ephemeral_5m_input_tokens": 0}}}})

    def think(self, text):
        self._assistant({"type": "thinking", "thinking": text, "signature": "demo"})
        return self

    def say(self, text):
        self._assistant({"type": "text", "text": text})
        return self

    def tool(self, name, inp, result, is_error=False):
        tid = "toolu_" + uuid.uuid4().hex[:22]
        self._assistant({"type": "tool_use", "id": tid, "name": name, "input": inp})
        self._line({"type": "user", "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": tid, "content": result, "is_error": is_error}]}})
        return self

    def p(self, rel):
        return os.path.join(self.cwd, rel)

    def write(self):
        self.lines.append({"type": "custom-title", "customTitle": self.title, "sessionId": self.id})
        d = os.path.join(PROJECTS, re.sub(r"[^A-Za-z0-9]", "-", self.cwd))
        os.makedirs(d, exist_ok=True)
        path = os.path.join(d, self.id + ".jsonl")
        with open(path, "w") as f:
            for line in self.lines:
                f.write(json.dumps(line) + "\n")
        os.utime(path, (self.t, self.t))


# ---------------------------------------------------------------- chats

def idempotency_chat():
    c = Chat("ledger-api", "Add idempotency keys to payments", 1.5)
    c.user("Clients sometimes retry POST /payments after a timeout and we charge twice. "
           "Add idempotency key support so a retried request returns the original result.")
    c.think("Retries after a timeout create duplicate charges. The standard fix is an Idempotency-Key header: "
            "store the key with the request hash and the response, and replay the stored response on a retry. "
            "Need a table, a lookup in the handler, and a guard for the same key with a different body.")
    c.say("I'll look at how the payments handler is wired first.")
    c.tool("Grep", {"pattern": "func \\(h \\*Handler\\) Create", "path": "internal"},
           "internal/payments/handler.go:58:func (h *Handler) Create(w http.ResponseWriter, r *http.Request) {")
    c.tool("Read", {"file_path": c.p("internal/payments/handler.go"), "offset": 58, "limit": 14},
           "    58\tfunc (h *Handler) Create(w http.ResponseWriter, r *http.Request) {\n"
           "    59\t\tvar req CreatePaymentRequest\n"
           "    60\t\tif err := decode(r, &req); err != nil {\n"
           "    61\t\t\twriteError(w, http.StatusBadRequest, err)\n"
           "    62\t\t\treturn\n"
           "    63\t\t}\n"
           "    64\t\tpayment, err := h.svc.Charge(r.Context(), req)\n"
           "    65\t\tif err != nil {\n"
           "    66\t\t\twriteError(w, statusFor(err), err)\n"
           "    67\t\t\treturn\n"
           "    68\t\t}\n"
           "    69\t\twriteJSON(w, http.StatusCreated, payment)\n"
           "    70\t}")
    c.say("There's no dedup at all, so every retry reaches `Charge`. I'll add a table for keys, "
          "then check it in the handler before charging.")
    c.tool("Write", {"file_path": c.p("migrations/0007_idempotency_keys.sql"), "content":
                     "CREATE TABLE idempotency_keys (\n"
                     "    key          text PRIMARY KEY,\n"
                     "    request_hash bytea NOT NULL,\n"
                     "    status       int,\n"
                     "    response     jsonb,\n"
                     "    created_at   timestamptz NOT NULL DEFAULT now()\n"
                     ");\n\n"
                     "CREATE INDEX idempotency_keys_created_at ON idempotency_keys (created_at);\n"},
           "File created successfully at: " + c.p("migrations/0007_idempotency_keys.sql"))
    c.tool("Edit", {"file_path": c.p("internal/payments/handler.go"),
                    "old_string": "\tpayment, err := h.svc.Charge(r.Context(), req)\n"
                                  "\tif err != nil {\n"
                                  "\t\twriteError(w, statusFor(err), err)\n"
                                  "\t\treturn\n"
                                  "\t}\n"
                                  "\twriteJSON(w, http.StatusCreated, payment)",
                    "new_string": "\tkey := r.Header.Get(\"Idempotency-Key\")\n"
                                  "\tif key != \"\" {\n"
                                  "\t\tif saved, ok, err := h.keys.Lookup(r.Context(), key, req.Hash()); err != nil {\n"
                                  "\t\t\twriteError(w, statusFor(err), err) // ErrKeyReused -> 422\n"
                                  "\t\t\treturn\n"
                                  "\t\t} else if ok {\n"
                                  "\t\t\tsaved.Replay(w)\n"
                                  "\t\t\treturn\n"
                                  "\t\t}\n"
                                  "\t}\n"
                                  "\tpayment, err := h.svc.Charge(r.Context(), req)\n"
                                  "\tif err != nil {\n"
                                  "\t\twriteError(w, statusFor(err), err)\n"
                                  "\t\treturn\n"
                                  "\t}\n"
                                  "\th.keys.Save(r.Context(), key, req.Hash(), http.StatusCreated, payment)\n"
                                  "\twriteJSON(w, http.StatusCreated, payment)"},
           "The file " + c.p("internal/payments/handler.go") + " has been updated successfully.")
    c.tool("Bash", {"command": "go test ./internal/payments/...", "description": "Run payments tests"},
           "ok  \tgithub.com/northwind/ledger-api/internal/payments\t0.412s")
    c.say("Idempotency keys are in. A retried `POST /payments` with the same `Idempotency-Key` now gets the "
          "original response instead of a second charge.\n\n"
          "| Request | Behaviour |\n|---|---|\n"
          "| New key | Charge, then store the response |\n"
          "| Same key, same body | Replay stored response, no charge |\n"
          "| Same key, different body | `422 Unprocessable Entity` |\n"
          "| No key | Unchanged |\n\n"
          "Keys older than 24 hours can be pruned with the new `created_at` index. "
          "Want me to add a nightly cleanup job?")
    return c


def simple(project, title, age_hours, prompt, reply, tools=()):
    c = Chat(project, title, age_hours)
    c.user(prompt)
    for name, inp, result in tools:
        c.tool(name, {k: (c.p(v) if k == "file_path" else v) for k, v in inp.items()}, result)
    c.say(reply)
    return c


CHATS = [
    idempotency_chat,
    lambda: simple("ledger-api", "Fix flaky webhook retry test", 26,
                   "TestWebhookRetry fails about 1 in 20 runs on CI. Can you find out why?",
                   "The test races the retry timer: it sleeps 100ms and expects exactly two attempts, but the "
                   "backoff jitter can push the second attempt past that. I switched it to the fake clock "
                   "the other tests use, so it now advances time explicitly. 200 runs in a row pass.",
                   [("Bash", {"command": "go test -run TestWebhookRetry -count=200 ./internal/webhooks/"},
                     "ok  \tgithub.com/northwind/ledger-api/internal/webhooks\t3.184s")]),
    lambda: simple("ledger-api", "Explain the reconciliation flow", 74,
                   "Walk me through how nightly reconciliation works.",
                   "Reconciliation runs at 02:00 UTC in three steps:\n\n1. **Pull** settlement files from each "
                   "provider.\n2. **Match** each line to a ledger entry by provider reference and amount.\n"
                   "3. **Flag** anything unmatched into `recon_exceptions` for review.\n\nMatched entries "
                   "are marked `settled`; nothing is ever changed automatically."),
    lambda: simple("ledger-api", "Move config to environment variables", 170,
                   "Replace config.yaml with environment variables, keeping the same defaults.",
                   "Done. All 14 settings now come from `LEDGER_*` environment variables with the same "
                   "defaults, and `config.yaml` is gone. `.env.example` lists every variable."),
    lambda: simple("aurora-weather", "Dark mode for the forecast cards", 5,
                   "The forecast cards look washed out in dark mode. Can you fix the colors?",
                   "The cards used fixed light colors. They now use the asset catalog's semantic colors, "
                   "so both modes get proper contrast. The temperature gradient also adapts.",
                   [("Edit", {"file_path": "Sources/Aurora/Views/ForecastCard.swift",
                              "old_string": ".background(Color(white: 0.96))",
                              "new_string": ".background(.cardBackground)"},
                     "The file was updated successfully.")]),
    lambda: simple("aurora-weather", "Crash when location is denied", 50,
                   "The app crashes on launch if location access was denied.",
                   "Found it: `LocationProvider` force-unwrapped the last known location. It now falls back "
                   "to the saved city, or shows the city picker if there isn't one."),
    lambda: simple("aurora-weather", "Unit tests for UnitFormatter", 98,
                   "Write unit tests for UnitFormatter.",
                   "Added 12 tests covering Celsius/Fahrenheit, wind speed units, rounding at .5, and "
                   "locales with comma decimals. All pass."),
    lambda: simple("pixel-garden", "Add a day and night cycle", 9,
                   "Add a day/night cycle that tints the whole garden.",
                   "The world now has a 10-minute day. `daylight.ts` blends four palette keyframes "
                   "(dawn, noon, dusk, night) and the renderer applies the tint in one pass."),
    lambda: simple("pixel-garden", "Load sprites from one atlas", 120,
                   "Pack the sprites into a single atlas and load that instead of 80 separate PNGs.",
                   "Sprites now come from `atlas.png` plus `atlas.json`. First load dropped from 1.9s to "
                   "0.3s on a cold cache."),
    lambda: simple("docs-site", "Add search with Pagefind", 30,
                   "Add full-text search to the docs.",
                   "Pagefind now indexes the built site and the search box sits in the header. "
                   "Press `/` to focus it."),
    lambda: simple("ml-experiments", "Compare tokenizer throughput", 60,
                   "Benchmark the three tokenizers on the 1GB corpus.",
                   "| Tokenizer | MB/s |\n|---|---|\n| BPE (Rust) | 212 |\n| SentencePiece | 148 |\n"
                   "| Pure Python | 9 |\n\nThe Rust BPE is the clear choice for preprocessing."),
    lambda: simple("dotfiles", "Speed up zsh startup", 200,
                   "My shell takes almost a second to start. Why?",
                   "Most of it was `nvm` loading eagerly (610ms). It now loads lazily on first use of "
                   "`node`, `npm` or `nvm`. Startup is down to 90ms."),
]


def main():
    if os.path.exists(ROOT):
        shutil.rmtree(ROOT)
    for project, files in FILES.items():
        for rel, body in files.items():
            path = os.path.join(DEV, project, rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as f:
                f.write(body)
    for make in CHATS:
        make().write()
    print(f"Seeded {len(CHATS)} chats in {len(FILES)} projects under {ROOT}")


if __name__ == "__main__":
    main()
