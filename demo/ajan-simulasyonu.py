#!/usr/bin/env python3
"""Gerçek ajan çalıştırmadan Kovan'ı denemek için herdr'ye sahte ajan durumları bildirir.

herdr'nin resmi `pane.report_agent` API'sini kullanır. Bir çalışma alanı ve dört bölme
açar, her bölmeye bir ajan (claude, codex, gemini, opencode) atar ve durumlarını
rastgele aralıklarla değiştirir. Ctrl+C ile durur.

    python3 demo/ajan-simulasyonu.py            # varsayılan herdr oturumu
    HERDR_SESSION=deneme python3 demo/ajan-simulasyonu.py
"""
import json, os, random, socket, sys, time

def sock_path():
    if os.environ.get("HERDR_SOCKET_PATH"):
        return os.environ["HERDR_SOCKET_PATH"]
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    if os.environ.get("HERDR_SESSION"):
        return os.path.join(base, "herdr", "sessions", os.environ["HERDR_SESSION"], "herdr.sock")
    return os.path.join(base, "herdr", "herdr.sock")

PATH = sock_path()

def call(method, params=None):
    s = socket.socket(socket.AF_UNIX)
    s.connect(PATH)
    s.sendall((json.dumps({"id": "sim", "method": method, "params": params or {}}) + "\n").encode())
    line = s.makefile().readline()
    s.close()
    resp = json.loads(line)
    if "error" in resp:
        raise RuntimeError(f"{method}: {resp['error']}")
    return resp["result"]

def main():
    ws = call("workspace.create", {"label": "ajanlar"})
    panes = [ws["root_pane"]["pane_id"]]
    for direction in ("right", "down", "down"):
        r = call("pane.split", {"target_pane_id": panes[-1] if direction == "down" else panes[0], "direction": direction})
        panes.append(r["pane"]["pane_id"])
    agents = list(zip(panes, ["claude", "codex", "gemini", "opencode"]))
    # Ağırlıklar: ajanlar çoğunlukla çalışır, ara sıra onay bekler.
    states = ["working"] * 5 + ["blocked"] * 2 + ["idle"] * 2
    for pane, agent in agents:
        call("pane.report_agent", {"pane_id": pane, "source": "kovan-demo", "agent": agent, "state": "working"})
    print("sahte ajanlar:", ", ".join(f"{a} ({p})" for p, a in agents), flush=True)
    try:
        while True:
            time.sleep(random.uniform(1.5, 5))
            pane, agent = random.choice(agents)
            state = random.choice(states)
            call("pane.report_agent", {"pane_id": pane, "source": "kovan-demo", "agent": agent, "state": state})
            print(f"{time.strftime('%H:%M:%S')} {agent:<9} → {state}", flush=True)
    except KeyboardInterrupt:
        pass
    finally:
        for pane, agent in agents:
            try:
                call("pane.release_agent", {"pane_id": pane, "source": "kovan-demo", "agent": agent})
            except Exception:
                pass

if __name__ == "__main__":
    main()
