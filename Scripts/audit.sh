#!/usr/bin/env bash
# audit.sh — DozableKit's neutrality gate (workspace template, allowlist form borrowed
# from repo/lib/GhosttyTerminalKit/Scripts/audit.sh).
#
# The package's promise: a Linux sandbox for ANY macOS host — an app, a CLI, a test runner — that
# depends on Apple's Containerization and nothing else, and carries no host's identity. Checked,
# not asserted:
#   1. Every import under Sources/ is on the allowlist (no UI framework, no host module).
#   2. No denylisted import (Scripts/import-denylist.txt) — belt and braces for the UI frameworks.
#   3. The manifest's remote dependencies are on an allowlist: apple/containerization pinned EXACT,
#      plus (580) swift-nio, swift-nio-ssl, swift-certificates, swift-asn1 — apple/* packages that
#      containerization already resolves, used by the egress proxy's TLS (README "Dependencies"),
#      and (585) swift-argument-parser for the `doz` CLI — imported only by its command targets.
#   4. No app-brand literal (a bundle id, a product or storage directory name) survives.
#   5. The committed deckhold binary is the one Guest/deckhold/PROVENANCE.md records.
#   6. The committed doznet binary is the one Guest/doznet/PROVENANCE.md records (6b: dozview's, and no libfuse;
#      6c: tmux's, and its licence texts; 6d: dozchat's — static, under 256 KB).
#   7. (590) The web UI's committed assets are exactly what Sources/DozableWeb/WebSource builds, and
#      its modules stay where they belong (NIOHTTP1 in DozableWeb; LaunchServices in `doz ui`).
#   8. (592) The product's OLD name is gone: no file in the repo (sources, tests, scripts, docs, CI)
#      carries it, in any case, nor its short `snz` prefixes. Nothing is allow-listed — the rename
#      kept no compatibility (owner ruling) and this repo holds no history file. Only third-party
#      vendored bytes are skipped (they are pinned by VENDOR.json and never edited).
# (No Linux seam check: this package is macOS-only by nature — Virtualization.framework + vmnet.)
set -euo pipefail

PACKAGE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$PACKAGE/Package.swift"
DENYLIST="$PACKAGE/Scripts/import-denylist.txt"

fail() {
    printf 'x audit: %s\n' "$1" >&2
    exit 1
}

[[ -f "$MANIFEST" ]] || fail "missing Package.swift"
[[ -f "$DENYLIST" ]] || fail "missing import denylist"

# ── 1. Import allowlist ──────────────────────────────────────────────────────
# 585: + the CLI's own targets (DozableHost, DozableCLI), the system SQLite3 (the host's metrics) and
# ArgumentParser — each confined below to where it belongs.
# 590: + DozableWeb (the `doz ui` target), NIOHTTP1 (swift-nio's own HTTP/1.1 codec — the same
# package, no new dependency) and CoreServices (LaunchServices opens the browser without putting the
# one-use link in a process argument) — each confined in step 1b.
# 591: + NIOWebSocket (swift-nio's own WebSocket codec — the same package) for `doz ui`'s
# browser terminals, confined to Sources/DozableWeb in step 1b.
# 594: + Yams (the project file doz_project.yaml — owner ruling D9), confined to Sources/DozableCLI in step 1b.
# 606: + dnssd (the system's Bonjour client — `doz serve` announces itself), confined in step 1b.
# 614: + DozableCloud (the official builds' closed package — statistics and sign-up), confined in step 1b to the
# executable's main, under #if DOZ_CLOUD — a build from the repository never has it.
# 637: + DozableTUI (the CLI's terminal components and colour switch), which itself imports Foundation and Darwin only
# (step 1b).
# 667: + AVFoundation — macOS's microphone permission for sandboxes with sound (its status, and the question when
# undecided); it never opens a device. Confined in step 1b to Sources/DozableHost/Microphone.swift.
# 819: + IOKit — whether someone is watching (the person's idle time, the screen locked, the console session), read
# only, for the not-running panel's animation. Confined in step 1b to Sources/DozableCLI/Watching.swift.
# The chat server: + DozableChat (its own target), confined in step 1d: Foundation, Darwin, CryptoKit, the system SQLite3
# and swift-nio's NIOCore, NIOPosix and NIOHTTP1 only — none of the VM parts.
# The menu bar app: + AppKit and ServiceManagement (Start at Login — SMAppService; its executable target only) and its
# own core module — confined in step 1c. 791: + WebKit, the dashboard's own window — in
# Sources/DozableMenuBar/DashboardWindowController.swift alone (step 1c).
ALLOWED='Foundation|Darwin|os|CryptoKit|Security|AppKit|ServiceManagement|WebKit|DozableMenuBarCore|NIOCore|NIOEmbedded|NIOPosix|NIOSSL|X509|SwiftASN1|Virtualization|Containerization|ContainerizationArchive|ContainerizationEXT4|SystemPackage|ContainerizationError|ContainerizationExtras|ContainerizationOCI|ContainerizationOS|DozableKit|DozableHost|DozableCLI|SQLite3|ArgumentParser|DozableWeb|NIOHTTP1|NIOWebSocket|CoreServices|Yams|dnssd|DozableCloud|DozableTUI|AVFoundation|DozableChat|IOKit'
BAD=$(grep -rhoE --include='*.swift' '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(public[[:space:]]+)?import[[:space:]]+[A-Za-z_][A-Za-z0-9_.]*' \
        "$PACKAGE/Sources" \
      | sed -E 's/.*import[[:space:]]+//' \
      | sort -u \
      | grep -vE "^(${ALLOWED})$" || true)
