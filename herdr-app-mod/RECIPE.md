# Kovan

A slim bar under the work area showing how many agents are working, waiting for you, done and idle. Click it (or `ctrl-shift-k`, or "Kovan" in the command palette) and Kovan opens on the right: a fast terminal panel with per-agent stats, a 10-minute timeline, and a skill manager that shows which skill is in which agent, flags different versions, and turns skills off/on or copies them between agents. Kovan is a native Zig binary. It subscribes to Herdr Core agent events and starts OpenSSH only for a manual hop test.

![Kovan](preview.png)

**What you see:**

- A 26px bar at the bottom of the `work` column, above `work-bottom`. Background `chrome`, 1px top border in `border`, 11.5px text in `muted`.
- On the left, an amber hexagon icon (`working` color) and "Kovan" in `foreground`.
- Four counters, each a 7px dot plus a number and a word: `working` "çalışıyor", `blocked` "onay bekliyor", `done` "bitti", `idle` "boşta".
- On the right, when any agent is blocked: "N ajan seni bekliyor" in `blocked`. After it, "aç ⌃⇧K" in `dim`.
- The Kovan panel itself is a terminal (`terminal.open {argv: ["kovan"], place: "right"}`) with four tabs:
  - **Ajanlar:** every agent with status, time in state, total working and waiting time, approval count, average wait, and a 60-cell timeline (10 s per cell).
  - **Skiller:** a skill × agent matrix. ● active, ◆ different content across agents, ○ turned off, · missing.
  - **İstatistik:** per-agent-type totals for the last 24 h, skills per agent, and Kovan's own first-frame time, memory, CPU and subprocess count.
  - **Makineler:** machine health, SSH jump chains, manual hop checks, remote shells, and skill comparison.

**How it behaves:**

- Counts come from `agents()`, so they change the moment an agent's status changes. The mod has no timers and does no polling.
- Statuses: working = `working` dot, blocked = `blocked` dot plus the right-side warning, done = `done` dot, idle = `idle` dot.
- Click anywhere on the bar, or press `ctrl-shift-k`: if a Kovan terminal is already open, `pane.focus {terminal}` goes to it. Otherwise `terminal.open` puts a new one on the right of the focused pane. An empty window creates a local Kovan space. It never opens a second copy.
- Hovering the bar tints it with `hover`.
- Inside the panel:
  - ↑↓←→ select.
  - Enter jumps to the agent. Kovan sends `agent.focus` over `herdr-app.sock`.
  - Space turns the selected skill off or on. It moves the skill to `~/.local/state/kovan/kapali/<agent>/`; nothing is deleted.
  - `c` copies the skill from the newest active copy.
  - `/` filters, `r` rescans, 1/2/3/4 or Tab switch tabs, `q` quits.

**Built from:**

- `mods/kovan/mod.json`: `place: "bottom"`, `size: 26`, and a palette entry that runs `kovan.open`.
- `mods/kovan/main.js`:
  - An `h_flex` row from `gpui-kit`/`gpui-base`.
  - Uses `agents()`, `terminals()` (to find a running Kovan by argv), `theme()`, `run("pane.focus")` and `run("terminal.open")`.
  - Uses `nextCommand()` inside `cx.spawn` for `kovan.open`.
- `mods/kovan/kovan.svg`: a 16×16 hexagon, tinted by text color.
- `keys.json`: `"global": { "ctrl-shift-k": "kovan.open" }`.
- The program it runs is `kovan` (from github.com/yigitbaturalp2-svg/kovan; the README has install steps). Inside a herdr-app terminal it reads `HC_TERMINAL_SOCKET`, subscribes once with `events.subscribe`, and scans the skill folders (`~/.claude/skills`, `~/.codex/skills`, `~/.agents/skills`, `~/.gemini/skills`, …) once, rescanning only when a folder's mtime changes.

**Watch out:**

- Herdr's own layouts don't take new mods. Clone the person's layout first: `layout.clone {name: "main", as: "main-kovan"}`. Then insert `{"type":"block","id":"kovan-bar","size":{"px":26},"content":{"mod":"kovan"}}` into `work.children` right before `work-bottom`.
- `KOVAN` in `main.js` is `["kovan"]`. If `kovan` is not on the PATH that herdr-app terminals see, put the full path there.
- Agents show up only if they report status (OSC 7501), the same as in Herdr's own sidebar.
- The mod itself doesn't use the network, read files or run programs. It opens a terminal running `kovan`.

**Done when:**

- `herdr-app check mods/kovan` passes.
- With the layout switched to `main-kovan`, the bar shows the same counts as the sidebar's Agents list. Changing an agent's state changes the bar at once.
- Clicking the bar opens Kovan on the right, and clicking again focuses that same terminal: `hc ls` shows one Kovan.
- In Kovan, Enter on an agent focuses its pane in the window.
