// Kovan çubuğu: herdr-app'in altında ince bir şerit.
// Ajan sayılarını herdr'nin kendi canlı verisinden gösterir (yoklama yok),
// tıklayınca Kovan terminal panelini sağda açar ya da açıksa ona geçer.
import { View, div, svg } from "gpui-kit";
import { h_flex } from "gpui-base";
import { agents, focused, spaces, terminals, theme, run, nextCommand } from "herdr";

// Kovan'ın yolu. PATH'te değilse tam yolu yazın: ["/Users/ben/.local/bin/kovan"]
const KOVAN = ["kovan"];
let openingUntil = 0;

function isKovan(t) {
  const argv = t.argv ?? [];
  return typeof t.address === "string" && !t.address.includes("/") &&
    t.state !== "finished" && argv.some((a) => a === "kovan" || a.endsWith("/kovan"));
}

function openKovan() {
  const open = terminals().find(isKovan);
  if (open) {
    openingUntil = 0;
    run("pane.focus", { terminal: open.address });
    return;
  }
  if (Date.now() < openingUntil) return;
  openingUntil = Date.now() + 2500;
  const current = focused();
  const space = spaces().find((item) => item.id === current?.space);
  if (!space || space.machine) {
    run("space.new", { name: "Kovan", argv: KOVAN, machine: "" });
  } else {
    run("terminal.open", { argv: KOVAN, place: current.pane ? "right" : "tab" });
  }
}

export default class Kovan extends View {
  init(_props, cx) {
    // Palet ve kısayol "kovan.open" gönderir.
    cx.spawn(async () => {
      for (;;) {
        const cmd = await nextCommand();
        if (cmd === "open") openKovan();
      }
    });
  }

  render() {
    const t = theme();
    const list = agents();
    const count = (s) => list.filter((a) => a.status === s).length;
    const blocked = count("blocked");
    const dot = (color, n, label) =>
      h_flex().gap(5).items_center()
        .child(div().size(7).rounded(4).bg(color))
        .child(`${n} ${label}`);

    return h_flex().id("kovan").size_full().px(12).gap(14).items_center()
      .bg(t.chrome).border_t(1).border_color(t.border)
      .text_size(11.5).text_color(t.muted)
      .cursor_pointer().hover((s) => s.bg(t.hover)).on_click(() => openKovan())
      .child(h_flex().gap(6).items_center().text_color(t.working)
        .child(svg("mods/kovan/kovan.svg").size(12))
        .child(div().text_color(t.foreground).child("Kovan")))
      .child(dot(t.working, count("working"), "çalışıyor"))
      .child(dot(t.blocked, blocked, "onay bekliyor"))
      .child(dot(t.done, count("done"), "bitti"))
      .child(dot(t.idle, count("idle"), "boşta"))
      .child(div().flex_1())
      .when(blocked > 0, (el) => el.child(div().text_color(t.blocked).child(`${blocked} ajan seni bekliyor`)))
      .child(div().text_color(t.dim).child("aç ⌃⇧K"));
  }
}