if [[ -n "$BAD" ]]; then
    printf 'x audit: import outside the allowlist:\n' >&2
    printf '    %s\n' $BAD >&2
    exit 1
fi

# ── 1b. (585) Confinement: the LIBRARY imports none of the CLI's additions, and only the CLI's
#        command targets import ArgumentParser (the host needs no argument parsing) ─────────────
LEAK=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+(ArgumentParser|SQLite3|DozableHost|DozableCLI|DozableWeb|DozableChat|NIOHTTP1|NIOWebSocket|CoreServices|Yams)([[:space:]]|$)' \
        "$PACKAGE/Sources/DozableKit" || true)
[[ -z "$LEAK" ]] || fail "the library imports a CLI-only module:
$LEAK"
AP=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+ArgumentParser([[:space:]]|$)' "$PACKAGE/Sources" \
      | grep -vE "/Sources/(DozableCLI|doz)/" || true)
[[ -z "$AP" ]] || fail "ArgumentParser is imported outside Sources/DozableCLI and Sources/doz:
$AP"
# 637: DozableTUI stands alone — Foundation and Darwin, nothing of the host, the web layer or the argument parser.
TUI=$(grep -rhoE --include='*.swift' '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(public[[:space:]]+)?import[[:space:]]+[A-Za-z_][A-Za-z0-9_.]*' \
        "$PACKAGE/Sources/DozableTUI" | sed -E 's/.*import[[:space:]]+//' | sort -u | grep -vE '^(Foundation|Darwin)$' || true)
[[ -z "$TUI" ]] || fail "Sources/DozableTUI imports more than Foundation and Darwin:
$TUI"
# 594: Yams reads the project file — the CLI's commands only (never the library, the host or the web UI). 617: and the
# YAML recipe sources (Sources/DozableCLI/RecipeSource.swift), compiled to JSON that DozableKit embeds.
YA=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+Yams([[:space:]]|$)' "$PACKAGE/Sources" \
      | grep -vE "/Sources/DozableCLI/" || true)
[[ -z "$YA" ]] || fail "Yams is imported outside Sources/DozableCLI:
$YA"

# 590: the HTTP codec only in the web target; LaunchServices only in the `doz ui` command; the
#      host never imports the web layer (the UI is a CLIENT of the host, never inside it).
H1=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+NIOHTTP1([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/(DozableWeb|DozableChat)/" || true)
[[ -z "$H1" ]] || fail "NIOHTTP1 is imported outside Sources/DozableWeb and Sources/DozableChat:
$H1"
# The system SQLite: the daemon's metrics and the chat server's room store, nowhere else.
SQ=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+SQLite3([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/(DozableHost|DozableChat)/" || true)
[[ -z "$SQ" ]] || fail "SQLite3 is imported outside Sources/DozableHost and Sources/DozableChat:
$SQ"
WS=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+NIOWebSocket([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/DozableWeb/" || true)
[[ -z "$WS" ]] || fail "NIOWebSocket is imported outside Sources/DozableWeb:
$WS"
# 599b: + Sources/DozableHost/MacDefaultApp.swift — LaunchServices asked, read-only, which app is a file's
#       default (the notice names it); it opens nothing.
# 643: + Sources/DozableHost/FileWatch.swift — FSEvents watches a sandbox's SHARED folder on the Mac (read-only: it
#       is told what changed; it opens, writes and launches nothing).
CS=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+CoreServices([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/DozableCLI/UICommand.swift$|/Sources/DozableHost/MacDefaultApp.swift$|/Sources/DozableHost/FileWatch.swift$" || true)
[[ -z "$CS" ]] || fail "CoreServices is imported outside Sources/DozableCLI/UICommand.swift, Sources/DozableHost/MacDefaultApp.swift and Sources/DozableHost/FileWatch.swift:
$CS"
# 667: the microphone's permission only in Microphone.swift (a status and a question — never a capture).
AV=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+AVFoundation([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/DozableHost/Microphone.swift$" || true)
[[ -z "$AV" ]] || fail "AVFoundation is imported outside Sources/DozableHost/Microphone.swift:
$AV"
IOK=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+IOKit([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/DozableCLI/Watching.swift$" || true)
[[ -z "$IOK" ]] || fail "IOKit is imported outside Sources/DozableCLI/Watching.swift:
$IOK"
AVC=$(grep -nE 'AVCaptureSession|AVAudioEngine|AVCaptureDeviceInput|AVAudioRecorder' "$PACKAGE/Sources/DozableHost/Microphone.swift" || true)
[[ -z "$AVC" ]] || fail "Microphone.swift opens a device — it may only read and ask the permission:
$AVC"
# 606: Bonjour only in doz serve's announcer.
DN=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+dnssd([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/DozableWeb/WebBonjour.swift$" || true)
[[ -z "$DN" ]] || fail "dnssd is imported outside Sources/DozableWeb/WebBonjour.swift:
$DN"
# 606/645: only the dashboard's LAN side (ServeCommand.swift's LANDashboard — `doz ui --lan`) binds beyond loopback;
# UICommand.swift (the browser opener, CoreServices) never constructs the network profile itself.
BS=$(grep -rlE --include='*.swift' 'bindServe\(|WebServeState\(' "$PACKAGE/Sources" | grep -vE "/Sources/DozableWeb/(WebServer|WebServeState)\.swift$|/Sources/DozableCLI/ServeCommand\.swift$" || true)
[[ -z "$BS" ]] || fail "the network (LAN) profile is constructed outside DozableWeb and ServeCommand.swift:
$BS"
grep -qE 'bindServe|WebServeState|WebServeConfig' "$PACKAGE/Sources/DozableCLI/UICommand.swift" && fail "UICommand.swift may not construct the LAN profile — that is ServeCommand.swift's LANDashboard"
WH=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+DozableWeb([[:space:]]|$)' "$PACKAGE/Sources/DozableHost" || true)
[[ -z "$WH" ]] || fail "the host imports the web UI (the UI is a client of the host):
$WH"

# 614: the official builds' closed package is reached from ONE place: the executable's main, under
#      `#if DOZ_CLOUD` (Usage.install; Package.swift defines it only with the package). Nothing else may name it.
DC=$(grep -rlE --include='*.swift' 'DozableCloud' "$PACKAGE/Sources" | grep -vE "/Sources/doz/DozableMain.swift$" || true)
[[ -z "$DC" ]] || fail "DozableCloud is named outside Sources/doz/DozableMain.swift:
$DC"
[[ "$(grep -cE '^[[:space:]]*#if DOZ_CLOUD$' "$PACKAGE/Sources/doz/DozableMain.swift")" == 2 ]] \
    || fail "Sources/doz/DozableMain.swift must reach DozableCloud only under #if DOZ_CLOUD (the import and the install)"

# ── 1c. The menu bar app (docs/engineering/menu-bar-app.md): a client of the doz COMMAND, never of the engine ──────
#        AppKit and ServiceManagement only under Sources/DozableMenuBar/ (ServiceManagement in LoginService.swift alone:
#        SMAppService is reached in one file, which every test run replaces by the recording service); DozableMenuBarCore imports only Foundation, Security and os; no
#        Sources/DozableMenuBar* file imports another module of this package (DozableKit, DozableHost, DozableCLI, …);
#        no other target imports AppKit, SwiftUI or ServiceManagement; and the manifest gives neither target a dependency
#        but the app's on its core (no package at all).
UI=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+(AppKit|SwiftUI|ServiceManagement)([[:space:]]|$)' "$PACKAGE/Sources" \
      | grep -vE "/Sources/DozableMenuBar/" || true)
[[ -z "$UI" ]] || fail "AppKit, SwiftUI or ServiceManagement is imported outside Sources/DozableMenuBar:
$UI"
WK=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+WebKit([[:space:]]|$)' "$PACKAGE/Sources" \
      | grep -vE "/Sources/DozableMenuBar/DashboardWindowController\.swift$" || true)
[[ -z "$WK" ]] || fail "WebKit is imported outside Sources/DozableMenuBar/DashboardWindowController.swift:
$WK"
SMS=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+ServiceManagement([[:space:]]|$)' "$PACKAGE/Sources" \
      | grep -vE "/Sources/DozableMenuBar/LoginService\.swift$" || true)
[[ -z "$SMS" ]] || fail "ServiceManagement is imported outside Sources/DozableMenuBar/LoginService.swift:
$SMS"
MBC=$(grep -rhoE --include='*.swift' '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(public[[:space:]]+)?import[[:space:]]+[A-Za-z_][A-Za-z0-9_.]*' \
        "$PACKAGE/Sources/DozableMenuBarCore" | sed -E 's/.*import[[:space:]]+//' | sort -u | grep -vE '^(Foundation|Security|os)$' || true)
[[ -z "$MBC" ]] || fail "Sources/DozableMenuBarCore imports more than Foundation, Security and os:
$MBC"
MBA=$(grep -rhoE --include='*.swift' '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(public[[:space:]]+)?import[[:space:]]+[A-Za-z_][A-Za-z0-9_.]*' \
        "$PACKAGE/Sources/DozableMenuBar" | sed -E 's/.*import[[:space:]]+//' | sort -u | grep -vE '^(Foundation|AppKit|ServiceManagement|WebKit|os|Security|DozableMenuBarCore)$' || true)
[[ -z "$MBA" ]] || fail "Sources/DozableMenuBar imports a module of the engine or a package (it may use AppKit, ServiceManagement, WebKit, Foundation, os, Security and DozableMenuBarCore only):
$MBA"
MBX=$(grep -rlE --include='*.swift' '^[[:space:]]*import[[:space:]]+DozableMenuBarCore([[:space:]]|$)' "$PACKAGE/Sources" | grep -vE "/Sources/DozableMenuBar/" || true)
[[ -z "$MBX" ]] || fail "DozableMenuBarCore is imported outside the menu bar app:
$MBX"
python3 - "$MANIFEST" <<'PY' || fail "Package.swift: the menu bar app's targets may depend on nothing but DozableMenuBar → DozableMenuBarCore (no engine target, no package)"
import re, sys
text = open(sys.argv[1]).read()
def deps(name):
    m = re.search(r'\.(?:target|executableTarget)\(\s*name:\s*"%s"(.*?)\n\s*\)' % re.escape(name), text, re.S)
    if not m: print("  no target " + name, file=sys.stderr); sys.exit(1)
    d = re.search(r'dependencies:\s*\[(.*?)\]', m.group(1), re.S)
    return re.findall(r'"([^"]+)"', d.group(1)) if d else [], (".product(" in d.group(1)) if d else False
core, core_prod = deps("DozableMenuBarCore")
app, app_prod = deps("DozableMenuBar")
bad = []
if core or core_prod: bad.append("DozableMenuBarCore depends on %s" % (core or "a package product"))
if app != ["DozableMenuBarCore"] or app_prod: bad.append("DozableMenuBar depends on %s" % app)
for b in bad: print("  " + b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY

# ── 1d. The chat server (docs/engineering/chat.md) depends on none of the VM parts: its sources import Foundation, Darwin,
#        CryptoKit, SQLite3, NIOCore, NIOPosix and NIOHTTP1 only (no DozableKit, DozableHost, DozableWeb, no Security — so no
#        Keychain), and its target depends on no other target of this package.
CH=$(grep -rhoE --include='*.swift' '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(public[[:space:]]+)?import[[:space:]]+[A-Za-z_][A-Za-z0-9_.]*' \
        "$PACKAGE/Sources/DozableChat" | sed -E 's/.*import[[:space:]]+//' | sort -u | grep -vE '^(Foundation|Darwin|CryptoKit|SQLite3|NIOCore|NIOPosix|NIOHTTP1)$' || true)
[[ -z "$CH" ]] || fail "Sources/DozableChat imports more than Foundation, Darwin, CryptoKit, SQLite3, NIOCore, NIOPosix and NIOHTTP1:
$CH"
python3 - "$MANIFEST" <<'PY' || fail "Package.swift: the DozableChat target may depend on swift-nio's NIOCore, NIOPosix and NIOHTTP1 only"
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r'\.target\(\s*name:\s*"DozableChat"(.*?)\n\s*\)', text, re.S)
if not m: print("  no target DozableChat", file=sys.stderr); sys.exit(1)
d = re.search(r'dependencies:\s*\[(.*?)\]\s*,\s*\n', m.group(1), re.S)
deps = d.group(1) if d else ""
targets = re.findall(r'(?<!name: )"([A-Za-z]+)"(?!,\s*package)', re.sub(r'\.product\([^)]*\)', '', deps))
products = re.findall(r'\.product\(name:\s*"([^"]+)",\s*package:\s*"([^"]+)"\)', deps)
bad = [t for t in targets] + [f"{n} ({p})" for n, p in products if p != "swift-nio" or n not in ("NIOCore", "NIOPosix", "NIOHTTP1")]
for b in bad: print("  DozableChat depends on " + b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY

# ── 2. Denylist ──────────────────────────────────────────────────────────────
ALTS=$(grep -v '^#' "$DENYLIST" | grep -v '^$' | paste -sd'|' -)
if [[ -n "$ALTS" ]]; then
    # The menu bar app (Sources/DozableMenuBar) is the one place AppKit belongs (step 1c); every other denylisted module
    # is refused there as everywhere.
    DENIED=$(grep -rnE --include='*.swift' \
        "^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+(${ALTS})([[:space:]]|$|\.)" \
        "$PACKAGE/Sources" | grep -vE "^$PACKAGE/Sources/DozableMenuBar/[^:]+:[0-9]+:[[:space:]]*import[[:space:]]+AppKit[[:space:]]*$" \
        | grep -vE "^$PACKAGE/Sources/DozableMenuBar/DashboardWindowController\.swift:[0-9]+:[[:space:]]*import[[:space:]]+WebKit[[:space:]]*$" | head -20 || true)
    [[ -z "$DENIED" ]] || fail "denylisted import:
$DENIED"
fi

# ── 3. The dependency allowlist: containerization pinned exactly, plus (580) the four apple/*
#       packages containerization already resolves, for the egress proxy's TLS ────────────────
# 585: + swift-argument-parser (apple/*, also already resolved by containerization) for the doz
# CLI's command targets only — step 1b keeps it out of the library and the host.
ALLOWED_DEPS='https://github.com/apple/containerization.git
https://github.com/apple/swift-argument-parser.git
https://github.com/apple/swift-asn1.git
https://github.com/apple/swift-certificates.git
https://github.com/apple/swift-nio-ssl.git
https://github.com/apple/swift-nio.git
https://github.com/jpsim/Yams.git'
DEPS=$(grep -oE '\.package\(url: "[^"]+"' "$MANIFEST" | sed -E 's/.*"(.*)"/\1/' | sort -u)
EXTRA=$(comm -23 <(printf '%s\n' "$DEPS") <(printf '%s\n' "$ALLOWED_DEPS" | sort -u))
[[ -z "$EXTRA" ]] || fail "the manifest declares dependencies outside the allowlist (Scripts/audit.sh step 3):
$EXTRA"
grep -qE '\.package\(url: "https://github.com/apple/containerization.git", exact: "[0-9]+\.[0-9]+\.[0-9]+"\)' "$MANIFEST" \
    || fail "apple/containerization must be pinned with exact: (the sleep design depends on its internals' shape)"
grep -qE '\.package\(url: "https://github.com/jpsim/Yams.git", exact: "[0-9]+\.[0-9]+\.[0-9]+"\)' "$MANIFEST" \
    || fail "jpsim/Yams must be pinned with exact: (594, owner ruling D9 — the one non-apple dependency)"

# ── 4. No host brand ─────────────────────────────────────────────────────────
BRAND=$(grep -rnE --include='*.swift' 'com\.deckosaurus\.|com\.roundrect\.|"[^"]*(Deckosaurus|SandboxLab)[^"]*"|sandboxlab' \
        "$PACKAGE/Sources" | head -10 || true)
[[ -z "$BRAND" ]] || fail "a host brand literal survives in the package:
$BRAND"

# ── 4b. (611) The licence texts in Licences/ are the ones Licences/SOURCES.md records ───────────
for f in "$PACKAGE"/Licences/*.LICENSE "$PACKAGE"/Licences/*.NOTICE; do
    b="$(basename "$f")"
    want="$(grep -F "\`$b\`" "$PACKAGE/Licences/SOURCES.md" | grep -oE '`[0-9a-f]{64}`' | tr -d '`')"
    [[ -n "$want" && "$(shasum -a 256 "$f" | cut -d' ' -f1)" == "$want" ]] \
        || fail "Licences/$b is not the text Licences/SOURCES.md records (fetch it again from the URL there)"
done

# ── 4c. (611) CI on a public repository: a fork's code never reaches a self-hosted runner ─────────
python3 - "$PACKAGE/.github/workflows" <<'PY' || fail "CI: a self-hosted job could run a fork's pull request, pull_request_target is used, or a workflow could write to the repository (see .github/workflows/ci.yml's header)"
import os, re, sys
GUARD = "github.event.pull_request.head.repo.full_name == github.repository"
bad = []
for name in sorted(os.listdir(sys.argv[1])):
    if not name.endswith((".yml", ".yaml")): continue
    text = open(os.path.join(sys.argv[1], name)).read()
    code = re.sub(r"(?m)(^|\s)#.*$", r"\1", text)
    if re.search(r"^\s*pull_request_target\s*:", text, re.M) or "pull_request_target" in re.sub(r"#.*", "", text):
        bad.append(f"{name}: pull_request_target")
    # 655: the token is READ-ONLY everywhere — the top level says exactly `contents: read`, nothing anywhere asks for
    # write, and no step pushes or opens a pull request (the nightly recipe audit only reports).
    if not re.search(r"^permissions:\n  contents: read\n(?!  )", code, re.M):
        bad.append(f"{name}: the top-level permissions are not exactly `contents: read`")
    if re.search(r":\s*write\b|write-all", code):
        bad.append(f"{name}: asks for a write permission")
    if re.search(r"\bgit\s+push\b|\bgh\s+pr\s+(create|merge)\b|create-pull-request", code):
        bad.append(f"{name}: a step pushes or opens a pull request")
    jobs = text.split("\njobs:\n", 1)[1] if "\njobs:\n" in text else ""
    for block in re.split(r"\n(?=  [A-Za-z0-9_-]+:\n)", "\n" + jobs):
        m = re.match(r"\n?  ([A-Za-z0-9_-]+):", block)
        runs_on = " ".join(re.findall(r"^    runs-on:.*$", block, re.M))
        if not m or "self-hosted" not in runs_on: continue
        if GUARD not in block: bad.append(f"{name}: job {m.group(1)} runs self-hosted without the fork guard")
for b in bad: print("  " + b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY

# ── 5. The committed guest binary matches its provenance ─────────────────────
BIN="$PACKAGE/Sources/DozableKit/Resources/deckhold"
[[ -f "$BIN" ]] || fail "missing the committed deckhold binary ($BIN)"
SHA=$(shasum -a 256 "$BIN" | awk '{print $1}')
grep -qF "| sha256 (auto) | \`$SHA\` |" "$PACKAGE/Guest/deckhold/PROVENANCE.md" \
    || fail "Resources/deckhold ($SHA) is not the binary Guest/deckhold/PROVENANCE.md records — run make deckhold"

# ── 6. The committed doznet binary (580) matches its provenance ───────────
NBIN="$PACKAGE/Sources/DozableKit/Resources/doznet"
[[ -f "$NBIN" ]] || fail "missing the committed doznet binary ($NBIN)"
NSHA=$(shasum -a 256 "$NBIN" | awk '{print $1}')
grep -qF "| sha256 (auto) | \`$NSHA\` |" "$PACKAGE/Guest/doznet/PROVENANCE.md" \
    || fail "Resources/doznet ($NSHA) is not the binary Guest/doznet/PROVENANCE.md records — run make doznet"

# ── 6b. (599g) The committed dozview binary matches its provenance ───────────
VBIN="$PACKAGE/Sources/DozableKit/Resources/dozview"
[[ -f "$VBIN" ]] || fail "missing the committed dozview binary ($VBIN)"
VSHA=$(shasum -a 256 "$VBIN" | awk '{print $1}')
grep -qF "| sha256 (auto) | \`$VSHA\` |" "$PACKAGE/Guest/dozview/PROVENANCE.md" \
    || fail "Resources/dozview ($VSHA) is not the binary Guest/dozview/PROVENANCE.md records — run make dozview"
# 599g: no libfuse in the guest view (LGPL-2.1): the raw /dev/fuse protocol only.
grep -rqE '#include[[:space:]]*[<"]fuse(_lowlevel)?\.h[>"]|-lfuse' "$PACKAGE/Guest/dozview" && fail "Guest/dozview must not use libfuse (LGPL) — the raw /dev/fuse protocol only"

# ── 6c. The committed tmux binary (sessions.tmux, the tools layer) matches its provenance ───────────
TBIN="$PACKAGE/Sources/DozableKit/Resources/tmux"
[[ -f "$TBIN" ]] || fail "missing the committed tmux binary ($TBIN)"
TSHA=$(shasum -a 256 "$TBIN" | awk '{print $1}')
grep -qF "| sha256 (auto) | \`$TSHA\` |" "$PACKAGE/Guest/tmux/PROVENANCE.md" \
    || fail "Resources/tmux ($TSHA) is not the binary Guest/tmux/PROVENANCE.md records — run make tmux"
for l in tmux-COPYING libevent-LICENSE ncurses-COPYING; do
    [[ -s "$PACKAGE/Guest/tmux/LICENCES/$l" ]] || fail "Guest/tmux/LICENCES/$l is missing (the release's notices carry it)"
done

# ── 6d. The committed dozchat binary (the chat-room member, every sandbox) matches its provenance ───────────
CBIN="$PACKAGE/Sources/DozableKit/Resources/dozchat"
[[ -f "$CBIN" ]] || fail "missing the committed dozchat binary ($CBIN)"
CSHA=$(shasum -a 256 "$CBIN" | awk '{print $1}')
grep -qF "| sha256 (auto) | \`$CSHA\` |" "$PACKAGE/Guest/dozchat/PROVENANCE.md" \
    || fail "Resources/dozchat ($CSHA) is not the binary Guest/dozchat/PROVENANCE.md records — run make dozchat"
grep -qF "dozchatSHA256 = \"$CSHA\"" "$PACKAGE/Sources/DozableKit/ToolsLayer.swift" \
    || fail "ToolsLayer.dozchatSHA256 is not Resources/dozchat's sha256 ($CSHA)"
[[ "$(file -b "$CBIN")" == *"statically linked"* ]] || fail "Resources/dozchat is not a static binary ($(file -b "$CBIN"))"
CSIZE=$(wc -c < "$CBIN" | tr -d ' ')
(( CSIZE < 262144 )) || fail "Resources/dozchat is $CSIZE bytes (at most 256 KB)"

# ── 7. (590) The web UI's committed assets match their sources ───────────────
swift "$PACKAGE/Scripts/build-web-assets.swift" --check >/dev/null || fail "Sources/DozableWeb/Resources/Web is stale — run make web-assets and commit it"
# 742: code vendored by peer commit carries nothing of the machine or the people it was built by (the word list is a file
# outside this repository, named by DOZ_NEUTRAL_DENYLIST; without it this step is skipped).
if [[ -n "${DOZ_NEUTRAL_DENYLIST:-}" ]]; then
    swift "$PACKAGE/Scripts/vendor-neutral-check.swift" || fail "vendored peer code is not neutral (Scripts/vendor-neutral-check.swift)"
else
    printf 'vendor-neutral-check: skipped: no denylist (DOZ_NEUTRAL_DENYLIST)\n'
fi

# ── 8. (592) The old product name is gone ─────────────────────────────────────
# The pattern is assembled, so this script does not match itself.
OLD_NAME="sn""ooze"
OLD_SHORT="sn""z(_|1|-)"
STRAY=$(git -C "$PACKAGE" grep --untracked -nIiE "${OLD_NAME}|${OLD_SHORT}" -- . \
          ':(exclude)Sources/DozableWeb/WebSource/vendor/**' \
          ':(exclude)Sources/DozableWeb/Resources/Web/assets/vendor-*' \
          ':(exclude)Sources/DozableWeb/Resources/Web/licences/**' | head -20 || true)
[[ -z "$STRAY" ]] || fail "the old product name survives (592 renamed everything to doz / DozableKit / Dozable):
$STRAY"

# ── 8b. (630) The Dozable rename: no old-named type, module or file, no old recipe capability type, no old
#        guest path (the patterns are assembled, so this script does not match itself). 632 moved the rest: the closed
#        package is DozableCloud, the repository dozable/dozable, the feed updates.dozable.com.
OLD_TYPE="Doz""er"
STRAY2=$(git -C "$PACKAGE" grep --untracked -nIE "${OLD_TYPE}(Kit|Host|CLI|Web|Store|Settings|Images|Project|Command|Exit|Main|Entry|Cloud)|com\.doz""ersandbox/|/run/doz""er([^a-z]|$)|/etc/doz""er([^a-z]|$)|skills/doz""er([^a-z]|$)" -- . \
          ':(exclude)Sources/DozableWeb/WebSource/vendor/**' ':(exclude)Sources/DozableWeb/Resources/Web/assets/vendor-*' \
          ':(exclude)Sources/DozableWeb/Resources/Web/licences/**' | head -20 || true)
[[ -z "$STRAY2" ]] || fail "a pre-0.37 name survives (630 renamed the types to Dozable*, the recipe types to com.dozable/*, the guest paths to doz):
$STRAY2"
STRAYF=$(git -C "$PACKAGE" ls-files | grep -E "${OLD_TYPE}|DOZ""ER|doz""er-" | head -20 || true)
[[ -z "$STRAYF" ]] || fail "a file or directory still carries the old name (630):
$STRAYF"

printf 'ok audit: DozableKit imports only its allowlist (Foundation/Security/Virtualization/Containerization/NIO/X509),\n'
printf '          depends only on apple/containerization (exact) + the apple/* packages it already resolves\n'
printf '          (TLS; ArgumentParser for the CLI targets only) and Yams (exact; the CLI'"'"'s project file and recipe sources only),\n'
printf '          carries no host brand, deckhold + doznet + dozview + tmux + dozchat match their provenance (no libfuse),\n'
printf '          the web UI (NIOHTTP1, confined) ships exactly the assets its sources build,\n'
printf '          doz ui binds the LAN only through its LAN side (ServeCommand.swift) (dnssd confined to its announcer),\n'
printf '          the menu bar app imports AppKit, ServiceManagement (one file) and its own core only (no engine, no package),\n'
printf '          and no file carries the pre-592 product name\n'
